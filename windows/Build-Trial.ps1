param(
    [Parameter(Mandatory=$true)][string] $Id,
    [Parameter(Mandatory=$true)][string] $Output,
    [Parameter(Mandatory=$true)][string] $VcRedist,
    [switch] $VerificationMarkers
)
$ErrorActionPreference = 'Stop'
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$script:BuildTrialPhase = $null
function Complete-BuildPhase {
    if ($VerificationMarkers -and $script:BuildTrialPhase) {
        [Console]::WriteLine(('PASS: Windows package ' + $script:BuildTrialPhase))
    }
    $script:BuildTrialPhase = $null
}
function Start-BuildPhase([string] $Name) {
    Complete-BuildPhase
    $script:BuildTrialPhase = $Name
}
function Write-BuildBlocker {
    if ($VerificationMarkers -and $script:BuildTrialPhase) {
        [Console]::Error.WriteLine(('BLOCKED: Windows package ' + $script:BuildTrialPhase))
    }
}

Start-BuildPhase 'initial x64 host and private input paths'
try {
    . (Join-Path $repo 'priv/windows/Security.ps1')
    . (Join-Path $PSScriptRoot 'Package.ps1')
    [void] (Get-LocalProfile)
    Assert-Id $Id
    $Output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
    $VcRedist = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($VcRedist)
    if ([IO.Path]::GetExtension($Output) -ine '.zip' -or [IO.File]::Exists($Output)) {
        throw 'Choose a new .zip output file in an existing directory.'
    }
    Assert-NormalPath $Output
    Assert-NormalPath $VcRedist
} catch {
    Write-BuildBlocker
    throw
}

function Run-Native([string] $Command, [string[]] $Arguments) {
    & $Command @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Command failed with exit $LASTEXITCODE." }
}

