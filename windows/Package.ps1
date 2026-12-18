# Integrity checks shared by the builder and installer; the manifest is not a signature.
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$script:Limit = 512MB

function Assert-Id([string] $Value) {
    if ($Value -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z' -or $Value.EndsWith('.') -or
        $Value -match '\A(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(?:\.|\z)') {
        throw 'Invalid Chronos release ID.'
    }
}

function Assert-PayloadPath([string] $Name) {
    if (-not $Name -or $Name.Length -gt 200) { throw 'Invalid package path.' }
    foreach ($part in $Name.Split('/')) {
        if ($part -cnotmatch '\A[A-Za-z0-9_.+-]+\z' -or $part.EndsWith('.') -or
            $part -match '\A(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(?:\.|\z)') {
            throw 'Invalid package path.'
        }
    }
}

function Get-Hash([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Assert-PeX64([string] $Path) {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        if ($reader.BaseStream.Length -lt 94 -or $reader.ReadUInt16() -ne 0x5a4d) { throw 'Expected a Windows PE file.' }
        $reader.BaseStream.Position = 60
        $offset = $reader.ReadUInt32()
        if ($offset -lt 64 -or $offset -gt ($reader.BaseStream.Length - 26)) { throw 'Invalid PE header.' }
        $reader.BaseStream.Position = $offset
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0x8664) { throw 'Expected a Windows x64 PE file.' }
        $reader.BaseStream.Position = $offset + 24
        if ($reader.ReadUInt16() -ne 0x20b) { throw 'Expected Windows PE32+.' }
    } finally { $reader.Dispose() }
}

function Read-Manifest($Meta) {
    if ($null -eq $Meta -or $Meta.PSObject.Properties.Name.Count -ne 5 -or
        ($Meta.schema -isnot [int] -and $Meta.schema -isnot [long]) -or
        $Meta.schema -ne 1 -or $Meta.target -cne 'windows-x64' -or
        $Meta.id -isnot [string] -or $Meta.source -isnot [string] -or $Meta.source -cnotmatch '\A[0-9a-f]{40}\z') { throw 'Invalid Windows package manifest.' }
    Assert-Id $Meta.id
    $files = @{}
    $total = 0L
    foreach ($record in $Meta.files) {
        if ($null -eq $record -or $record.PSObject.Properties.Name.Count -ne 3 -or
            $record.path -isnot [string] -or $record.sha256 -isnot [string] -or
            $record.sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or
            ($record.length -isnot [int] -and $record.length -isnot [long]) -or
            $record.length -lt 0 -or $record.length -gt $script:Limit) { throw 'Invalid package record.' }
        Assert-PayloadPath $record.path
        $total += $record.length
        if ($files.Count -ge 10000 -or $total -gt $script:Limit -or $files.ContainsKey($record.path)) {
            throw 'The package has duplicate files or exceeds the file or size limit.'
        }
        $files[$record.path] = $record
    }
    foreach ($name in $files.Keys) {
        $parts = $name.Split('/')
        for ($n = 1; $n -lt $parts.Length; $n++) {
            if ($files.ContainsKey(($parts[0..($n - 1)] -join '/'))) { throw 'Package path collision.' }
        }
    }
    foreach ($required in @('bin/ChronosStudio.exe', 'bin/ChronosRun.exe', 'releases/start_erl.data',
                            'examples/open-field-wall.chronos.json', 'notices/Chronos-LICENSE.txt')) {
        if (-not $files.ContainsKey($required)) { throw 'A required release component is missing.' }
    }
    foreach ($pattern in @('\Aerts-[^/]+/bin/erl\.exe\z', '\Aerts-[^/]+/bin/beam\.smp\.dll\z',
            '\Aerts-[^/]+/bin/erlexec\.dll\z', '\Alib/chronos-[^/]+/priv/native/chronos_dsp\.dll\z',
            '\Alib/chronos-[^/]+/priv/static/app\.js\z', '\Alib/chronos-[^/]+/priv/windows/ChronosStorage\.exe\z', '\Alib/chronos-[^/]+/priv/windows/Platform\.ps1\z')) {
        if (@($files.Keys | Where-Object { $_ -cmatch $pattern }).Count -ne 1) {
            throw 'Missing or ambiguous Windows ERTS, DSP, launcher or Studio component.'
        }
    }
    return $files
}

