param(
    [Parameter(Mandatory=$true)][ValidateSet('Host','Build','Lifecycle')][string] $Mode,
    [string] $BuildRoot
)
$ErrorActionPreference = 'Stop'
$fixture = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
. (Join-Path $fixture 'priv/windows/Security.ps1')
. (Join-Path $PSScriptRoot 'Package.ps1')
$archive = Join-Path $fixture 'trial-a.zip'
$phase = 'host preflight'

function Require([bool] $Okay, [string] $Label) { if (-not $Okay) { throw $Label } }
function Pass([string] $Label) { [Console]::WriteLine('PASS: ' + $Label) }
function Invoke-Native([string] $Exe, [string[]] $ArgsList) {
    & $Exe @ArgsList
    if ($LASTEXITCODE -ne 0) { throw 'Native command failed.' }
}
function Private-Hash([string] $Dir) {
    $root = $Dir.TrimEnd('\') + '\'
    return ((Get-ChildItem -LiteralPath $Dir -Recurse -File | Sort-Object FullName | ForEach-Object {
        $_.FullName.Substring($root.Length) + ':' + (Get-Hash $_.FullName)
    }) -join "`n")
}
function Active([string] $Current, [string] $Previous) {
    $state = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $programs 'active.json')))
    Require (($state.current -as [string]) -ceq $Current -and ($state.previous -as [string]) -ceq $Previous) 'Active state mismatch.'
}
function Reject-Trial([string] $Path, [string] $Digest) {
    $rejected = $false
    try { & $manage Install -Archive $Path -Sha256 $Digest -AllowUnsignedTrial | Out-Null }
    catch { $rejected = $true }
    Require $rejected 'Invalid trial was accepted.'
}
function Raw-Replay([string] $Run, [string] $Project) {
    $stream = [IO.MemoryStream]::new()
    $writer = [IO.BinaryWriter]::new($stream)
    try {
        $pairs = 0
        foreach ($case in @('baseline', 'concrete-wall')) {
            $json = & $Run $Project --variant $case --receiver rx1 --range 7:17
            Require ($LASTEXITCODE -eq 0) 'Native replay failed.'
            $result = ConvertFrom-Json -InputObject ($json -join "`n")
            Require ($result.observations.Count -eq 11) 'Wrong number of ticks.'
            $tick = 7
            foreach ($obs in $result.observations) {
                Require ($obs.engine.engine -ceq 'native' -and $obs.tick -eq $tick -and
                    $obs.receiver_id -ceq 'rx1' -and $obs.samples.Count -eq 128) 'Wrong replay frame.'
                foreach ($pair in $obs.samples) {
                    $writer.Write([single] $pair[0]); $writer.Write([single] $pair[1]); $pairs++
                }
                $tick++
            }
        }
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $actual = [BitConverter]::ToString($sha.ComputeHash($stream.ToArray())).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
        Require ($pairs -eq 2816 -and $actual -ceq 'b3523cf6127111d805eced503ee3119e5b79af34ae7ed5ff1adb2d07ca43408d') 'Native sample digest differs.'
    } finally { $writer.Dispose(); $stream.Dispose() }
}

