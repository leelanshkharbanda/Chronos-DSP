param(
    [Parameter(Mandatory=$true)][string] $OtpRoot,
    [Parameter(Mandatory=$true)][string] $OtpSourceArchive,
    [Parameter(Mandatory=$true)][string] $OpenSslSourceArchive,
    [Parameter(Mandatory=$true)][string] $WorkRoot,
    [Parameter(Mandatory=$true)][string] $OutputRoot,
    [Parameter(Mandatory=$true)][string] $VcRedist,
    [switch] $PreflightOnly,
    [switch] $Worker
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$workerEntryMarker = 'PROGRESS: Windows crypto worker script entered'
if ($Worker) {
    # Entry is diagnostic only; it must not prevent the normal hosted checks.
    try { [Console]::Out.WriteLine($workerEntryMarker) } catch { }
}
try {
    . (Join-Path $PSScriptRoot 'MaintainedCryptoPhases.ps1')
} catch {
    # The phase reporter itself could not be loaded.
    $blocker = 'BLOCKED: Windows crypto crypto controller source unavailable'
    if ($Worker) {
        [Console]::Out.WriteLine($blocker)
        exit 1
    }
    [Console]::Error.WriteLine($blocker)
    throw
}
$phase = 'protected hosted Windows x64 crypto driver'
try {
    if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or
        $env:GITHUB_REPOSITORY -cne 'leelanshkharbanda/Chronos-DSP' -or
        $env:GITHUB_REF -cne 'refs/heads/wayfinder/implementation' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
        $env:RUNNER_OS -cne 'Windows' -or $env:RUNNER_ARCH -cne 'X64' -or
        $PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -ne 1 -or
        -not [Environment]::Is64BitProcess) {
        throw 'Requires the approved disposable Windows x64 verification job.'
    }
    . (Join-Path $PSScriptRoot '../priv/windows/Security.ps1')
    . (Join-Path $PSScriptRoot 'Package.ps1')
    . (Join-Path $PSScriptRoot 'Stage-MsysGnuMake.ps1')
} catch {
    Write-WindowsCryptoBlocker $phase -ToWorkerOutput:$Worker
    if ($Worker) { exit 1 }
    throw
}

function Require([bool] $Condition, [string] $Reason) {
    if (-not $Condition) { throw $Reason }
}
function Tool([string] $Name) {
    $candidate = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    Require ($null -ne $candidate) ('Preinstalled ' + $Name + ' is missing.')
    Assert-NormalPath $candidate.Source
    return $candidate.Source
}
function RequireFile([string] $Path, [string] $Reason) {
    Assert-NormalPath $Path
    Require ([IO.File]::Exists($Path)) $Reason
}
function RunTool([string] $Program, [string[]] $Arguments) {
    $policy = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $Program @Arguments 2>&1 | Out-Null
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $policy }
    Require ($code -eq 0) 'Native command failed.'
}
function SameHash([string] $File, [string] $Expected) {
    RequireFile $File 'Pinned input file missing.'
    Require ((Get-Hash $File) -ceq $Expected) 'Pinned input SHA-256 mismatch.'
}
function AssertCandidatePE([string] $File, [string[]] $ExpectedExports) {
    Assert-PeX64 $File
    $dependencies = (& $dumpbin '/nologo' '/imports' $File) -join "`n"
    Require ($LASTEXITCODE -eq 0) 'Could not inspect PE imports.'
    $imports = @([regex]::Matches($dependencies, '(?im)^\s+([a-z0-9_.-]+\.dll)[ \t]*\r?$') |
        ForEach-Object { $_.Groups[1].Value })
    Require ($imports.Count -gt 0) 'No PE imports were identified.'
    foreach ($import in $imports) {
        Require ($import -match '\A(?:API-MS-WIN-CRT-[a-z0-9-]+|KERNEL32|ADVAPI32|USER32|GDI32|CRYPT32|BCRYPT|WS2_32|VCRUNTIME140(?:_1)?|MSVCP140)\.DLL\z') 'Unexpected native import.'
    }
    $table = (& $dumpbin '/nologo' '/exports' $File) -join "`n"
    Require ($LASTEXITCODE -eq 0) 'Could not inspect PE exports.'
    $exports = @([regex]::Matches($table, '(?im)^\s+\d+\s+[A-F0-9]+\s+[A-F0-9]{8}\s+([A-Za-z0-9_]+)(?:\s|$)') |
        ForEach-Object { $_.Groups[1].Value } | Sort-Object)
    Require (($exports -join ',') -ceq (($ExpectedExports | Sort-Object) -join ',')) 'ABI export set differs from pinned OTP.'
}

