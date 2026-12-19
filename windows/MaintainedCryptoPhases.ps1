# Fixed public QA checkpoints only. Do not turn child diagnostics into log output.
$script:WindowsCryptoPhases = @(
    'protected hosted Windows x64 crypto driver',
    'protected crypto input paths',
    'fresh private crypto workspace',
    'native crypto worker protected-input fixture',
    'native crypto worker launch',
    'native crypto worker deadline',
    'native crypto worker result files',
    'native crypto worker exit with no fixed phase',
    'native crypto worker entered but exited with no fixed phase',
    'native crypto worker completion marker',
    'verified private crypto candidate activation',
    'crypto controller source unavailable',
    'no recognized maintained preflight phase',
    'preinstalled tools',
    'preinstalled VS2026 cl.exe',
    'preinstalled VS2026 link.exe',
    'preinstalled VS2026 nmake.exe',
    'preinstalled VS2026 dumpbin.exe',
    'preinstalled Windows SDK x64',
    'preinstalled native Perl and modules',
    'preinstalled NASM',
    'preinstalled MSYS2 runtime and public signature tools',
    'preinstalled MSYS2 bash.exe',
    'preinstalled MSYS2 cygpath.exe',
    'preinstalled MSYS2 gpg.exe',
    'preinstalled MSYS2 gpgv.exe',
    'preinstalled MSYS2 bsdtar.exe',
    'preinstalled MSYS2 msys-2.0.dll',
    'preinstalled MSYS2 msys-intl-8.dll',
    'preinstalled MSYS2 keyring release 20261203',
    'preinstalled Windows curl.exe',
    'preinstalled Windows cmd.exe',
    'preinstalled native Python',
    'approved matching Microsoft CRT',
    'pinned MSYS2 GNU Make',
    'pinned MSYS2 GNU Make HTTPS transfer and SHA256',
    'MSYS2 GNU Make detached signature and trusted signer',
    'single pinned MSYS2 GNU Make PE and imports',
    'MSYS2 GNU Make native cmd.exe version',
    'MSYS2 GNU Make native shell and recursive recipe',
    'pinned OTP and OpenSSL source hashes',
    'pinned stock OTP runtime and ABI',
    'verified source extraction and backport',
    'native OpenSSL 3.5.10 library build',
    'matching static OpenSSL archives',
    'OTP win32 crypto-only configure and make',
    'Windows replacement PE and export check',
    'fresh private OTP copy and matching CRT',
    'maintained Windows runtime KAT and restart'
)

$script:WindowsCryptoInputFixtureMarker = 'PASS: Windows native crypto worker returned a protected-input refusal with an existing private output'
$script:WindowsCryptoMakeMarker = 'PASS: Windows verified isolated MSYS2 GNU Make 4.4.1'

function Find-WindowsCryptoPhase([string] $Name) {
    # Array.IndexOf uses ordinal string equality; -cin uses cultural equivalents.
    $index = [Array]::IndexOf($script:WindowsCryptoPhases, $Name)
    if ($index -ge 0) { return $script:WindowsCryptoPhases[$index] }
}

function Read-WindowsCryptoPhase([string] $Line) {
    $prefix = 'BLOCKED: Windows crypto '
    if (-not $Line.StartsWith($prefix, [StringComparison]::Ordinal)) { return }
    Find-WindowsCryptoPhase ($Line.Substring($prefix.Length))
}

function Write-WindowsCryptoBlocker([string] $Phase, [switch] $ToWorkerOutput) {
    $label = Find-WindowsCryptoPhase $Phase
    if (-not $label) { $label = 'no recognized maintained preflight phase' }
    $destination = if ($ToWorkerOutput) { [Console]::Out } else { [Console]::Error }
    $destination.WriteLine(('BLOCKED: Windows crypto ' + $label))
}

function Read-WindowsCryptoWorkerResult([Nullable[int]] $ExitCode, [string] $OutputLog, [string] $ErrorLog,
    [string] $CompletionMarker, [string] $WorkerEntryMarker) {
    $failed = $null -eq $ExitCode -or $ExitCode -ne 0
    $reported = @(if ($failed -and [IO.File]::Exists($ErrorLog)) {
        Get-Content -LiteralPath $ErrorLog -ErrorAction Stop | ForEach-Object { Read-WindowsCryptoPhase $_ }
    })
    try {
        $lines = @(Get-Content -LiteralPath $OutputLog -ErrorAction Stop)
    } catch {
        # An unavailable stdout cannot erase a single exact refusal, or supply a PASS.
        if ($reported.Count -ne 1) { throw }
        $lines = @()
    }
    # The worker reports on the same private stream as its observed entry marker.
    $outputPhases = @(foreach ($line in $lines) { Read-WindowsCryptoPhase $line })
    if ($null -ne $ExitCode -and $failed) { $reported += $outputPhases }
    $failurePhase = if ($reported.Count -eq 1) { $reported[0] }
    elseif ($failed) {
        $entryIndex = if ($WorkerEntryMarker) { [Array]::IndexOf($lines, $WorkerEntryMarker) } else { -1 }
        if ($entryIndex -ge 0 -and $entryIndex -eq [Array]::LastIndexOf($lines, $WorkerEntryMarker)) {
            'native crypto worker entered but exited with no fixed phase'
        } else { 'native crypto worker exit with no fixed phase' }
    }
    return @{
        FailurePhase = $failurePhase
        MakeVerified = ([Array]::IndexOf($lines, $script:WindowsCryptoMakeMarker) -ge 0)
        Completed = (-not $failed -and $outputPhases.Count -eq 0 -and [Array]::IndexOf($lines, $CompletionMarker) -ge 0)
    }
}
