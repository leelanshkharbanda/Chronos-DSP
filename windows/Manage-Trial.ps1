param(
    [Parameter(Mandatory=$true)][ValidateSet('Install','Rollback','Uninstall','Status')][string] $Action,
    [string] $Archive,
    [string] $Sha256,
    [switch] $AllowUnsignedTrial
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../priv/windows/Security.ps1')
. (Join-Path $PSScriptRoot 'Package.ps1')

function Read-State {
    if (-not [IO.File]::Exists($activeFile)) { return [pscustomobject] @{ current = $null; previous = $null } }
    Assert-PrivateItem $activeFile
    if (([IO.FileInfo]::new($activeFile)).Length -gt 1024) { throw 'Invalid active-release state.' }
    $state = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($activeFile))
    if ($null -eq $state -or 'current' -notin $state.PSObject.Properties.Name -or
        'previous' -notin $state.PSObject.Properties.Name -or
        ($null -ne $state.previous -and ($null -eq $state.current -or $state.previous -ieq $state.current))) {
        throw 'Invalid active-release state.'
    }
    foreach ($id in @($state.current, $state.previous)) { if ($null -ne $id) { Assert-Id $id } }
    return $state
}

function Set-State($Current, $Previous) {
    $temporary = Join-Path $root ('.active-' + [Guid]::NewGuid().ToString('N'))
    try {
        $json = @{ current = $Current; previous = $Previous } | ConvertTo-Json -Compress
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        $out = [IO.FileStream]::new($temporary, 'CreateNew', 'Write', 'None')
        try { $out.Write($bytes, 0, $bytes.Length); $out.Flush($true) } finally { $out.Dispose() }
        if ([IO.File]::Exists($activeFile)) { [IO.File]::Replace($temporary, $activeFile, $null) }
        else { [IO.File]::Move($temporary, $activeFile) }
    } finally { [IO.File]::Delete($temporary) }
}

