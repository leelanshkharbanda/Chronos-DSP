# Cross-platform tests for the parser and PE-header gate, never execute mock EXEs.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../priv/windows/Security.ps1')
. (Join-Path $PSScriptRoot 'Package.ps1')
$temp = Join-Path ([IO.Path]::GetTempPath()) ('Chronos package tests ' + [Guid]::NewGuid().ToString('N'))
[void] [IO.Directory]::CreateDirectory($temp)
function Reject([scriptblock] $Action) {
    $rejected = $false
    try { & $Action | Out-Null } catch { $rejected = $true }
    if (-not $rejected) { throw 'Expected the invalid test case to be rejected.' }
}
try {
    $fixture = Join-Path $temp 'fixture'
    $pe = [byte[]]::new(128)
    $pe[0] = 0x4d; $pe[1] = 0x5a
    $pe[60] = 64
    $pe[64] = 0x50; $pe[65] = 0x45
    $pe[68] = 0x64; $pe[69] = 0x86
    $pe[88] = 0x0b; $pe[89] = 0x02
    $names = @('bin/ChronosStudio.exe','bin/ChronosRun.exe','bin/ChronosSupport.exe','releases/start_erl.data',
        'erts-x/bin/erl.exe','erts-x/bin/beam.smp.dll','erts-x/bin/erlexec.dll',
        'lib/chronos-x/priv/native/chronos_dsp.dll','lib/chronos-x/priv/static/app.js',
        'lib/chronos-x/priv/windows/Platform.ps1','lib/chronos-x/priv/windows/ChronosStorage.exe','examples/open-field-wall.chronos.json',
        'notices/Chronos-LICENSE.txt')
    foreach ($name in $names) {
        $file = Join-Path $fixture $name
        [void] [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
        [IO.File]::WriteAllBytes($file, $pe)
    }
    $archive = Join-Path $temp 'trial.zip'
    $sha = Write-Package $fixture $archive 'v-test' ('a' * 40)
    $dest = Join-Path $temp 'verified release'
    $meta = Read-Package $archive $sha $dest
    if ($meta.id -cne 'v-test' -or @(Get-ChildItem $dest -Recurse -File).Count -ne $names.Count) {
        throw 'The fixture did not unpack exactly.'
    }
    Reject { Read-Package $archive ('b' * 64) (Join-Path $temp 'wrong hash') }
    Reject { Read-Package $archive $sha $dest } # No replacement of an existing file.
    foreach ($name in @('NUL.txt','/absolute','../escape','folder/./file','folder/file:stream','trailing.','one\two')) {
        Reject { Assert-PayloadPath $name }
    }
    foreach ($id in @('..','NUL.x','foo.','a/b',' foo')) { Reject { Assert-Id $id } }
    $arm = Join-Path $temp 'arm.dll'
    $pe[68] = 0x64; $pe[69] = 0xaa
    [IO.File]::WriteAllBytes($arm, $pe)
    Reject { Assert-PeX64 $arm }
    $meta.files += [pscustomobject] @{ path = 'BIN/CHRONOSSTUDIO.EXE'; sha256 = ('c' * 64); length = 128 }
    Reject { Read-Manifest $meta }
    $zip = [IO.Compression.ZipFile]::Open($archive, 'Update')
    try {
        $entry = $zip.GetEntry('release/bin/ChronosRun.exe')
        $sink = $entry.Open()
        try { $sink.SetLength(0); $sink.Write($pe, 0, $pe.Length) } finally { $sink.Dispose() }
    } finally { $zip.Dispose() }
    Reject { Read-Package $archive (Get-Hash $archive) (Join-Path $temp 'corrupt payload') }
    if ((Get-Hash (Join-Path $dest 'bin/ChronosRun.exe')) -cne
        (Get-Hash (Join-Path $fixture 'bin/ChronosRun.exe'))) {
        throw 'An invalid package changed already verified files.'
    }
    Write-Output 'Windows ZIP fixture: good unpack, wrong archive digest, unsafe paths, duplicates, wrong architecture, and changed payload checked.'
} finally { [IO.Directory]::Delete($temp, $true) }
