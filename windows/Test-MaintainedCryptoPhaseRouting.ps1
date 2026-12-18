# Portable diagnostic unit check. No native commands, downloads or runner changes.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'MaintainedCryptoPhases.ps1')
foreach ($name in @('protected crypto input paths','native crypto worker launch',
    'preinstalled MSYS2 gpgv.exe','preinstalled MSYS2 keyring release 20261203',
    'native crypto worker exit with no fixed phase','maintained Windows runtime KAT and restart')) {
    if ((Read-WindowsCryptoPhase ('BLOCKED: Windows crypto ' + $name)) -cne $name) {
        throw 'A fixed Windows crypto diagnostic did not survive forwarding.'
    }
}
foreach ($line in @('BLOCKED: Windows crypto invented message','BLOCKED: Windows crypto preinstalled MSYS2 gpgv.exe secret',
    'private data or local path','BLOCKED: Windows crypto C:\private\folder',
    'BLOCKED: WINDOWS CRYPTO preinstalled MSYS2 gpgv.exe')) {
    if (Read-WindowsCryptoPhase $line) { throw 'An unreviewed diagnostic survived forwarding.' }
}
Write-Output 'PASS: maintained crypto known controller and worker phases round-trip; unreviewed data does not'
