# Internal shortcut target; the installer puts this file in the private program store.
$ErrorActionPreference = 'Stop'
try {
    $active = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'active.json')))
    $id = $active.current
    if ($id -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z' -or $id.EndsWith('.') -or
        $id -match '\A(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(?:\.|\z)') {
        throw 'No active Windows trial. Run Manage-Trial.ps1 to install one.'
    }
    $studio = Join-Path $PSScriptRoot ("versions/{0}/bin/ChronosStudio.exe" -f $id)
    & $studio
    if ($LASTEXITCODE -ne 0) { throw 'Chronos Studio did not start. See the message above.' }
    exit 0
} catch {
    Write-Host $_.Exception.Message
    [void] (Read-Host 'Press Enter to close')
    exit 1
}
