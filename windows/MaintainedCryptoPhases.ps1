# Fixed public QA checkpoints only. Do not turn child diagnostics into log output.
$script:WindowsCryptoPhases = @(
    'protected hosted Windows x64 crypto driver',
    'protected crypto input paths',
    'fresh private crypto workspace',
    'native crypto worker launch',
    'native crypto worker deadline',
    'native crypto worker result files',
    'native crypto worker exit with no fixed phase',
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

function Read-WindowsCryptoPhase([string] $Line) {
    $prefix = 'BLOCKED: Windows crypto '
    if (-not $Line.StartsWith($prefix, [StringComparison]::Ordinal)) { return }
    $name = $Line.Substring($prefix.Length)
    if ($name -cin $script:WindowsCryptoPhases) { return $name }
}

function Write-WindowsCryptoBlocker([string] $Phase) {
    if ($Phase -cnotin $script:WindowsCryptoPhases) { $Phase = 'no recognized maintained preflight phase' }
    [Console]::Error.WriteLine(('BLOCKED: Windows crypto ' + $Phase))
}
