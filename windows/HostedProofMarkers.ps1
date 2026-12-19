# Closed set of public receipts for the disposable Windows QA job.
$script:HostedProofTerminal = @{
    Host = 'PASS: Windows PowerShell 5.1, x64 C sharp PE, ZIP negative cases, user ACL and NTFS identity/replacement'
    BeamTools = 'PASS: fresh Windows Mix production dependencies resolved with the exact unchanged lock'
    Maintained = 'PASS: Maintained unsigned package passed staged native checks and actual packaged crypto KAT'
    StockDebug = 'PASS: Stock app-only package passed staged native checks. Unsupported crypto blocks distribution'
    Lifecycle = 'PASS: Unsigned staged upgrade, wrong digest and missing NIF rejection, rollback and uninstall retained the private project bytes'
    SupportStorage = 'PASS: Windows standard-user private support storage'
}

$script:HostedProofPrerequisite = 'BLOCKED: maintained prerequisites before source transfer'
$script:HostedPackagePhases = @(
    'initial x64 host and private input paths'
    'clean Git source'
    'official pinned OTP Elixir Rust and x64 target'
    'locked native Cargo tests'
    'locked production dependency resolution'
    'locked production dependency compilation'
    'production application and Rustler compilation'
    'pinned design token check without runtime configuration'
    'Mix release assembly and Windows ERTS layout'
    'signed x64 Microsoft CRT staging'
    'x64 launcher and private NTFS helper compilation'
    'public example and dependency inventory staging'
    'native staged NIF loopback replay and support self-test'
    'verified manifest and unsigned ZIP writing'
)
# One ordinal map for exact ordinary launcher stderr and its public phase.
$script:HostedStudioRefusals = [hashtable]::new([StringComparer]::Ordinal)
foreach ($item in (@{
    'Cannot start the bundled Windows x64 runtime. Check that this is a complete local Chronos release.' = 'studio check launcher runtime'
    'Cannot read or create private studio data. Check that the studio data directory is writable and accessible only to your user.' = 'studio check desktop private state'
    'The bundled crypto runtime did not start. Reinstall the release for your system.' = 'studio check desktop bundled crypto'
    'The private runtime or native DSP did not start. Use a complete release for your OS and processor.' = 'studio check desktop node or native DSP'
    'The studio did not start. Check the release and try another local port.' = 'studio check desktop application start'
    'Cannot verify the private loopback listener.' = 'studio check desktop loopback listener'
    'The local studio connection check timed out. No browser was opened.' = 'studio check loopback connect timeout'
    'The system denied the local studio connection. No browser was opened.' = 'studio check loopback connect denied'
    'The local studio address is unavailable. No browser was opened.' = 'studio check loopback address unavailable'
    'Cannot check the local studio connection. No browser was opened.' = 'studio check loopback connect other failure'
}).GetEnumerator()) { $script:HostedStudioRefusals.Add(('chronos-studio: ' + $item.Key), $item.Value) }
$script:HostedStudioConditions = @{
    NoExit = 'studio check exit unavailable'
    Nonzero = 'studio check nonzero exit'
    Existing = 'studio check existing listener'
    Invalid = 'studio check missing or invalid readiness receipt'
    Occupied = 'studio check port occupied'
}
$script:HostedStudioCheckPhases = @($script:HostedStudioRefusals.Values) + @($script:HostedStudioConditions.Values)

