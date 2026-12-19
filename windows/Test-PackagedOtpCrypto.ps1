param(
    [Parameter(Mandatory=$true)][string] $ReleaseRoot,
    [Parameter(Mandatory=$true)][string] $OtpRoot,
    [Parameter(Mandatory=$true)][string] $ProbeRoot
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or
    $env:GITHUB_REPOSITORY -cne 'leelanshkharbanda/Chronos-DSP' -or
    $env:GITHUB_REF -cne 'refs/heads/wayfinder/implementation' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
    $env:RUNNER_OS -cne 'Windows' -or $env:RUNNER_ARCH -cne 'X64' -or
    $PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -ne 1 -or
    -not [Environment]::Is64BitProcess) { throw 'Requires the approved disposable Windows x64 verification job.' }
. (Join-Path $PSScriptRoot '../priv/windows/Security.ps1')
. (Join-Path $PSScriptRoot 'Package.ps1')

$phase = 'packaged proof paths'
try {
    $ReleaseRoot = [IO.Path]::GetFullPath($ReleaseRoot)
    $OtpRoot = [IO.Path]::GetFullPath($OtpRoot)
    $ProbeRoot = [IO.Path]::GetFullPath($ProbeRoot)
    $root = [IO.Path]::GetFullPath($env:RUNNER_TEMP).TrimEnd('\') + '\'
    foreach ($path in @($ReleaseRoot,$OtpRoot,$ProbeRoot)) {
        Assert-NormalPath $path
        if (-not $path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid packaged proof path.' }
    }
    if ((Test-Path -LiteralPath $ProbeRoot) -or $ReleaseRoot -ieq $OtpRoot) { throw 'Use separate staged paths.' }
    Assert-PrivateItem $OtpRoot
    Assert-PrivateItem $ReleaseRoot
    $phase = 'packaged OTP receipt and object hashes'
    $receipt = Get-Content -LiteralPath (Join-Path $OtpRoot 'chronos-crypto-qa.json') -Raw | ConvertFrom-Json
    if ($receipt.otp -cne '28.3.1' -or $receipt.erts -cne '16.2' -or $receipt.openssl -cne '3.5.10') {
        throw 'The native crypto trial receipt is missing or incompatible.'
    }
    $hashes = @{
        'erts-16.2/bin/beam.smp.dll' = $receipt.beam_sha256
        'lib/crypto-5.8/priv/lib/crypto.dll' = $receipt.crypto_sha256
        'lib/crypto-5.8/priv/lib/crypto_callback.dll' = $receipt.callback_sha256
    }
    foreach ($item in $hashes.GetEnumerator()) {
        $stock = Join-Path $OtpRoot $item.Key
        $ship = Join-Path $ReleaseRoot $item.Key
        Assert-NormalPath $stock
        Assert-NormalPath $ship
        if ($item.Value -cnotmatch '\A[a-f0-9]{64}\z' -or (Get-Hash $stock) -cne $item.Value -or
            (Get-Hash $ship) -cne $item.Value) { throw 'Package differs from verified OTP objects.' }
    }
    $lib = Join-Path $ReleaseRoot 'lib'
    if ((Test-Path -LiteralPath (Join-Path $lib 'crypto-5.8/priv/lib/otp_test_engine.dll')) -or
        @(Get-ChildItem -LiteralPath $lib -Filter 'crypto-*').Count -ne 1) { throw 'Stale crypto payload.' }

    $versions = ((Get-Content -LiteralPath (Join-Path $ReleaseRoot 'releases/start_erl.data') -Raw).Trim()) -split '\s+'
    if ($versions.Count -ne 2 -or $versions[0] -cne '16.2' -or $versions[1] -cnotmatch '\A[0-9]+(\.[0-9]+){2}\z') {
        throw 'Incorrect staged version metadata.'
    }
    $boot = Join-Path $ReleaseRoot "releases/$($versions[1])/start_clean"
    Assert-NormalPath ($boot + '.boot')
    $phase = 'packaged boot with pinned DLLs'
    Initialize-PrivateDirectory $ProbeRoot
    $saved = @{}
    foreach ($name in @('ERL_AFLAGS','ERL_FLAGS','ERL_ZFLAGS','ERL_LIBS','ERL_INETRC','OPENSSL_CONF','OPENSSL_CONF_INCLUDE',
                       'OPENSSL_MODULES','OPENSSL_ENGINES',
                       'PATH','CHRONOS_CRYPTO_PROBE_ROOT','HOME','USERPROFILE','TEMP','TMP')) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name)
        [Environment]::SetEnvironmentVariable($name,$null)
    }
    try {
        foreach ($name in @('HOME','USERPROFILE','TEMP','TMP')) { [Environment]::SetEnvironmentVariable($name,$ProbeRoot) }
        $env:PATH = "$([Environment]::SystemDirectory);$env:SystemRoot"
        $env:CHRONOS_CRYPTO_PROBE_ROOT = $ReleaseRoot
        $erlc = Join-Path $OtpRoot 'bin/erlc.exe'
        $erl = Join-Path $ReleaseRoot 'erts-16.2/bin/erl.exe'
        $policy = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            & $erlc '-o' $ProbeRoot (Join-Path $PSScriptRoot 'otp_crypto_probe.erl') 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'Crypto proof module did not compile.' }
            & $erl '-noinput' '-noshell' '+S' '2:2' '-start_epmd' 'false' '-boot' $boot '-boot_var' 'RELEASE_LIB' $lib `
                '-pa' $ProbeRoot '-s' 'otp_crypto_probe' 'packaged' '-s' 'init' 'stop' 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'The packaged crypto KAT failed.' }
        } finally { $ErrorActionPreference = $policy }
    } finally {
        foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name,$saved[$name]) }
    }
    Write-Output 'PASS: actual Windows Mix release booted verified OpenSSL 3.5.10 and passed native crypto KAT'
} catch {
    [Console]::Error.WriteLine(('BLOCKED: Windows crypto ' + $phase))
    throw 'Packaged Windows crypto proof failed.'
}