function Write-Package([string] $Release, [string] $Output, [string] $Id, [string] $Source) {
    Assert-Id $Id
    Assert-NormalPath $Release
    Assert-NormalPath $Output
    $base = [IO.Path]::GetFullPath($Release).TrimEnd([char[]]@('/', '\')) + [IO.Path]::DirectorySeparatorChar
    $files = @(Get-ChildItem -LiteralPath $base -Recurse -Force -File | Sort-Object FullName)
    $records = @(
        foreach ($file in $files) {
            Assert-NormalPath $file.FullName
            $relative = $file.FullName.Substring($base.Length).Replace('\', '/')
            [ordered] @{ path = $relative; sha256 = (Get-Hash $file.FullName); length = $file.Length }
        }
    )
    $meta = [pscustomobject] [ordered] @{ schema = 1; target = 'windows-x64'; id = $Id; source = $Source; files = $records }
    $manifest = $meta | ConvertTo-Json -Depth 5 -Compress
    [void] (Read-Manifest (ConvertFrom-Json -InputObject $manifest))
    $temp = Join-Path ([IO.Path]::GetDirectoryName($Output)) ('.package-' + [Guid]::NewGuid().ToString('N'))
    try {
        $archive = [IO.Compression.ZipFile]::Open($temp, 'Create')
        try {
            $entry = $archive.CreateEntry('manifest.json')
            $entry.LastWriteTime = [DateTimeOffset]::new(2000, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
            $writer = [IO.StreamWriter]::new($entry.Open(), [Text.UTF8Encoding]::new($false))
            try { $writer.Write($manifest) } finally { $writer.Dispose() }
            foreach ($record in $records) {
                $entry = $archive.CreateEntry(('release/' + $record.path), 'Optimal')
                $entry.LastWriteTime = [DateTimeOffset]::new(2000, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
                $sourceFile = [IO.File]::OpenRead((Join-Path $base $record.path))
                try {
                    $sink = $entry.Open()
                    try { $sourceFile.CopyTo($sink) } finally { $sink.Dispose() }
                } finally { $sourceFile.Dispose() }
            }
        } finally { $archive.Dispose() }
        [IO.File]::Move($temp, $Output)
    } finally { [IO.File]::Delete($temp) }
    Get-Hash $Output
}

function Read-Package([string] $Archive, [string] $ExpectedHash, [string] $Destination) {
    if ($ExpectedHash -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Supply the trusted lowercase SHA-256 of the archive.' }
    Assert-NormalPath $Archive
    Assert-NormalPath $Destination
    $stream = [IO.FileStream]::new($Archive, 'Open', 'Read', 'Read')
    try {
        if ($stream.Length -gt $script:Limit) { throw 'ZIP exceeds the trial size limit.' }
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $actual = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
        if ($actual -cne $ExpectedHash) { throw 'Archive SHA-256 does not match the supplied digest.' }
        $stream.Position = 0
        $zip = [IO.Compression.ZipArchive]::new($stream, 'Read', $true)
        try {
            $entry = $zip.GetEntry('manifest.json')
            if ($null -eq $entry -or $entry.Length -gt 2MB -or $zip.Entries.Count -gt 10001) {
                throw 'Invalid or oversized ZIP manifest.'
            }
            $reader = [IO.StreamReader]::new($entry.Open(), [Text.UTF8Encoding]::new($false, $true))
            try {
                $raw = $reader.ReadToEnd()
                if ([Text.Encoding]::UTF8.GetByteCount($raw) -ne $entry.Length) { throw 'Manifest length mismatch.' }
            } finally { $reader.Dispose() }
            $meta = ConvertFrom-Json -InputObject $raw
            $left = Read-Manifest $meta
            if ((ConvertTo-Json -InputObject $meta -Depth 5 -Compress) -cne $raw) {
                throw 'The manifest is not canonical or has duplicate properties.'
            }
            $buffer = [byte[]]::new(65536)
            $count = 0
            foreach ($file in $zip.Entries) {
                if ($file.FullName -ceq 'manifest.json') { $count++; continue }
                if (-not $file.FullName.StartsWith('release/', [StringComparison]::Ordinal)) { throw 'Unexpected ZIP entry.' }
                $name = $file.FullName.Substring(8)
                $record = $left[$name]
                if ($null -eq $record -or $name -cne $record.path -or $file.Length -ne $record.length) {
                    throw 'Unexpected, duplicate or truncated ZIP entry.'
                }
                $left.Remove($name)
                $outPath = Join-Path $Destination $name
                [void] [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($outPath))
                $inputStream = $file.Open()
                try {
                    $out = [IO.FileStream]::new($outPath, 'CreateNew', 'Write', 'None')
                    try {
                        $remaining = $record.length
                        while (($size = $inputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                            $remaining -= $size
                            if ($remaining -lt 0) { throw 'ZIP entry exceeds its declared size.' }
                            $out.Write($buffer, 0, $size)
                        }
                        if ($remaining -ne 0) { throw 'There are missing bytes in the ZIP entry.' }
                        $out.Flush($true)
                    } finally { $out.Dispose() }
                } finally { $inputStream.Dispose() }
                if ((Get-Hash $outPath) -cne $record.sha256) { throw 'A payload SHA-256 does not match.' }
                if ([IO.Path]::GetExtension($name) -in @('.dll', '.exe')) { Assert-PeX64 $outPath }
            }
            if ($left.Count -ne 0 -or $count -ne 1) { throw 'Missing ZIP files or duplicate manifest.' }
            return $meta
        } finally { $zip.Dispose() }
    } finally { $stream.Dispose() }
}