function Get-HostedStudioCheckBlocker([int] $Port, $ExitCode, [int] $New, [int] $Existing, [object[]] $Stderr) {
    $stage = $script:HostedStudioConditions
    if ($null -eq $ExitCode) { return $stage.NoExit }
    if ($ExitCode -eq 0) {
        if ($New -eq 0 -and $Existing -eq 1 -and $Stderr.Count -eq 0) { return $stage.Existing }
        return $stage.Invalid
    }
    if ($ExitCode -eq 1 -and $New -eq 0 -and $Existing -eq 0 -and $Stderr.Count -eq 1 -and
        $Stderr[0] -is [Management.Automation.ErrorRecord] -and
        $Stderr[0].FullyQualifiedErrorId -cin @('NativeCommandError', 'NativeCommandErrorMessage')) {
        $refusal = $Stderr[0].Exception.Message
        if ($refusal -ceq "chronos-studio: Port $Port is in use by an unverified process. No browser was opened. Retry with --port and a free local port.") {
            return $stage.Occupied
        }
        if ($script:HostedStudioRefusals.ContainsKey($refusal)) { return $script:HostedStudioRefusals[$refusal] }
    }
    return $stage.Nonzero
}

$script:HostedStagedPhases = @(
    'native wall replay process'
    'native wall frame contract'
    'wall propagation path changes'
    'invalid headless input exit code'
    'read-only support preview'
    'support preview allowlist'
    'unsigned update refusal exit code'
    'unsigned update refusal status'
    'private NTFS fixture setup'
    'native private CLI output'
    'native CLI replacement'
    'source project overwrite refusal'
    'exclusive NTFS publication'
) + $script:HostedStudioCheckPhases

function Read-HostedStagedPhase([string] $Name, [switch] $StudioOnly) {
    $phases = $script:HostedStagedPhases
    if ($StudioOnly) { $phases = $script:HostedStudioCheckPhases }
    $index = [Array]::IndexOf($phases, $Name)
    if ($index -ge 0) { return $phases[$index] }
}

$script:HostedBuildBlockers = @(
    'Visual C++ x64 compiler discovery and environment'
    'supported Visual Studio x64 CRT directory'
    'selected x64 Microsoft VC143 redist path'
    'selected x64 Microsoft VC145 redist path'
    'pinned Rust 1.89.0 install'
    foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
        foreach ($check in 'staged PE x64', 'Authenticode', 'Microsoft publisher', 'staged CRT version') { "$dll $check" }
        foreach ($status in 'UnknownError', 'NotSigned', 'HashMismatch', 'NotTrusted', 'NotSupportedFileFormat', 'Incompatible') {
            "$dll Authenticode $status"
        }
    }
)
$script:HostedProgressMarkers = @{
    BeamTools = @('PASS: Hex 2.8.0 compiled from official source, loaded Hex.State, and native Rebar 3.25.1 ran on OTP 28.3.1')
    Maintained = @(
        $script:WindowsCryptoInputFixtureMarker
        'PASS: Windows maintained crypto native prerequisites'
        'PASS: Windows verified isolated MSYS2 GNU Make 4.4.1'
        'PASS: Windows OTP 28.3.1 maintained OpenSSL 3.5.10 native crypto KAT'
        'PASS: actual Windows Mix release booted verified OpenSSL 3.5.10 and passed native crypto KAT'
    )
    Lifecycle = @(
        'PASS: Staged Chronos license and dependency inventories checked, not redistribution certification'
        'PASS: Separate non-elevated Windows user installed real unsigned ZIP with system-only PATH'
        'PASS: 2816 real native binary32 I/Q pairs match documented SHA-256 from a private project file'
    )
}
$script:HostedBlockers = @{
    Host = @('native PowerShell and x64 PE', 'new private launch file create and reopen', 'real NTFS ACL, file identity and replacement')
    Maintained = @(
        'maintained crypto preflight before source transfer'
        'pinned OTP source HTTPS and SHA-256'
        'pinned maintained OpenSSL source HTTPS and SHA-256'
        'native maintained OpenSSL and OTP build and KAT'
        'single maintained unsigned package build'
        'maintained package private extraction and native KAT'
    )
    StockDebug = @('stock app-only unsigned package build')
    Lifecycle = @(
        'standard-user host isolation and real unsigned install'
        'native raw replay and private project CLI open'
        'bad archive rejected and actual unsigned trial B activation'
        'missing native DSP rejected before activation'
        'rollback, reopen and uninstall retaining private bytes'
    )
    SupportStorage = @('standard-user private support storage')
}
$script:HostedBeamBlockers = @(
    'protected disposable Windows BEAM build paths'
    'exact Hex source and Rebar download hashes'
    'Hex 2.8.0 archive build with the pinned OTP toolchain'
    'native Hex State OTP 28 and Rebar 3.25.1 activation'
    'fresh tracked production dependency snapshot'
    'fresh exact locked production dependency resolution'
    'BEAM bytecode incompatible'
    'TLS certificate chain rejected'
    'registry signature or checksum rejected'
    'network request failed or timed out'
    'production lock disagreement'
    'native tool failed'
)