$phase = 'protected crypto input paths'
try {
    $WorkRoot = [IO.Path]::GetFullPath($WorkRoot)
    $OutputRoot = [IO.Path]::GetFullPath($OutputRoot)
    $OtpRoot = [IO.Path]::GetFullPath($OtpRoot)
    $OtpSourceArchive = [IO.Path]::GetFullPath($OtpSourceArchive)
    $OpenSslSourceArchive = [IO.Path]::GetFullPath($OpenSslSourceArchive)
    $VcRedist = [IO.Path]::GetFullPath($VcRedist)
    $runnerTemp = [IO.Path]::GetFullPath($env:RUNNER_TEMP).TrimEnd('\')
    $private = [IO.Path]::GetDirectoryName($WorkRoot)
    Require ([IO.Path]::GetDirectoryName($private) -ieq $runnerTemp -and
        [IO.Path]::GetFileName($private) -cmatch '\Achronos-tools-[a-f0-9]{32}\z') 'Use a protected Chronos builder folder under RUNNER_TEMP.'
    Assert-PrivateItem $private
    foreach ($path in @($WorkRoot, $OutputRoot, $OtpRoot, $OtpSourceArchive, $OpenSslSourceArchive)) {
        Assert-NormalPath $path
        Require ($path.StartsWith(($private + '\'), [StringComparison]::OrdinalIgnoreCase) -and
            $path -cmatch '\A[A-Za-z]:\\[A-Za-z0-9._\\-]+\z') 'Use ordinary, space-free paths within the protected builder folder.'
    }
    Require ([IO.Path]::GetDirectoryName($OutputRoot) -ieq $private -and
        [IO.Path]::GetDirectoryName($OtpRoot) -ieq $private -and
        $OtpRoot -ine $WorkRoot -and $OutputRoot -ine $WorkRoot -and $OutputRoot -ine $OtpRoot -and
        -not (Test-Path -LiteralPath $OutputRoot)) 'Use separate OTP input, work and new output folders.'
    $system = [Environment]::SystemDirectory
    $verified = Join-Path $WorkRoot 'verified-otp'
} catch {
    Write-WindowsCryptoBlocker $phase -ToWorkerOutput:$Worker
    if ($Worker) { exit 1 }
    throw
}
if (-not $Worker) {
    $process = $null
    $guardOutput = $null
    try {
        $phase = 'fresh private crypto workspace'
        Initialize-PrivateDirectory $WorkRoot
        Require (@(Get-ChildItem -LiteralPath $WorkRoot -Force).Count -eq 0) 'Use an empty crypto work folder.'
        $out = Join-Path $WorkRoot 'worker.out'
        $err = Join-Path $WorkRoot 'worker.err'
        $targets = @($OutputRoot)
        if ($PreflightOnly) {
            $phase = 'native crypto worker protected-input fixture'
            $imports = @('MaintainedCryptoPhases.ps1', '../priv/windows/Security.ps1', 'Package.ps1', 'Stage-MsysGnuMake.ps1')
            foreach ($file in @($PSCommandPath) + @($imports | ForEach-Object { Join-Path $PSScriptRoot $_ })) {
                $syntaxErrors = $null
                [void][Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$syntaxErrors)
                Require ($syntaxErrors.Count -eq 0) 'The native worker source did not parse.'
            }
            $guardOutput = Join-Path $private ('worker-boundary-' + [Guid]::NewGuid().ToString('N'))
            Initialize-PrivateDirectory $guardOutput
            $targets = @($guardOutput, $OutputRoot)
        }
        $marker = if ($PreflightOnly) { 'PASS: Windows maintained crypto native prerequisites' }
            else { 'PASS: Windows OTP 28.3.1 maintained OpenSSL 3.5.10 native crypto KAT' }
        foreach ($target in $targets) {
            $guardCheck = $target -ceq $guardOutput
            $arguments = @('-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'RemoteSigned', '-File', "`"$PSCommandPath`"",
                '-OtpRoot', "`"$OtpRoot`"", '-OtpSourceArchive', "`"$OtpSourceArchive`"",
                '-OpenSslSourceArchive', "`"$OpenSslSourceArchive`"", '-WorkRoot', "`"$WorkRoot`"",
                '-OutputRoot', "`"$target`"", '-VcRedist', "`"$VcRedist`"", '-Worker')
            if ($PreflightOnly) { $arguments += '-PreflightOnly' }
            if (-not $guardCheck) { $phase = 'native crypto worker launch' }
            $process = Start-Process -FilePath (Join-Path $system 'WindowsPowerShell/v1.0/powershell.exe') `
                -ArgumentList ($arguments -join ' ') -WorkingDirectory $WorkRoot -NoNewWindow -PassThru `
                -RedirectStandardOutput $out -RedirectStandardError $err
            $timeout = if ($PreflightOnly) { 30000 } else { 900000 }
            if (-not $guardCheck) { $phase = 'native crypto worker deadline' }
            if (-not $process.WaitForExit($timeout)) {
                & (Join-Path $system 'taskkill.exe') /PID $process.Id /T /F 2>&1 | Out-Null
                throw 'Windows crypto build timed out.'
            }
            if (-not $guardCheck) { $phase = 'native crypto worker result files' }
            $exitCode = $process.ExitCode
            $result = Read-WindowsCryptoWorkerResult $exitCode $out $err $marker -WorkerEntryMarker $workerEntryMarker
            if ($guardCheck) {
                $refusal = 'protected crypto input paths'
                $lines = @(Get-Content -LiteralPath $out)
                Require ($exitCode -eq 1 -and $result.FailurePhase -ceq $refusal -and $lines.Count -eq 2 -and
                    [string]::Equals($lines[0], $workerEntryMarker, [StringComparison]::Ordinal) -and
                    [string]::Equals($lines[1], ('BLOCKED: Windows crypto ' + $refusal), [StringComparison]::Ordinal) -and
                    @(Get-Content -LiteralPath $err).Count -eq 0) 'The native worker did not give the expected fixture refusal.'
                $process.Dispose()
                $process = $null
                Write-Output $script:WindowsCryptoInputFixtureMarker
                continue
            }
            if ($result.MakeVerified) { Write-Output $script:WindowsCryptoMakeMarker }
            if ($result.FailurePhase) {
                $phase = $result.FailurePhase
                throw 'Windows maintained crypto worker failed.'
            }
            $phase = 'native crypto worker completion marker'
            Require ($result.Completed -and ($PreflightOnly -or [IO.Directory]::Exists($verified))) 'Expected the fixed successful crypto marker.'
            $phase = 'verified private crypto candidate activation'
            if (-not $PreflightOnly) { [IO.Directory]::Move($verified, $OutputRoot) }
            Write-Output $marker
        }
    } catch {
        Write-WindowsCryptoBlocker $phase
        throw
    } finally {
        if ($null -ne $process) { $process.Dispose() }
        if ($guardOutput -and [IO.Directory]::Exists($guardOutput)) {
            try { [IO.Directory]::Delete($guardOutput) } catch { } # Disposable verifier also cleans its private root.
        }
    }
    return
}

$phase = 'preinstalled tools'
try {
    Assert-PrivateItem $WorkRoot
    Require ($env:VSCMD_VER -match '\A18\.' -and $env:VSCMD_ARG_TGT_ARCH -ceq 'x64' -and
          -not [string]::IsNullOrWhiteSpace($env:VCToolsInstallDir) -and
          -not [string]::IsNullOrWhiteSpace($env:VCToolsRedistDir)) 'Use the active VS2026 x64 Developer environment.'
    $kit = [IO.Path]::GetFullPath($env:VCToolsInstallDir).TrimEnd('\')
    $vc = Join-Path $kit 'bin/Hostx64/x64'
    $kitVersion = [version] [IO.Path]::GetFileName($kit)
    $family = if ($kitVersion.Major -eq 14 -and $kitVersion.Minor -in (30..49)) { 'VC143' }
        elseif ($kitVersion.Major -eq 14 -and $kitVersion.Minor -in (50..59)) { 'VC145' }
        else { throw 'Compiler family requires review.' }
    $expectedVcRedist = [IO.Path]::GetFullPath((Join-Path $env:VCToolsRedistDir "x64/Microsoft.${family}.CRT"))
    Require ($VcRedist -ieq $expectedVcRedist) 'The CRT must match the active x64 compiler.'
    foreach ($name in @('cl.exe','link.exe','nmake.exe','dumpbin.exe')) {
        $phase = 'preinstalled VS2026 ' + $name
        RequireFile (Join-Path $vc $name) 'Active Visual Studio tool missing.'
    }
    $dumpbin = Join-Path $vc 'dumpbin.exe'
    $phase = 'preinstalled Windows SDK x64'
    Require (-not [string]::IsNullOrWhiteSpace($env:WindowsSdkDir) -and
        -not [string]::IsNullOrWhiteSpace($env:WindowsSDKVersion)) 'Use an active Windows SDK.'
    $sdk = $env:WindowsSDKVersion.TrimEnd('\')
    RequireFile (Join-Path $env:WindowsSdkDir "Lib/$sdk/um/x64/Crypt32.lib") 'SDK x64 import libraries missing.'
    $phase = 'preinstalled native Perl and modules'
    $perl = Tool 'perl.exe'
    RunTool $perl @('-MWin32','-MIPC::Cmd','-e','exit($^O eq q(MSWin32)?0:1)')
    $phase = 'preinstalled NASM'
    $nasmLocations = @(
        (Join-Path $env:ProgramFiles 'NASM/nasm.exe'),
        (Join-Path $env:SystemDrive 'msys64/mingw64/bin/nasm.exe')
    )
    $nasm = $nasmLocations | Where-Object { [IO.File]::Exists($_) } | Select-Object -First 1
    if (-not $nasm) { $nasm = Tool 'nasm.exe' }
    RequireFile $nasm 'Expected a preinstalled native NASM executable.'
    RunTool $nasm @('-v')
    $env:PATH = [IO.Path]::GetDirectoryName($nasm) + ';' + $env:PATH
    $phase = 'preinstalled MSYS2 runtime and public signature tools'
    $msys = Join-Path $env:SystemDrive 'msys64/usr/bin'
    $keyring = Join-Path $env:SystemDrive 'msys64/usr/share/pacman/keyrings'
    $bash = Join-Path $msys 'bash.exe'
    Assert-MsysMakePrerequisites $msys $keyring $system
    $phase = 'preinstalled native Python'
    $python = Tool 'python.exe'
    RunTool $python @('-I','-c','import sys; raise SystemExit(0 if sys.platform == ''win32'' else 1)')
    $phase = 'approved matching Microsoft CRT'
    foreach ($name in @('msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')) {
        $crt = Join-Path $VcRedist $name
        RequireFile $crt 'Expected staged CRT file.'
        Assert-PeX64 $crt
        $signed = Get-AuthenticodeSignature -LiteralPath $crt
        $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($crt)
        Require ($signed.Status -eq 'Valid' -and $signed.SignerCertificate.Subject -match '(^|, *)O=Microsoft Corporation(,|$)' -and
            $version.FileMajorPart -eq 14 -and $version.FileMinorPart -ge $kitVersion.Minor) 'CRT signer or version mismatch.'
    }

    if ($PreflightOnly) {
        Write-Output 'PASS: Windows maintained crypto native prerequisites'
        return
    }

    $env:MSYSTEM = 'MSYS'
    $env:LC_ALL = 'C'
    $env:MSYS2_PATH_TYPE = 'inherit'
    foreach ($name in @('BASH_ENV','ENV','CDPATH','MAKE','MAKEFLAGS','MAKEFILES','MFLAGS','MAKEOVERRIDES')) {
        [Environment]::SetEnvironmentVariable($name, $null)
    }
    $phase = 'pinned MSYS2 GNU Make'
    $make = Stage-MsysGnuMake $msys $keyring $WorkRoot $system $dumpbin
    Write-Output $script:WindowsCryptoMakeMarker

    $phase = 'pinned OTP and OpenSSL source hashes'
    SameHash $OtpSourceArchive 'faf7293df4aaf13ae297508597d3f758353b952dcc99dd88483993cd0548ea12'
    SameHash $OpenSslSourceArchive '809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03'
    $phase = 'pinned stock OTP runtime and ABI'
    SameHash (Join-Path $OtpRoot 'erts-16.2/bin/beam.smp.dll') '868f2e3e8cba66b1e69f5316fb60a432fccc26095b3cbf868701ea909bdb0ca8'
    $lib = 'lib/crypto-5.8/priv/lib'
    SameHash (Join-Path $OtpRoot "$lib/crypto.dll") '71f6bf0560075b4c04c66d3b41cedaa8ff5c1378c2927624f70a96957ce8637e'
    SameHash (Join-Path $OtpRoot "$lib/crypto_callback.dll") '30496a40a6d7cea4f4a2cdd5cade09b5c7ca82fe86ad0dae107a8552e3cb0b3b'
    SameHash (Join-Path $OtpRoot "$lib/otp_test_engine.dll") '03cdb4c23de437b614365580308e5bea6c1d53738264acd937681a234da015d5'
    $phase = 'verified source extraction and backport'
    $tar = Join-Path $system 'tar.exe'
    RunTool $tar @('-xf',$OtpSourceArchive,'-C',$WorkRoot)
    RunTool $tar @('-xf',$OpenSslSourceArchive,'-C',$WorkRoot)
    $otpSource = Join-Path $WorkRoot 'otp_src_28.3.1'
    $openssl = Join-Path $WorkRoot 'openssl-3.5.10'
    $prefix = Join-Path $WorkRoot 'ssl-for-otp'
    RunTool $python @('-I',(Join-Path $PSScriptRoot 'Apply-OtpCryptoStaticBackport.py'),$otpSource)
    $phase = 'native OpenSSL 3.5.10 library build'
    Push-Location -LiteralPath $openssl
    try {
        RunTool $perl @('Configure','VC-WIN64A','no-module','no-engine','no-legacy',
            'no-autoload-config','no-tests','no-docs','no-makedepend',
            '--prefix=C:/chronos-crypto-unused','--openssldir=C:/chronos-crypto-unused')
        RunTool (Join-Path $vc 'nmake.exe') @('/nologo','build_libs')
    } finally { Pop-Location }
    $phase = 'matching static OpenSSL archives'
    $archiveDir = Join-Path $prefix 'lib/VC/x64/MD'
    [void] [IO.Directory]::CreateDirectory($archiveDir)
    Copy-Item -LiteralPath (Join-Path $openssl 'include') -Destination (Join-Path $prefix 'include') -Recurse
    foreach ($name in @('libcrypto_static.lib','libssl_static.lib')) {
        $archive = Join-Path $openssl $name
        RequireFile $archive 'Expected native static library.'
        $directives = (& $dumpbin '/nologo' '/directives' $archive) -join "`n"
        Require ($LASTEXITCODE -eq 0 -and $directives -match '(?i)/DEFAULTLIB:"?MSVCRT\b' -and
            $directives -notmatch '(?i)/DEFAULTLIB:"?(?:LIBCMTD?|MSVCRTD)\b') 'Expected release dynamic CRT in the static OpenSSL archives.'
        [IO.File]::Copy($archive, (Join-Path $archiveDir $name))
    }
    $phase = 'OTP win32 crypto-only configure and make'
    $env:PATH = [IO.Path]::GetDirectoryName($make) + ";$msys;" + $env:PATH
    $shellSource = & (Join-Path $msys 'cygpath.exe') -u (Join-Path $PSScriptRoot 'Compile-MaintainedOtpCrypto.sh')
    Require ($LASTEXITCODE -eq 0 -and $shellSource.StartsWith('/')) 'Could not resolve the MSYS builder script.'
    RunTool $bash @('--noprofile','--norc',$shellSource,$otpSource,$prefix,$OtpRoot,$vc,$python,$make)
    $phase = 'Windows replacement PE and export check'
    $built = Join-Path $otpSource 'lib/crypto/priv/lib/win32'
    $crypto = Join-Path $built 'crypto.dll'
    $callback = Join-Path $built 'crypto_callback.dll'
    AssertCandidatePE $crypto @('nif_init')
    AssertCandidatePE $callback @('get_crypto_callbacks','nif_init')
    Require (-not (Test-Path -LiteralPath (Join-Path $built 'otp_test_engine.dll'))) 'Unexpected optional test engine.'
    $phase = 'fresh private OTP copy and matching CRT'
    Copy-Item -LiteralPath $OtpRoot -Destination $verified -Recurse
    $replaced = Join-Path $verified $lib
    [IO.File]::Copy($crypto, (Join-Path $replaced 'crypto.dll'), $true)
    [IO.File]::Copy($callback, (Join-Path $replaced 'crypto_callback.dll'), $true)
    [IO.File]::Delete((Join-Path $replaced 'otp_test_engine.dll'))
    foreach ($name in @('msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')) {
        [IO.File]::Copy((Join-Path $VcRedist $name), (Join-Path $verified "erts-16.2/bin/$name"), $true)
    }
    $phase = 'maintained Windows runtime KAT and restart'
    $profile = Join-Path $WorkRoot 'runtime-profile'
    Initialize-PrivateDirectory $profile
    $env:USERPROFILE = $profile
    $env:HOME = $profile
    $env:TMP = $profile
    $env:TEMP = $profile
    $env:PATH = "$system;$env:SystemRoot"
    foreach ($name in @('ERL_AFLAGS','ERL_ZFLAGS','ERL_FLAGS','ERL_LIBS','ERL_INETRC','OPENSSL_CONF',
                       'OPENSSL_CONF_INCLUDE','OPENSSL_ENGINES','OPENSSL_MODULES')) {
        [Environment]::SetEnvironmentVariable($name, $null)
    }
    Push-Location -LiteralPath $profile
    try {
        $probe = Join-Path $PSScriptRoot 'otp_crypto_probe.erl'
        RunTool (Join-Path $verified 'bin/erlc.exe') @('-o',$profile,$probe)
        $env:CHRONOS_CRYPTO_PROBE_ROOT = $verified
        $erl = Join-Path $verified 'bin/erl.exe'
        $arguments = @('-noinput','-noshell','+S','2:2','-start_epmd','false','-pa',$profile,
            '-s','otp_crypto_probe','standalone','-s','init','stop')
        RunTool $erl $arguments
        RunTool $erl $arguments
    } finally { Pop-Location }
    $receipt = [ordered] @{
        otp = '28.3.1'; erts = '16.2'; openssl = '3.5.10'; msvc = "$kitVersion"; crt = $family
        msys_make_sha256 = $msysMakeBinarySha; msys_make_signer = $msysMakeSigner
        beam_sha256 = (Get-Hash (Join-Path $verified 'erts-16.2/bin/beam.smp.dll'))
        crypto_sha256 = (Get-Hash (Join-Path $replaced 'crypto.dll'))
        callback_sha256 = (Get-Hash (Join-Path $replaced 'crypto_callback.dll'))
    }
    $receipt | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $verified 'chronos-crypto-qa.json') -Encoding Ascii
    Copy-Item -LiteralPath (Join-Path $openssl 'LICENSE.txt') -Destination (Join-Path $verified 'CHRONOS-OPENSSL-LICENSE.txt')
    Write-Output 'PASS: Windows OTP 28.3.1 maintained OpenSSL 3.5.10 native crypto KAT'
} catch {
    Write-WindowsCryptoBlocker $phase -ToWorkerOutput
    exit 1
}