function Test-Installed([string] $Id) {
    Assert-Id $Id
    $candidate = Join-Path $versions $Id
    Assert-PrivateItem $candidate
    $metaFile = Join-Path $candidate 'installed-manifest.json'
    Assert-PrivateItem $metaFile
    if (([IO.FileInfo]::new($metaFile)).Length -gt 3MB) { throw 'Invalid installed manifest.' }
    $meta = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($metaFile))
    if ($meta.id -cne $Id) { throw 'Installed release ID does not match its manifest.' }
    $files = Read-Manifest $meta
    $candidateBase = $candidate.TrimEnd('\') + '\'
    foreach ($file in (Get-ChildItem -LiteralPath $candidate -Recurse -Force -File)) {
        if ($file.FullName -eq $metaFile) { continue }
        Assert-NormalPath $file.FullName
        $relative = $file.FullName.Substring($candidateBase.Length).Replace('\', '/')
        $record = $files[$relative]
        if ($null -eq $record -or $relative -cne $record.path -or $file.Length -ne $record.length -or
            (Get-Hash $file.FullName) -cne $record.sha256) { throw 'An installed file does not match its manifest.' }
        $files.Remove($relative)
    }
    if ($files.Count -ne 0) { throw 'An installed file is missing.' }
    & (Join-Path $PSScriptRoot 'Test-Release.ps1') -Release $candidate
}

function Initialize-Shortcut {
    $launchScript = Join-Path $root 'Run-Installed.ps1'
    $shortcut = Join-Path $root 'Chronos Studio.lnk'
    Assert-NormalPath $launchScript
    Assert-NormalPath $shortcut
    if (-not [IO.File]::Exists($launchScript)) {
        [IO.File]::Copy((Join-Path $PSScriptRoot 'Run-Installed.ps1'), $launchScript)
    }
    if (-not [IO.File]::Exists($shortcut)) {
        $shell = New-Object -ComObject WScript.Shell
        $link = $shell.CreateShortcut($shortcut)
        $link.TargetPath = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
        $link.Arguments = '-NoLogo -NoProfile -ExecutionPolicy RemoteSigned -File "' + $launchScript + '"'
        $link.WorkingDirectory = $root
        $link.Description = 'Open your private local Chronos Studio'
        $link.Save()
    }
}

$root = Join-Path (Get-LocalProfile) 'Chronos DSP Trial'
$versions = Join-Path $root 'versions'
$activeFile = Join-Path $root 'active.json'
$marker = Join-Path $root 'store.txt'
$markerValue = 'chronos-windows-x64-trial-v1'
$lockPath = Join-Path $root 'manager.lock'
if ($Action -eq 'Install') {
    if (-not $AllowUnsignedTrial -or -not $Archive -or $Sha256 -cnotmatch '\A[0-9a-f]{64}\z') {
        throw 'For a private unsigned trial provide -AllowUnsignedTrial, -Archive, and a digest received from the trusted builder.'
    }
    $Archive = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Archive)
    if ($Archive -notmatch '^[A-Za-z]:\\' -or -not [IO.File]::Exists($Archive)) { throw 'Choose an existing local ZIP file.' }
    Assert-NormalPath $Archive
}
Initialize-PrivateDirectory $root
Assert-NormalPath $lockPath
$lock = [IO.FileStream]::new($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
try {
    Assert-PrivateItem $lockPath
    if (-not [IO.File]::Exists($marker)) {
        if (@(Get-ChildItem -LiteralPath $root -Force | Where-Object { $_.Name -ne 'manager.lock' }).Count -ne 0) {
            throw 'The private program folder contains unrelated files. No files were replaced.'
        }
        [IO.File]::WriteAllText($marker, $markerValue)
    }
    Assert-PrivateItem $marker
    if (([IO.FileInfo]::new($marker)).Length -ne $markerValue.Length -or
        [IO.File]::ReadAllText($marker) -cne $markerValue) { throw 'This folder is not a Chronos program store.' }
    Assert-NormalPath $activeFile
    Initialize-PrivateDirectory $versions
    $state = Read-State

    switch ($Action) {
        'Install' {
            $stage = Join-Path $root ('.stage-' + [Guid]::NewGuid().ToString('N'))
            Initialize-PrivateDirectory $stage
            try {
                $meta = Read-Package $Archive $Sha256 $stage
                $dest = Join-Path $versions $meta.id
                Assert-NormalPath $dest
                if ([IO.Directory]::Exists($dest) -or [IO.File]::Exists($dest)) {
                    throw 'That release ID already exists. Use a distinct ID for an update.'
                }
                & (Join-Path $PSScriptRoot 'Test-Release.ps1') -Release $stage
                [IO.File]::WriteAllText((Join-Path $stage 'installed-manifest.json'), ($meta | ConvertTo-Json -Depth 5 -Compress))
                Initialize-Shortcut
                [IO.Directory]::Move($stage, $dest)
                Set-State $meta.id $state.current
                Write-Output "Active: $($meta.id). Open the shortcut at $root\Chronos Studio.lnk."
            } finally {
                if ([IO.Directory]::Exists($stage)) { [IO.Directory]::Delete($stage, $true) }
            }
        }
        'Rollback' {
            if ($null -eq $state.previous) { throw 'There is no previous version to roll back to.' }
            Test-Installed $state.previous
            Set-State $state.previous $state.current
            Write-Output "Active after rollback: $($state.previous). Projects were not changed."
        }
        'Uninstall' {
            $base = $versions.TrimEnd('\') + '\'
            foreach ($process in (Get-Process -Name erl,ChronosStudio,ChronosRun -ErrorAction SilentlyContinue)) {
                if ($process.Path -and $process.Path.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) {
                    throw 'Close the installed Studio and headless runs before uninstalling.'
                }
            }
            $installed = @(Get-ChildItem -LiteralPath $versions -Force)
            foreach ($release in $installed) {
                Assert-Id $release.Name
                Assert-NormalPath $release.FullName
                $manifest = Join-Path $release.FullName 'installed-manifest.json'
                if (-not $release.PSIsContainer -or -not [IO.File]::Exists($manifest) -or
                    ([IO.FileInfo]::new($manifest)).Length -gt 3MB) {
                    throw 'Unknown program folder entry; uninstall did not remove it.'
                }
                foreach ($item in (Get-ChildItem -LiteralPath $release.FullName -Recurse -Force)) {
                    Assert-NormalPath $item.FullName
                }
            }
            foreach ($name in @('Chronos Studio.lnk','Run-Installed.ps1')) {
                Assert-NormalPath (Join-Path $root $name)
            }
            Set-State $null $null
            foreach ($release in $installed) { [IO.Directory]::Delete($release.FullName, $true) }
            foreach ($name in @('Chronos Studio.lnk','Run-Installed.ps1')) {
                [IO.File]::Delete((Join-Path $root $name))
            }
            Write-Output 'Trial program removed. Private projects, scenes, and backups were kept.'
        }
        'Status' {
            if ($null -eq $state.current) { Write-Output 'No active Windows trial.' }
            else {
                Write-Output "Active: $($state.current)"
                Write-Output "Previous: $($state.previous)"
                Write-Output ('Headless: ' + (Join-Path $versions ($state.current + '/bin/ChronosRun.exe')))
                $support = Join-Path $versions ($state.current + '/bin/ChronosSupport.exe')
                if ([IO.File]::Exists($support)) { Write-Output ('Support preview: ' + $support) }
            }
        }
    }
} finally { $lock.Dispose() }
