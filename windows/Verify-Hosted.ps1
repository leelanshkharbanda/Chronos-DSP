# This driver refuses to build anywhere other than the disposable public Windows job.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or
    $env:GITHUB_REPOSITORY -cne 'leelanshkharbanda/Chronos-DSP' -or
    $env:GITHUB_REF -cne 'refs/heads/wayfinder/implementation' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
    $PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -ne 1 -or
    -not [Environment]::Is64BitProcess) { throw 'Requires the disposable public Windows x64 verification job.' }
$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'The disposable Windows VM could not provision a separate standard-user fixture.'
}

$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
. (Join-Path $repo 'priv/windows/Security.ps1')
. (Join-Path $PSScriptRoot 'Package.ps1')
. (Join-Path $PSScriptRoot 'HostedBeamEnvironment.ps1')
. (Join-Path $PSScriptRoot 'MaintainedCryptoPhases.ps1')
. (Join-Path $PSScriptRoot 'SupportStoragePhases.ps1')
. (Join-Path $PSScriptRoot 'HostedProofMarkers.ps1')
$system = [Environment]::SystemDirectory
$psExe = Join-Path $system 'WindowsPowerShell/v1.0/powershell.exe'
$fixture = Join-Path ([IO.Path]::GetPathRoot($system)) ('Chronos CI ' + [Guid]::NewGuid().ToString('N'))
$signIn = 'ChronosCI' + [Guid]::NewGuid().ToString('N').Substring(0, 10)
$password = ConvertTo-SecureString ([Guid]::NewGuid().ToString('N') + 'A2!') -AsPlainText -Force
$credential = [System.Management.Automation.PSCredential]::new(('.\' + $signIn), $password)
$account = $null
$tools = $null
$phase = 'isolated Windows fixture'
$verified = $false
$stockDebug = $false

function Receive-Pinned([string] $Url, [string] $File, [string] $Digest) {
    # The inbox executable avoids Windows PowerShell's heavy per-chunk progress
    # callback on the large OTP asset. Only its numeric exit code can be logged.
    $curl = Join-Path $system 'curl.exe'
    & $curl --disable --proto '=https' --proto-redir '=https' --fail --silent --location --retry 2 --retry-max-time 240 --connect-timeout 15 --max-time 180 --output $File $Url
    if ($LASTEXITCODE -ne 0) {
        $failure = [InvalidOperationException]::new('Pinned download failed.')
        $failure.Data['ChronosPinnedCurlCode'] = [int] $LASTEXITCODE
        throw $failure
    }
    $actual = (Get-FileHash -LiteralPath $File -Algorithm ('SHA' + (4 * $Digest.Length))).Hash
    if ($actual -ine $Digest) { throw 'Official distribution checksum mismatch.' }
}

function Start-SupportProof([string] $Arguments) {
    if (-not $signIn -or $null -eq $credential) { throw 'Missing standard-user fixture.' }
    $start = [Diagnostics.ProcessStartInfo]::new($psExe, $Arguments)
    $start.WorkingDirectory = $fixture
    $start.UseShellExecute = $false
    $start.LoadUserProfile = $true
    $start.Domain = '.'
    $start.UserName = $signIn
    $start.Password = $credential.Password
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    # Direct launch keeps the actual child handle for ExitCode after a timed wait.
    return [Diagnostics.Process]::Start($start)
}

function Invoke-Proof([string] $Script, [string] $Mode, [switch] $StandardUser) {
    # Never mirror unfiltered compiler, child-process or application output to public logs.
    $supportStorage = $Mode -ceq 'SupportStorage'
    if ($supportStorage -and -not $StandardUser) { throw 'Private support storage requires the standard test user.' }
    $out = Join-Path $tools ('capture-' + $Mode + '.out')
    $err = Join-Path $tools ('capture-' + $Mode + '.err')
    $params = @{
        FilePath = $psExe
        ArgumentList = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "' + $Script + '" -Mode ' + $Mode
        WorkingDirectory = $tools
        RedirectStandardOutput = $out
        RedirectStandardError = $err
        Wait = $true
        PassThru = $true
    }
    if ($StandardUser) {
        $params.WorkingDirectory = $fixture
        $params.Credential = $credential
        $params.LoadUserProfile = $true
    }
    if (-not $StandardUser) {
        $params.ArgumentList += ' -BuildRoot "' + $tools + '"'
    }
    if ($Mode -cnotin $script:HostedProofTerminal.Keys) { throw 'Unknown Windows proof mode.' }
    $expected = $script:HostedProofTerminal[$Mode]
    $process = $null
    $complete = $false
    try {
        try {
            $process = if ($supportStorage) { Start-SupportProof $params.ArgumentList } else { Start-Process @params }
        }
        catch {
            if ($supportStorage) { throw 'BLOCKED: standard-user private support storage controller launch' }
            throw 'Windows proof child could not start.'
        }
        if ($supportStorage) {
            $outFile = $null
            $errFile = $null
            try {
                $outFile = [IO.File]::Open($out, 'CreateNew')
                $errFile = [IO.File]::Open($err, 'CreateNew')
                [Threading.Tasks.Task[]] $captures = @(
                    $process.StandardOutput.BaseStream.CopyToAsync($outFile)
                    $process.StandardError.BaseStream.CopyToAsync($errFile)
                )
                $clock = [Diagnostics.Stopwatch]::StartNew()
                try { $finished = $process.WaitForExit(60000) }
                catch { throw 'BLOCKED: standard-user private support storage controller wait unavailable' }
                if (-not $finished) {
                    try {
                        & (Join-Path $system 'taskkill.exe') /PID $process.Id /T /F 2>&1 | Out-Null
                        [void] $process.WaitForExit(5000)
                    } catch {}
                } else {
                    $remaining = [int] [Math]::Max(0, (60000 - $clock.ElapsedMilliseconds))
                    try { $finished = [Threading.Tasks.Task]::WaitAll($captures, $remaining) }
                    catch { throw 'BLOCKED: standard-user private support storage missing or invalid completion marker' }
                }
                if (-not $finished) { throw 'BLOCKED: standard-user private support storage controller timeout' }
            } finally {
                if ($null -ne $outFile) { $outFile.Dispose() }
                if ($null -ne $errFile) { $errFile.Dispose() }
            }
        }

        $exitCode = $null
        try { $exitCode = $process.ExitCode } catch {}
        if ($supportStorage -and $null -eq $exitCode) {
            throw 'BLOCKED: standard-user private support storage controller exit unavailable'
        }
        $terminalCount = 0
        $stdoutCount = 0
        $progress = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        if ([IO.File]::Exists($out)) {
            foreach ($line in [IO.File]::ReadLines($out)) {
                $stdoutCount += 1
                if ($line -ceq $expected) { $terminalCount += 1; continue }
                $fixed = Read-HostedProgressMarker $Mode $line
                if ($fixed -and $progress.Add($fixed)) { Write-Output $fixed }
            }
        }
        $blocked = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $prerequisiteCount = 0
        $blockedCount = 0
        if ([IO.File]::Exists($err)) {
            foreach ($line in [IO.File]::ReadLines($err)) {
                if ($line -ceq $script:HostedProofPrerequisite) { $prerequisiteCount += 1 }
                if (Test-HostedProofMarker $Mode $line -Blocked) {
                    if (-not $blocked.Contains($line)) { $blocked.Add($line, $null) }
                    $blockedCount += 1
                }
            }
        }

        if ($supportStorage) {
            if ($exitCode -ne 0 -and $stdoutCount -eq 0 -and $blockedCount -eq 1) {
                switch -CaseSensitive (@($blocked.Keys)[0]) {
                    'BLOCKED: host preflight' { throw 'BLOCKED: standard-user private support storage host preflight' }
                    'BLOCKED: standard-user private support storage' {
                        throw 'BLOCKED: standard-user private support storage helper completion'
                    }
                    default {
                        $fixed = Read-SupportStorageMarker $_
                        if ($fixed) { throw $fixed }
                    }
                }
            }
            if ($exitCode -ne 0 -or $terminalCount -ne 1 -or
                $stdoutCount -ne 1 -or $blocked.Count -ne 0) {
                throw 'BLOCKED: standard-user private support storage missing or invalid completion marker'
            }
        } else {
            $fallback = $Mode -ceq 'Maintained' -and $exitCode -eq 78 -and $terminalCount -eq 0 -and $prerequisiteCount -eq 1
            foreach ($line in $blocked.Keys) {
                if ($fallback -or $line -cne $script:HostedProofPrerequisite) { Write-Output $line }
            }
            if ($fallback) {
                $cryptoPhases = @(foreach ($line in $blocked.Keys) { Read-WindowsCryptoPhase $line })
                if ($cryptoPhases.Count -ne 1) { Write-Output 'BLOCKED: Windows crypto no recognized maintained preflight phase' }
                $failure = [InvalidOperationException]::new('Windows maintained crypto prerequisites blocked.')
                $failure.Data['ChronosHostedPrerequisite'] = $true
                throw $failure
            }
            if ($null -eq $exitCode -or $exitCode -ne 0 -or $terminalCount -ne 1 -or $blocked.Count -ne 0) {
                Write-Output ('BLOCKED: Windows ' + $Mode + ' proof missing successful terminal receipt')
                throw 'Windows proof did not complete.'
            }
        }
        $complete = $true
    } finally {
        $captureClean = $true
        try { if ($null -ne $process) { $process.Dispose() } } catch { $captureClean = $false }
        foreach ($file in $out, $err) {
            try { [IO.File]::Delete($file) } catch { $captureClean = $false }
        }
        if (-not $captureClean) {
            Write-Output 'BLOCKED: Windows proof capture cleanup'
            if ($complete) { throw 'Windows proof capture cleanup failed.' }
        }
    }
    Write-Output $expected
}

try {
    $tools = Join-Path $env:RUNNER_TEMP ('chronos-tools-' + [Guid]::NewGuid().ToString('N'))
    Initialize-PrivateDirectory $tools
    $env:TEMP = $tools
    $env:TMP = $tools
    $env:REBAR_CACHE_DIR = Join-Path $tools 'rebar-cache'
    Initialize-PrivateDirectory $env:REBAR_CACHE_DIR
    [Environment]::SetEnvironmentVariable('MIX_REBAR3', $null)
    Clear-HostedHexOverrides
    $account = New-LocalUser -Name $signIn -Password $password
    $users = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-545')
    if ($account.SID.Value -notin @(Get-LocalGroupMember -SID $users | ForEach-Object { $_.SID.Value })) {
        Add-LocalGroupMember -SID $users -Member $account
    }
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in @($account.SID, (Get-UserSid), [Security.Principal.SecurityIdentifier]::new('S-1-5-18'))) {
        $rights = if ($sid.Value -eq $account.SID.Value) { 'ReadAndExecute' } else { 'FullControl' }
        $rule = [Security.AccessControl.FileSystemAccessRule]::new($sid, $rights,
            'ContainerInherit, ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    [void] [IO.Directory]::CreateDirectory($fixture, $acl)
    Copy-Item -LiteralPath $PSScriptRoot -Destination (Join-Path $fixture 'windows') -Recurse
    [void] [IO.Directory]::CreateDirectory((Join-Path $fixture 'priv'))
    Copy-Item -LiteralPath (Join-Path $repo 'priv/windows') -Destination (Join-Path $fixture 'priv/windows') -Recurse
    Copy-Item -LiteralPath (Join-Path $repo 'LICENSE') -Destination $fixture
    $proof = Join-Path $fixture 'windows/Test-Hosted.ps1'
    Invoke-Proof $proof Host -StandardUser
    $supportStorageBlocked = $false
    try { Invoke-Proof $proof SupportStorage -StandardUser }
    catch {
        $supportStorageBlocked = $true
        $fixed = Read-SupportStorageMarker $_.Exception.Message -Controller
        if ($fixed) { Write-Output $fixed }
        else { Write-Output 'BLOCKED: standard-user private support storage' }
    }
    $phase = 'tool manifest'
    $versions = @(Get-Content -LiteralPath (Join-Path $repo '.tool-versions'))
    if (($versions -join ';') -cne 'erlang 28.3.1;elixir 1.19.5-otp-28;rust 1.89.0') {
        throw 'The tool pin manifest must be reviewed when .tool-versions changes.'
    }
    $otpZip = Join-Path $tools 'otp.zip'
    $elixirZip = Join-Path $tools 'elixir.zip'
    $otpDir = Join-Path $tools 'otp'
    $elixirDir = Join-Path $tools 'elixir'
    $phase = 'official OTP ZIP download and checksum'
    Receive-Pinned 'https://github.com/erlang/otp/releases/download/OTP-28.3.1/otp_win64_28.3.1.zip' $otpZip 'dc01617f3b076aeab6e64eb2738ec82399f7716957337b6c8317aa5f74e18df4'
    Write-Output 'PASS: official OTP Windows x64 ZIP SHA-256'
    $phase = 'official Elixir ZIP download and checksum'
    Receive-Pinned 'https://github.com/elixir-lang/elixir/releases/download/v1.19.5/elixir-otp-28.zip' $elixirZip 'ca481510feb6dabc875bba43e44b25c7abafa53bd7a103639851b7aeace8a022'
    Write-Output 'PASS: official Elixir OTP28 ZIP SHA-256'
    $phase = 'checked ZIP extraction and native tool layout'
    [IO.Compression.ZipFile]::ExtractToDirectory($otpZip, $otpDir)
    [IO.Compression.ZipFile]::ExtractToDirectory($elixirZip, $elixirDir)
    $erl = @(Get-ChildItem -LiteralPath $otpDir -Recurse -File -Filter 'erl.exe' | Where-Object {
        $_.Directory.Name -eq 'bin' -and $_.Directory.Parent.Name -notlike 'erts-*'
    })
    $mix = @(Get-ChildItem -LiteralPath $elixirDir -Recurse -File -Filter 'mix.bat')
    if ($erl.Count -ne 1 -or $mix.Count -ne 1) { throw 'Unexpected pinned OTP or Elixir archive layout.' }
    Write-Output 'PASS: pinned native tool layout with one OTP launcher and one Mix entry'
    $env:PATH = $erl[0].Directory.FullName + ';' + $mix[0].Directory.FullName + ';' + $env:PATH

    $phase = 'pinned Windows OTP closed loopback timing'
    & (Join-Path $PSScriptRoot 'Test-HostedLoopback.ps1') -Erl $erl[0].FullName

    $hexSource = Join-Path $tools 'hex-source.tar.gz'
    $rebar = Join-Path $tools 'rebar3'
    $phase = 'official immutable Hex 2.8.0 source download and checksum'
    Receive-Pinned 'https://codeload.github.com/hexpm/hex/tar.gz/a0e90d9519aebef0bc49b679a8caa9869e76b1e3' $hexSource 'f8325b410131753aba91b28b341cac0b375a3f8f48db6560f58804135f8fa963'
    $phase = 'official Rebar 3.25.1 OTP28 compatible download and checksum'
    Receive-Pinned 'https://github.com/erlang/rebar3/releases/download/3.25.1/rebar3' $rebar '924576737f0d3098e1fa4691e6f542bf61036d234c61ebdc18aafef8e2bccf67'
    Write-Output 'PASS: immutable official Hex source and Rebar 3.25.1 SHA-256'
    $env:CHRONOS_VERIFY_REPO = $repo
    $env:CHRONOS_VERIFY_OTP_ROOT = $erl[0].Directory.Parent.FullName
    $env:MIX_HOME = Join-Path $tools 'mix'
    $env:HEX_HOME = Join-Path $tools 'hex'
    $env:RUSTUP_TOOLCHAIN = '1.89.0-x86_64-pc-windows-msvc'

    $phase = 'isolated Windows BEAM tool and dependency preflight'
    Invoke-Proof (Join-Path $PSScriptRoot 'Test-PinnedBeamBootstrap.ps1') BeamTools
    # The isolated user has read-only access to the fixture, no access to build tools.
    $phase = 'protected maintained crypto and unsigned Windows package'
    try {
        Invoke-Proof (Join-Path $PSScriptRoot 'Test-Hosted.ps1') Maintained
    } catch {
        if ($_.Exception.Data['ChronosHostedPrerequisite'] -ne $true) { throw }
        # A classified preflight exit occurred before source transfer or any package build.
        # Diagnose the app using known stock OTP once, never as a maintained-runtime fallback.
        $stockDebug = $true
        Write-Output 'BLOCKED: maintained crypto prerequisites. Continuing stock app-only diagnostics. Do not distribute.'
        $phase = 'protected stock app-only Windows package'
        Invoke-Proof (Join-Path $PSScriptRoot 'Test-Hosted.ps1') StockDebug
    }

    $phase = 'verified package fixture handoff'
    $archiveName = if ($stockDebug) { 'stock-debug-trial.zip' } else { 'maintained-trial.zip' }
    Copy-Item -LiteralPath (Join-Path $tools $archiveName) -Destination (Join-Path $fixture 'trial-a.zip')

    $phase = 'standard-user package lifecycle'
    Invoke-Proof $proof Lifecycle -StandardUser
    if ($stockDebug) {
        Write-Output 'PASS: stock app-only synthetic lifecycle. Maintained crypto remains blocked. Do not distribute.'
        $phase = 'maintained crypto qualification'
        throw 'Windows maintained crypto prerequisites blocked.'
    }
    Write-Output 'PASS: maintained unsigned package completed the standard-user synthetic lifecycle'
    if ($supportStorageBlocked) {
        $phase = 'standard-user private support storage'
        throw 'Private support storage proof was blocked.'
    }
    $verified = $true
} catch {
    $code = $_.Exception.Data['ChronosPinnedCurlCode']
    $safe = if ($code -is [int] -and $code -gt 0 -and $code -le 255) { ' Pinned download exit code ' + $code + '.' }
        else { '' }
    $stockHold = if ($stockDebug) { ' Stock diagnostics do not qualify maintained crypto.' } else { '' }
    throw ('Windows verification failed during ' + $phase + '.' + $safe + $stockHold + ' No artifacts were published.')
} finally {
    $fixtureClean = $true
    if ($null -ne $account) {
        # The entire VM, including this account's generated user profile, is discarded by GitHub.
        try { Remove-LocalUser -SID $account.SID -ErrorAction Stop } catch { $fixtureClean = $false }
    }
    foreach ($directory in $fixture, $tools) {
        try { if ($directory -and [IO.Directory]::Exists($directory)) { [IO.Directory]::Delete($directory, $true) } }
        catch { $fixtureClean = $false }
    }
    if (-not $fixtureClean) {
        Write-Output 'BLOCKED: Windows verifier isolated fixture cleanup'
        if ($verified) { throw 'Windows verifier isolated fixture cleanup failed.' }
    }
}
