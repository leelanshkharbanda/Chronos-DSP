# Shared by the runtime and the native-build installer. No inherited custom paths.
function Assert-NormalPath([string] $Path) {
    $cursor = [IO.Path]::GetFullPath($Path)
    for (; $cursor; $cursor = [IO.Path]::GetDirectoryName($cursor)) {
        $attr = $null
        try { $attr = [IO.File]::GetAttributes($cursor) }
        catch {
            $e = $_.Exception.GetBaseException()
            if ($e -isnot [IO.FileNotFoundException] -and $e -isnot [IO.DirectoryNotFoundException]) { throw }
        }
        if ($null -ne $attr -and ($attr -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Chronos does not use linked, redirected or reparse-point paths.'
        }
    }
}

function Get-LocalProfile {
    if ($env:OS -ne 'Windows_NT' -or -not [Environment]::Is64BitProcess -or
        $env:PROCESSOR_ARCHITECTURE -cne 'AMD64') {
        throw 'Chronos requires native Windows x64 and 64-bit Windows PowerShell.'
    }
    $path = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    if ($path -notmatch '^[A-Za-z]:\\') { throw 'Chronos requires a local Windows user profile.' }
    Assert-NormalPath $path
    $volume = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($path))
    if ($volume.DriveType -ne 'Fixed' -or $volume.DriveFormat -ne 'NTFS') {
        throw 'Chronos requires a local NTFS user profile for private data.'
    }
    return $path
}

function Get-UserSid { [Security.Principal.WindowsIdentity]::GetCurrent().User }

function Assert-PrivateItem([string] $Path) {
    Assert-NormalPath $Path
    $acl = Get-Acl -LiteralPath $Path
    $sid = Get-UserSid
    if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $sid.Value) {
        throw 'A Chronos private item is not owned by this Windows account.'
    }
    $allowed = @($sid.Value, 'S-1-5-18', 'S-1-5-32-544') # user, SYSTEM, Administrators
    foreach ($ace in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
        if ($ace.AccessControlType -eq 'Allow' -and $ace.IdentityReference.Value -notin $allowed) {
            throw 'A Chronos private item allows another Windows account access.'
        }
    }
}

function Initialize-PrivateDirectory([string] $Path) {
    Assert-NormalPath $Path
    if (-not [IO.Directory]::Exists($Path)) {
        $sid = Get-UserSid
        $acl = [Security.AccessControl.DirectorySecurity]::new()
        $acl.SetOwner($sid)
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($owner in @($sid, [Security.Principal.SecurityIdentifier]::new('S-1-5-18'))) {
            $rule = [Security.AccessControl.FileSystemAccessRule]::new($owner, 'FullControl',
                'ContainerInherit, ObjectInherit', 'None', 'Allow')
            $acl.AddAccessRule($rule)
        }
        [void] [IO.Directory]::CreateDirectory($Path, $acl)
    }
    Assert-PrivateItem $Path
}