Push-Location -LiteralPath $repo
$stage = Join-Path $repo ('_build/windows trial ' + [Guid]::NewGuid().ToString('N'))
$priorMix = $env:MIX_ENV
$priorTarget = $env:CARGO_BUILD_TARGET
try {
    Start-BuildPhase 'clean Git source'
    $source = & git rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $source -cnotmatch '\A[0-9a-f]{40}\z' -or
        @(& git status --porcelain).Count -ne 0 -or $LASTEXITCODE -ne 0) {
        throw 'Build from a clean Git checkout.'
    }
    Start-BuildPhase 'official pinned OTP Elixir Rust and x64 target'
    $toolVersions = @{}
    foreach ($line in (Get-Content -LiteralPath '.tool-versions')) {
        $parts = $line -split ' ', 2
        $toolVersions[$parts[0]] = $parts[1]
    }
    $otp = [regex]::Escape(($toolVersions.erlang -split '\.')[0])
    $elixir = [regex]::Escape(($toolVersions.elixir -split '-otp-')[0])
    $elixirVersion = (& elixir --version) -join "`n"
    $rustVersion = (& rustc -Vv) -join "`n"
    if ($LASTEXITCODE -ne 0 -or $elixirVersion -notmatch "Erlang/OTP $otp .*\[64-bit\]" -or
        $elixirVersion -notmatch "Elixir $elixir " -or
        $rustVersion -notmatch ("release: " + [regex]::Escape($toolVersions.rust) + "\b") -or
        $rustVersion -notmatch 'host: x86_64-pc-windows-msvc') {
        throw 'Use the pinned .tool-versions and the native x64 MSVC Rust target.'
    }
    $checkOtp = Join-Path $repo 'windows/Check-Otp.exs'
    Run-Native elixir @($checkOtp, $toolVersions.erlang)
    $env:MIX_ENV = 'prod'
    $env:CARGO_BUILD_TARGET = 'x86_64-pc-windows-msvc'
    Start-BuildPhase 'locked native Cargo tests'
    Run-Native cargo @('test', '--locked', '--target', $env:CARGO_BUILD_TARGET, '--manifest-path', 'native/chronos_dsp/Cargo.toml')
    Start-BuildPhase 'locked production dependency resolution'
    Run-Native mix @('deps.get', '--only', 'prod', '--check-locked')
    Start-BuildPhase 'locked production dependency compilation'
    Run-Native mix @('deps.compile')
    Start-BuildPhase 'pinned design token check without runtime configuration'
    Run-Native mix @('tokens.check')
    Start-BuildPhase 'production application and Rustler compilation'
    Run-Native mix @('compile', '--force', '--warnings-as-errors')
    Start-BuildPhase 'Mix release assembly and Windows ERTS layout'
    Run-Native mix @('release', 'chronos', '--path', $stage)
    $app = @(Get-ChildItem -LiteralPath (Join-Path $stage 'lib') -Directory -Filter 'chronos-*')
    $vm = @(Get-ChildItem -LiteralPath $stage -Directory -Filter 'erts-*')
    if ($app.Count -ne 1 -or $vm.Count -ne 1) { throw 'The release is missing its application or native ERTS.' }
    $bin = Join-Path $vm[0].FullName 'bin'
    $ertsIni = Join-Path $bin 'erl.ini'
    # A developer OTP installation can contain an absolute install path here.
    # erl.exe derives its bindir from its own location when no INI is present.
    if ([IO.File]::Exists($ertsIni)) { [IO.File]::Delete($ertsIni) }
    Start-BuildPhase 'signed x64 Microsoft CRT staging'
    $redist = @('msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')
    foreach ($item in $redist) {
        $sourceDll = Join-Path $VcRedist $item
        Assert-NormalPath $sourceDll
        Assert-PeX64 $sourceDll
        $signature = Get-AuthenticodeSignature -LiteralPath $sourceDll
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, *)O=Microsoft Corporation(,|$)') {
            throw 'Use Microsoft-signed x64 VC runtime DLLs from the approved VS redist directory.'
        }
        [IO.File]::Copy($sourceDll, (Join-Path $bin $item), $true)
    }
    Start-BuildPhase 'x64 launcher and private NTFS helper compilation'
    $exe = Join-Path $stage 'bin/ChronosStudio.exe'
    $compiler = Join-Path ([Environment]::GetFolderPath('Windows')) 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    Run-Native $compiler @('/nologo', '/target:exe', '/platform:x64', '/optimize+', ('/out:' + $exe),
        (Join-Path $PSScriptRoot 'Launcher.cs'))
    Assert-PeX64 $exe
    $storage = Join-Path $app[0].FullName 'priv/windows/ChronosStorage.exe'
    Run-Native $compiler @('/nologo', '/target:exe', '/platform:x64', '/optimize+', ('/out:' + $storage),
        (Join-Path $PSScriptRoot 'Storage.cs'))
    Assert-PeX64 $storage
    [IO.File]::Copy($exe, (Join-Path $stage 'bin/ChronosRun.exe'))
    $support = Join-Path $stage 'bin/ChronosSupport.exe'
    [IO.File]::Copy($exe, $support)
    Assert-PeX64 $support
    [IO.File]::Copy((Join-Path $PSScriptRoot 'Test-Release.ps1'), (Join-Path $stage 'Test-Release.ps1'))
    Start-BuildPhase 'public example and dependency inventory staging'
    $examples = Join-Path $stage 'examples'
    $notices = Join-Path $stage 'notices'
    [void] [IO.Directory]::CreateDirectory($examples)
    [void] [IO.Directory]::CreateDirectory($notices)
    [IO.File]::Copy((Join-Path $repo 'examples/projects/open-field-wall.chronos.json'),
        (Join-Path $examples 'open-field-wall.chronos.json'))
    [IO.File]::Copy((Join-Path $repo 'LICENSE'), (Join-Path $notices 'Chronos-LICENSE.txt'))
    [IO.File]::Copy((Join-Path $repo 'mix.lock'), (Join-Path $notices 'mix.lock'))
    [IO.File]::Copy((Join-Path $repo 'native/chronos_dsp/Cargo.lock'), (Join-Path $notices 'Cargo.lock'))
    $namedScenes = Join-Path $app[0].FullName 'priv/scenes'
    if ([IO.Directory]::Exists($namedScenes)) { throw 'Refusing to bundle local named scenes; use a pristine build clone.' }

    Start-BuildPhase 'native staged NIF loopback replay and support self-test'
    try { & (Join-Path $PSScriptRoot 'Test-Release.ps1') -Release $stage -HostedProof:$VerificationMarkers }
    catch {
        if ($VerificationMarkers) {
            $failure = $_.Exception
            . (Join-Path $PSScriptRoot 'HostedProofMarkers.ps1')
            $studioPhase = $failure.Data['ChronosStagedStudioPhase']
            $known = @{
                'Windows native wall-pair replay failed.' = 'native wall replay process'
                'Windows replay did not report the expected native tick-7 result.' = 'native wall frame contract'
                'The packaged wall exercise did not produce the expected path changes.' = 'wall propagation path changes'
                'The packaged CLI did not preserve invalid-input exit 2.' = 'invalid headless input exit code'
                'The packaged read-only support preview failed.' = 'read-only support preview'
                'Support preview was not the expected redacted native result.' = 'support preview allowlist'
                'The packaged support command accepted an untrusted update.' = 'unsigned update refusal exit code'
                'Unexpected support trust result.' = 'unsigned update refusal status'
                'Could not create private storage acceptance fixture.' = 'private NTFS fixture setup'
                'The packaged CLI could not write a Windows output file.' = 'native private CLI output'
                'The packaged CLI could not replace a distinct existing Windows output safely.' = 'native CLI replacement'
                'The packaged CLI did not refuse to overwrite its input project.' = 'source project overwrite refusal'
                'Exclusive publication did not preserve both the candidate and known-good destination.' = 'exclusive NTFS publication'
            }
            $detail = if ($studioPhase -cin $script:HostedStudioCheckPhases) { $studioPhase }
                else { $known[$failure.Message] }
            if ($detail) { [Console]::Error.WriteLine(('BLOCKED: Windows staged check ' + $detail)) }
        }
        throw
    }
    Start-BuildPhase 'verified manifest and unsigned ZIP writing'
    $digest = Write-Package $stage $Output $Id $source
    Complete-BuildPhase
    Write-Output "Unsigned local Windows trial $Id. SHA-256 (integrity only): $digest"
} catch {
    Write-BuildBlocker
    throw
} finally {
    $env:MIX_ENV = $priorMix
    $env:CARGO_BUILD_TARGET = $priorTarget
    if ([IO.Directory]::Exists($stage)) { [IO.Directory]::Delete($stage, $true) }
    Pop-Location
}
