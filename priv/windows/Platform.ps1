param(
    [Parameter(Mandatory=$true, Position=0)][ValidateSet('desktop-data','runtime-dir','open-browser')][string] $Action,
    [Parameter(Position=1)][string] $Value
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Security.ps1')
try {
    if ($Action -eq 'open-browser') {
        if ($Value -cnotmatch '\Ahttp://127\.0\.0\.1:[0-9]{1,5}/desktop#[A-Za-z0-9_.-]+\z') {
            throw 'Incorrect studio browser address.'
        }
        Start-Process -FilePath $Value
        exit 0
    }

    if ($Action -eq 'runtime-dir') {
        $base = Join-Path (Get-LocalProfile) 'Chronos DSP Runtime'
        Initialize-PrivateDirectory $base
        $dir = Join-Path $base ([Guid]::NewGuid().ToString('N'))
        Initialize-PrivateDirectory $dir
        [Console]::WriteLine([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($dir)))
        exit 0
    }

    $root = Join-Path (Get-LocalProfile) 'Chronos DSP Data'
    Initialize-PrivateDirectory $root
    Initialize-PrivateDirectory (Join-Path $root 'scenes')
    Initialize-PrivateDirectory (Join-Path $root 'projects')
    $key = Join-Path $root 'launch.key'
    Assert-NormalPath $key
    if (-not [IO.File]::Exists($key)) {
        $temp = Join-Path $root ('.key-' + [Guid]::NewGuid().ToString('N'))
        $random = [Security.Cryptography.RandomNumberGenerator]::Create()
        $created = $false
        try {
            $bytes = [byte[]]::new(32)
            $random.GetBytes($bytes)
            $text = [BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
            $out = Open-NewPrivateFile $temp
            $created = $true
            try { $out.Write([Text.Encoding]::ASCII.GetBytes($text), 0, 64); $out.Flush($true) }
            finally { $out.Dispose() }
            Assert-PrivateItem $temp

            try { [IO.File]::Move($temp, $key) } # Exclusive publication; a competing first launch can win.
            catch [IO.IOException] { if (-not [IO.File]::Exists($key)) { throw } }
        } finally {
            $random.Dispose()
            if ($created) { [IO.File]::Delete($temp) }
        }
    }

    Assert-PrivateItem $key
    if (([IO.FileInfo]::new($key)).Length -ne 64) { throw 'Invalid private studio state.' }
    [Console]::WriteLine([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($root)))
    exit 0
} catch {
    [Console]::Error.WriteLine('Cannot initialize private Windows studio data or its browser.')
    exit 1
}