function Test-HostedProofMarker([string] $Mode, [string] $Line, [switch] $Blocked) {
    if ($Mode -cnotin $script:HostedProofTerminal.Keys) { return $false }
    $build = $Mode -cin @('Maintained', 'StockDebug')
    if (-not $Blocked) {
        if ($Line -ceq $script:HostedProofTerminal[$Mode] -or $Line -cin $script:HostedProgressMarkers[$Mode]) { return $true }
        if ($build -and $Line.StartsWith('PASS: Windows package ', [StringComparison]::Ordinal)) {
            return ($Line.Substring('PASS: Windows package '.Length) -cin $script:HostedPackagePhases)
        }
        return $false
    }

    if (-not $Line.StartsWith('BLOCKED: ', [StringComparison]::Ordinal)) { return $false }
    $name = $Line.Substring('BLOCKED: '.Length)
    if ($name -cin $script:HostedBlockers[$Mode] -or ($Mode -cne 'BeamTools' -and $name -ceq 'host preflight')) { return $true }
    if ($Mode -ceq 'SupportStorage') { return [bool](Read-SupportStorageMarker $Line) }
    if ($Mode -ceq 'BeamTools' -and $name.StartsWith('Windows BEAM ', [StringComparison]::Ordinal)) {
        return ($name.Substring('Windows BEAM '.Length) -cin $script:HostedBeamBlockers)
    }
    if (-not $build) { return $false }
    if ($name -cin $script:HostedBuildBlockers) { return $true }
    if ($name.StartsWith('Windows package ', [StringComparison]::Ordinal)) {
        return ($name.Substring('Windows package '.Length) -cin $script:HostedPackagePhases)
    }
    if ($name.StartsWith('Windows staged check ', [StringComparison]::Ordinal)) {
        return [bool](Read-HostedStagedPhase $name.Substring('Windows staged check '.Length))
    }
    if ($Mode -cne 'Maintained') { return $false }
    return ($Line -ceq $script:HostedProofPrerequisite -or [bool](Read-WindowsCryptoPhase $Line) -or $name -cin @(
        'Windows crypto packaged proof paths'
        'Windows crypto packaged OTP receipt and object hashes'
        'Windows crypto packaged boot with pinned DLLs'
    ))
}

function Read-HostedProgressMarker([string] $Mode, [string] $Line) {
    if (Test-HostedProofMarker $Mode $Line) { return $Line }
    if ($Mode -cnotin @('Maintained', 'StockDebug')) { return }
    # Never publish captured version numbers; convert strictly valid receipts to fixed summaries.
    if ($Line -cmatch '\APASS: Visual Studio active x64 toolset 14\.[34][0-9]\.[0-9]{4,6} uses VC143\z') {
        return 'PASS: approved Visual Studio x64 VC143 toolset'
    }
    if ($Line -cmatch '\APASS: Visual Studio active x64 toolset 14\.5[0-9]\.[0-9]{4,6} uses VC145\z') {
        return 'PASS: approved Visual Studio x64 VC145 toolset'
    }
    foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
        $crtReceipt = '\APASS: ' + [regex]::Escape($dll) + ' version 14\.[3-9][0-9]\.[0-9]{4,6}\.[0-9]{1,5} Microsoft Authenticode Valid\z'
        if ($Line -cmatch $crtReceipt) { return ('PASS: verified x64 Microsoft Authenticode ' + $dll) }
    }
}
