# Approval for these fixed classifications does not allow generic native output.
$script:SupportStoragePhases = @(
    'standard-user preflight',
    'compiler',
    'private creation and owner',
    'private creation exists',
    'private creation missing',
    'private creation denied',
    'private creation io error',
    'private creation other exit',
    'private creation byte mismatch',
    'protected file check',
    'existing file unchanged',
    'shared fixture setup',
    'shared fixture refusal',
    'shared fixture output check',
    'cleanup'
)

$script:SupportStorageControllerPhases = @(
    'host preflight',
    'helper completion',
    'controller launch',
    'controller wait unavailable',
    'controller exit unavailable',
    'controller timeout',
    'missing or invalid completion marker'
)

function Read-SupportStorageMarker([string] $Line, [switch] $Controller) {
    $prefix = 'BLOCKED: standard-user private support storage '
    if (-not $Line.StartsWith($prefix, [StringComparison]::Ordinal)) { return }
    $phase = $Line.Substring($prefix.Length)
    if ($phase -cin $script:SupportStoragePhases -or
        ($Controller -and $phase -cin $script:SupportStorageControllerPhases)) { return $Line }
}
