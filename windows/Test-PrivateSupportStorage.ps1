$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../priv/windows/Security.ps1')

$profile = Get-LocalProfile
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
try {
    $sid = $identity.User
    $groups = @($identity.Groups | ForEach-Object { $_.Value })
    if ($PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -ne 1 -or
        $sid.IsWellKnown('LocalSystemSid') -or $groups -contains 'S-1-5-32-544') {
        throw 'Run in x64 Windows PowerShell 5.1 as a standard local user.'
    }
} finally { $identity.Dispose() }

function Save-Synthetic([string] $Destination) {
    $process = [Diagnostics.Process]::new()
    $process.StartInfo.FileName = $storage
    $process.StartInfo.Arguments = 'write-new "' + $Destination + '" ' + $payload.Length
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.CreateNoWindow = $true
    $process.StartInfo.RedirectStandardInput = $true
    try {
        [void] $process.Start()
        try { $process.StandardInput.BaseStream.Write($payload, 0, $payload.Length) }
        finally { $process.StandardInput.Close() }
        if (-not $process.WaitForExit(15000)) {
            $process.Kill()
            throw 'The native helper did not return.'
        }
        $process.ExitCode
    } finally { $process.Dispose() }
}

$fixture = Join-Path $profile ('Chronos storage check ' + [Guid]::NewGuid().ToString('N'))
Initialize-PrivateDirectory $fixture
try {
    $storage = Join-Path $fixture 'ChronosStorage.exe'
    $compiler = Join-Path ([Environment]::GetFolderPath('Windows')) 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    & $compiler '/nologo' '/target:exe' '/platform:x64' '/optimize+' ('/out:' + $storage) (Join-Path $PSScriptRoot 'Storage.cs')
    if ($LASTEXITCODE -ne 0) { throw 'The native helper did not compile with Windows .NET Framework.' }

    $destination = Join-Path $fixture 'private output'
    Initialize-PrivateDirectory $destination
    $file = Join-Path $destination 'synthetic report.json'
    $payload = [Text.Encoding]::UTF8.GetBytes('{"schema_version":1}' + "`n")
    if ((Save-Synthetic $file) -ne 0 -or -not [IO.File]::Exists($file) -or
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) -cne [Convert]::ToBase64String($payload)) {
        throw 'The helper did not publish the exact input bytes to a new file.'
    }

    Assert-PrivateItem $file
    if (-not (Get-Acl -LiteralPath $file).AreAccessRulesProtected) {
        throw 'The helper did not create the file with a protected ACL.'
    }
    [IO.File]::WriteAllText($file, 'keep my file')
    $before = (Get-FileHash -LiteralPath $file).Hash
    if ((Save-Synthetic $file) -ne 11 -or (Get-FileHash -LiteralPath $file).Hash -cne $before) {
        throw 'The helper changed a pre-existing file.'
    }

    $shared = Join-Path $fixture 'shared ACL fixture'
    Initialize-PrivateDirectory $shared
    $acl = Get-Acl -LiteralPath $shared
    $users = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-545')
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($users, 'ReadAndExecute', 'Allow'))
    Set-Acl -LiteralPath $shared -AclObject $acl
    if ((Save-Synthetic (Join-Path $shared 'must stay missing.json')) -ne 13 -or
        @(Get-ChildItem -LiteralPath $shared -Force).Count -ne 0 -or
        @(Get-ChildItem -LiteralPath $destination -Force).Count -ne 1) {
        throw 'The helper accepted a shared ACL or left staging files.'
    }

    Write-Output 'Windows standard-user helper qualified: private creation, existing-file preservation, shared-folder refusal.'
} finally { [IO.Directory]::Delete($fixture, $true) }