try {
    Require ($PSVersionTable.PSVersion.Major -eq 5 -and $PSVersionTable.PSVersion.Minor -eq 1) 'Windows PowerShell 5.1 is required.'
    $profile = Get-LocalProfile
    if ($Mode -ne 'Build') {
        $work = Join-Path $profile 'Chronos CI Proof'
        Initialize-PrivateDirectory $work
        $env:TEMP = $work
        $env:TMP = $work
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $user = [Security.Principal.WindowsPrincipal]::new($identity)
        Require (-not $user.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -and
            $identity.Name -match '\\ChronosCI[a-f0-9]{10}$') 'Expected a separate, non-elevated test user.'
    }
    switch ($Mode) {
        'Host' {
            $phase = 'native PowerShell and x64 PE'
            & (Join-Path $PSScriptRoot 'Test-Package.ps1') | Out-Null
            $csc = Join-Path ([Environment]::GetFolderPath('Windows')) 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
            $exe = Join-Path $work 'EarlyLauncher.exe'
            Invoke-Native $csc @('/nologo','/target:exe','/platform:x64',('/out:' + $exe),(Join-Path $PSScriptRoot 'Launcher.cs'))
            Assert-PeX64 $exe
            $storage = Join-Path $work 'EarlyStorage.exe'
            Invoke-Native $csc @('/nologo','/target:exe','/platform:x64',('/out:' + $storage),(Join-Path $PSScriptRoot 'Storage.cs'))
            Assert-PeX64 $storage
            $phase = 'real NTFS ACL, file identity and replacement'
            $scratch = Join-Path $profile 'Chronos CI Early NTFS'
            Initialize-PrivateDirectory $scratch
            try {
                $old = Join-Path $scratch 'same name.txt'
                $new = Join-Path $scratch 'new name.txt'
                [IO.File]::WriteAllText($old, 'old')
                [IO.File]::WriteAllText($new, 'new')
                $previous = & $storage id $old
                $incoming = & $storage id $new
                Require ($LASTEXITCODE -eq 0 -and $previous -cmatch '\A[0-9a-f]{24}\z' -and
                    $incoming -cmatch '\A[0-9a-f]{24}\z' -and $previous -cne $incoming) 'Real file identity is missing.'
                Invoke-Native $storage @('directory', $scratch)
                Invoke-Native $storage @('file', $old)
                Invoke-Native $storage @('replace', $new, $old)
                $after = & $storage id $old
                Require ($LASTEXITCODE -eq 0 -and $after -ceq $incoming -and
                    [IO.File]::ReadAllText($old) -ceq 'new' -and -not [IO.File]::Exists($new)) 'Replacement did not move the real NTFS file.'
            } finally { [IO.Directory]::Delete($scratch, $true) }
            Pass 'Windows PowerShell 5.1, x64 C sharp PE, ZIP negative cases, user ACL and NTFS identity/replacement'
        }
        'Build' {
            $phase = 'Visual C++ x64 compiler discovery and environment'
            $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
            $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
            Require ($LASTEXITCODE -eq 0 -and [bool]$vs) 'Visual Studio is not available.'
            Assert-PrivateItem $BuildRoot
            $batch = Join-Path $BuildRoot 'msvc-env.cmd'
            $init = Join-Path $vs 'Common7/Tools/VsDevCmd.bat'
            [IO.File]::WriteAllLines($batch, @('@echo off', ('call "' + $init + '" -no_logo -arch=x64 -host_arch=x64'), 'if errorlevel 1 exit /b 1', 'set'))
            $settings = & $env:ComSpec /d /c ('"' + $batch + '"')
            Require ($LASTEXITCODE -eq 0) 'MSVC setup failed.'
            foreach ($setting in $settings) {
                if ($setting -match '\A(PATH|INCLUDE|LIB|LIBPATH|VCToolsRedistDir|VCToolsInstallDir)=(.*)\z') {
                    [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2])
                }
            }
            $phase = 'supported Visual Studio x64 CRT directory'
            Require (-not [string]::IsNullOrWhiteSpace($env:VCToolsInstallDir) -and
                -not [string]::IsNullOrWhiteSpace($env:VCToolsRedistDir)) 'MSVC compiler and redist location required.'
            $kit = [IO.Path]::GetFullPath($env:VCToolsInstallDir).TrimEnd('\')
            $redist = [IO.Path]::GetFullPath($env:VCToolsRedistDir).TrimEnd('\')
            $kitRoot = [IO.Path]::GetFullPath((Join-Path $vs 'VC/Tools/MSVC')).TrimEnd('\') + '\'
            $redistRoot = [IO.Path]::GetFullPath((Join-Path $vs 'VC/Redist/MSVC')).TrimEnd('\') + '\'
            Require ($kit.StartsWith($kitRoot, [StringComparison]::OrdinalIgnoreCase) -and
                $redist.StartsWith($redistRoot, [StringComparison]::OrdinalIgnoreCase)) 'Use the selected Visual Studio installation.'
            Assert-NormalPath $kit
            Assert-NormalPath $redist
            $kitName = $kit.Substring($kitRoot.Length)
            Require ($kitName -cmatch '\A14\.[0-9]{2}\.[0-9]{4,6}\z' -and
                $redist.Substring($redistRoot.Length) -cmatch '\A14\.[0-9]{2}\.[0-9]{4,6}\z') 'Unsupported MSVC layout.'
            $compilerVersion = [version] $kitName
            $family = if ($compilerVersion.Minor -ge 30 -and $compilerVersion.Minor -lt 50) { 'VC143' }
                elseif ($compilerVersion.Minor -ge 50 -and $compilerVersion.Minor -lt 60) { 'VC145' }
                else { throw 'Review the new MSVC toolset family before packaging.' }
            $phase = 'selected x64 Microsoft ' + $family + ' redist path'
            $crt = Join-Path $redist ('x64/Microsoft.' + $family + '.CRT')
            Assert-NormalPath $crt
            Require ([IO.Directory]::Exists($crt)) 'The selected toolset has no matching x64 CRT directory.'
            Pass ('Visual Studio active x64 toolset ' + $kitName + ' uses ' + $family)
            foreach ($name in @('msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')) {
                $dll = Join-Path $crt $name
                $phase = $name + ' staged PE x64'
                Assert-NormalPath $dll
                Assert-PeX64 $dll
                $phase = $name + ' Authenticode'
                $signed = Get-AuthenticodeSignature -LiteralPath $dll
                if ($signed.Status -ne 'Valid') {
                    $status = [string] $signed.Status
                    if ($status -cmatch '\A(?:UnknownError|NotSigned|HashMismatch|NotTrusted|NotSupportedFileFormat|Incompatible)\z') {
                        $phase += ' ' + $status
                    }
                    throw 'Valid Microsoft Authenticode is required.'
                }
                $phase = $name + ' Microsoft publisher'
                Require ($signed.SignerCertificate.Subject -match '(^|, *)O=Microsoft Corporation(,|$)') 'CRT publisher does not match.'
                $phase = $name + ' staged CRT version'
                $meta = [Diagnostics.FileVersionInfo]::GetVersionInfo($dll)
                Require ($meta.FileMajorPart -eq 14 -and $meta.FileMinorPart -ge $compilerVersion.Minor) 'The CRT predates the active toolset.'
                Pass ($name + ' version ' + $meta.FileMajorPart + '.' + $meta.FileMinorPart + '.' + $meta.FileBuildPart + '.' + $meta.FilePrivatePart + ' Microsoft Authenticode Valid')
            }
            $phase = 'pinned Rust 1.89.0 install'
            Invoke-Native rustup @('toolchain','install',$env:RUSTUP_TOOLCHAIN,'--profile','minimal','--no-self-update')
            $phase = 'pinned Hex and Rebar setup'
            Invoke-Native mix @('archive.install',$env:CHRONOS_VERIFY_HEX,'--force')
            Invoke-Native mix @('local.rebar','rebar3',$env:CHRONOS_VERIFY_REBAR,'--force')
            $phase = 'official OTP, Elixir, Rust build and native staged self-test'
            & (Join-Path $env:CHRONOS_VERIFY_REPO 'windows/Build-Trial.ps1') -Id trial-a -Output (Join-Path $BuildRoot 'trial-a.zip') -VcRedist $crt | Out-Null
            Pass 'Actual unsigned Windows package built and staged native release self-test passed'
        }
        'Lifecycle' {
            $phase = 'standard-user host isolation and real unsigned install'
            $env:PATH = [Environment]::SystemDirectory + ';' + [Environment]::GetFolderPath('Windows')
            $env:ERL_CRASH_DUMP_SECONDS = '0'
            Require (-not (Get-Command erl.exe -ErrorAction SilentlyContinue) -and
                -not (Get-Command rustc.exe -ErrorAction SilentlyContinue)) 'Developer runtime is on the test PATH.'
            $programs = Join-Path $profile 'Chronos DSP Trial'
            $data = Join-Path $profile 'Chronos DSP Data'
            Require (-not [IO.Directory]::Exists($data) -and -not [IO.Directory]::Exists($programs)) 'Test user is not clean.'
            $manage = Join-Path $PSScriptRoot 'Manage-Trial.ps1'
            $a = Join-Path $programs 'versions/trial-a'
            $b = Join-Path $programs 'versions/trial-b'
            $digest = Get-Hash $archive
            & $manage Install -Archive $archive -Sha256 $digest -AllowUnsignedTrial | Out-Null
            Active 'trial-a' ''
            Assert-PrivateItem $data
            Assert-PrivateItem $a
            Assert-PeX64 (Join-Path $a 'bin/ChronosStudio.exe')
            $license = Join-Path $a 'notices/Chronos-LICENSE.txt'
            Require ((Get-Hash $license) -ceq (Get-Hash (Join-Path $fixture 'LICENSE')) -and
                [IO.File]::Exists((Join-Path $a 'notices/mix.lock')) -and
                [IO.File]::Exists((Join-Path $a 'notices/Cargo.lock'))) 'Staged license or dependency inventory is absent.'
            Pass 'Staged Chronos license and dependency inventories checked, not redistribution certification'
            Require ([IO.File]::Exists((Join-Path $programs 'Chronos Studio.lnk'))) 'Trial shortcut not created.'
            Pass 'Separate non-elevated Windows user installed real unsigned ZIP with system-only PATH'

            $phase = 'native raw replay and private project CLI open'
            $example = Join-Path $a 'examples/open-field-wall.chronos.json'
            $projectDir = Join-Path $data 'projects'
            Assert-PrivateItem $projectDir
            $project = Join-Path $projectDir 'Wall acceptance fixture.chronos.json'
            [IO.File]::Copy($example, $project)
            $projectDigest = Get-Hash $project
            Require ($projectDigest -ceq (Get-Hash $example)) 'Private project fixture is not exact.'
            $document = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($project))
            Require ($document.format -ceq 'chronos-project' -and $document.version -eq 1 -and
                $document.active_variant -ceq 'concrete-wall' -and $document.baseline.id -ceq 'baseline' -and
                @($document.variants).Count -eq 1 -and $document.variants[0].id -ceq 'concrete-wall') 'Wrong fixture format.'
            Raw-Replay (Join-Path $a 'bin/ChronosRun.exe') $project
            $record = Private-Hash $projectDir
            Pass '2816 real native binary32 I/Q pairs match documented SHA-256 from a private project file'

            $phase = 'bad archive rejected and actual unsigned trial B activation'
            Reject-Trial $archive ('0' * 64)
            Active 'trial-a' ''
            $staged = Join-Path $work 'relocated package with spaces'
            $meta = Read-Package $archive $digest $staged
            [IO.File]::WriteAllText((Join-Path $staged 'notices/Verification-Trial.txt'), 'Synthetic version B, same native source')
            $packageB = Join-Path $work 'trial-b.zip'
            $shaB = Write-Package $staged $packageB 'trial-b' $meta.source
            & $manage Install -Archive $packageB -Sha256 $shaB -AllowUnsignedTrial | Out-Null
            Active 'trial-b' 'trial-a'
            Raw-Replay (Join-Path $b 'bin/ChronosRun.exe') $project

            $phase = 'missing native DSP rejected before activation'
            $app = Get-ChildItem -LiteralPath (Join-Path $staged 'lib') -Directory -Filter 'chronos-*'
            # Structurally valid x64 placeholder, not a NIF: verifier must attempt native load.
            $nif = Join-Path $app.FullName 'priv/native/chronos_dsp.dll'
            [IO.File]::Copy((Join-Path $staged 'bin/ChronosRun.exe'), $nif, $true)
            $broken = Join-Path $work 'trial-broken.zip'
            $shaBroken = Write-Package $staged $broken 'trial-broken' $meta.source
            Reject-Trial $broken $shaBroken
            Active 'trial-b' 'trial-a'
            Require (-not [IO.Directory]::Exists((Join-Path $programs 'versions/trial-broken'))) 'Broken native trial was moved into the store.'

            $phase = 'rollback, reopen and uninstall retaining private bytes'
            & $manage Rollback | Out-Null
            Active 'trial-a' 'trial-b'
            Raw-Replay (Join-Path $a 'bin/ChronosRun.exe') $project
            Require ((Private-Hash $projectDir) -ceq $record) 'Staged upgrade or rollback changed private bytes.'
            & $manage Uninstall | Out-Null
            Active '' ''
            Require (-not [IO.File]::Exists((Join-Path $programs 'Chronos Studio.lnk')) -and
                @(Get-ChildItem -LiteralPath (Join-Path $programs 'versions') -Force).Count -eq 0 -and
                (Private-Hash $projectDir) -ceq $record) 'Uninstall changed project data or left the installed program behind.'
            Pass 'Unsigned staged upgrade, wrong digest and missing NIF rejection, rollback and uninstall retained the private project bytes'
        }
    }
} catch {
    [Console]::Error.WriteLine('BLOCKED: ' + $phase)
    exit 1
}
