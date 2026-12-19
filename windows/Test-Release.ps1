param([Parameter(Mandatory=$true)][string] $Release, [switch] $HostedProof)
$ErrorActionPreference = 'Stop'
if ($HostedProof) { . (Join-Path $PSScriptRoot 'HostedProofMarkers.ps1') }
$Release = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Release)
$studio = Join-Path $Release 'bin/ChronosStudio.exe'
$runner = Join-Path $Release 'bin/ChronosRun.exe'
$support = Join-Path $Release 'bin/ChronosSupport.exe'
$project = Join-Path $Release 'examples/open-field-wall.chronos.json'

function Assert-StagedStudioReady([int] $Port, $ExitCode, [object[]] $Receipt, [switch] $HostedProof) {
    $ready = "Chronos Studio: native DSP ready on http://127.0.0.1:$Port"
    $new = @($Receipt | Where-Object { $_ -is [string] -and $_ -ceq "$ready (new)." }).Count
    $existing = @($Receipt | Where-Object { $_ -is [string] -and $_ -ceq "$ready (existing)." }).Count
    $stderr = @($Receipt | Where-Object { $_ -isnot [string] })
    if ($null -ne $ExitCode -and $ExitCode -eq 0 -and $new -eq 1 -and $existing -eq 0 -and $stderr.Count -eq 0) { return }

    $failure = [InvalidOperationException]::new('Windows native DSP/listener check failed.')
    if ($HostedProof) { $failure.Data['ChronosStagedStudioPhase'] = Get-HostedStudioCheckBlocker $Port $ExitCode $new $existing $stderr }
    throw $failure
}

# Reserve and release a loopback port. If another process wins the race,
# the existing-instance/failed result is rejected rather than counted.
$probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$probe.Start()
$port = $probe.LocalEndpoint.Port
$probe.Stop()
$policy = $ErrorActionPreference
$previousExit = $global:LASTEXITCODE
try {
    $ErrorActionPreference = 'Continue'
    # Native invocation updates the global slot even when called from a script.
    $global:LASTEXITCODE = $null
    $receipt = @(& $studio --check --port $port 2>&1)
    $studioExit = $global:LASTEXITCODE
} finally {
    $global:LASTEXITCODE = $previousExit
    $ErrorActionPreference = $policy
}
Assert-StagedStudioReady $port $studioExit $receipt -HostedProof:$HostedProof

$cases = @{}
foreach ($variant in @('baseline', 'concrete-wall')) {
    $raw = & $runner $project --variant $variant --receiver rx1 --tick 7
    if ($LASTEXITCODE -ne 0) { throw 'Windows native wall-pair replay failed.' }
    $result = ConvertFrom-Json -InputObject ($raw -join "`n")
    $obs = $result.observations[0]
    if ($result.observations.Count -ne 1 -or $obs.tick -ne 7 -or $obs.receiver_id -cne 'rx1' -or
        $obs.effective_noise_seed -ne 8 -or $obs.engine.engine -cne 'native' -or $obs.samples.Count -eq 0) {
        throw 'Windows replay did not report the expected native tick-7 result.'
    }
    $cases[$variant] = $obs
}
$open = @($cases.baseline.frame.metrics.dsp_path_set.paths | ForEach-Object { $_.kind })
$wall = @($cases.'concrete-wall'.frame.metrics.dsp_path_set.paths | ForEach-Object { $_.kind })
if ('los' -notin $open -or 'los' -in $wall -or 'diffraction' -notin $wall -or 'transmission' -notin $wall) {
    throw 'The packaged wall exercise did not produce the expected path changes.'
}

& $runner $project --not-a-chronos-option 2>$null | Out-Null
if ($LASTEXITCODE -ne 2) { throw 'The packaged CLI did not preserve invalid-input exit 2.' }
Write-Output 'Windows x64 native DSP loaded; packaged wall pair replayed at tick 7; invalid input returned exit 2.'
$previewRaw = & $support diagnostics
if ($LASTEXITCODE -ne 0) { throw 'The packaged read-only support preview failed.' }
$preview = ConvertFrom-Json -InputObject ($previewRaw -join "`n")
$keys = ($preview.PSObject.Properties.Name | Sort-Object) -join ','
if ($keys -cne 'checks,platform,product,runtime,schema_version' -or
    $preview.platform.os -cne 'windows' -or $preview.platform.architecture -cne 'x86_64' -or
    $preview.checks.native_dsp -cne 'loaded') { throw 'Support preview was not the expected redacted native result.' }
$refusalRaw = & $support verify-update $project $project $project
if ($LASTEXITCODE -ne 3) { throw 'The packaged support command accepted an untrusted update.' }
$refusal = ConvertFrom-Json -InputObject ($refusalRaw -join "`n")
if ($refusal.code -cne 'no_trusted_update_key') { throw 'Unexpected support trust result.' }

$app = @(Get-ChildItem -LiteralPath (Join-Path $Release 'lib') -Directory -Filter 'chronos-*')
$helper = Join-Path $app[0].FullName 'priv/windows/Platform.ps1'
$storage = Join-Path $app[0].FullName 'priv/windows/ChronosStorage.exe'
$powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
$scratch64 = & $powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File $helper 'runtime-dir'
if ($LASTEXITCODE -ne 0) { throw 'Could not create private storage acceptance fixture.' }
$scratch = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($scratch64))
try {
    $supportFile = Join-Path $scratch 'support preview only.json'
    $saveRaw = & $support diagnostics --output $supportFile
    if ($LASTEXITCODE -ne 4 -or [IO.File]::Exists($supportFile)) {
        throw 'The Windows trial support launcher unexpectedly wrote a diagnostics file.'
    }
    $saveRefusal = ConvertFrom-Json -InputObject ($saveRaw -join "`n")
    if ($saveRefusal.code -cne 'private_save_unqualified') { throw 'Unexpected support save result.' }
    $outDir = Join-Path $scratch 'results with spaces'
    & $storage mkdir $outDir
    if ($LASTEXITCODE -ne 0) { throw 'Could not create a Windows private output directory.' }
    $output = Join-Path $outDir 'wall output.json'
    $path = Join-Path $outDir 'wall exercise.chronos.json'
    [IO.File]::Copy($project, $path)
    $sourceDigest = (Get-FileHash -LiteralPath $path).Hash
    & $runner $path --variant baseline --receiver rx1 --tick 7 --output $output
    if ($LASTEXITCODE -ne 0) { throw 'The packaged CLI could not write a Windows output file.' }
    $before = (Get-FileHash -LiteralPath $output).Hash
    & $runner $path --variant concrete-wall --receiver rx1 --tick 7 --output $output
    if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $output).Hash -eq $before) {
        throw 'The packaged CLI could not replace a distinct existing Windows output safely.'
    }
    & $runner $path --variant baseline --receiver rx1 --tick 7 --output $path 2>$null | Out-Null
    if ($LASTEXITCODE -ne 4 -or (Get-FileHash -LiteralPath $path).Hash -ne $sourceDigest) {
        throw 'The packaged CLI did not refuse to overwrite its input project.'
    }

    $pending = Join-Path $outDir 'pending'
    [IO.File]::WriteAllText($pending, 'new')
    & $storage publish $pending $output
    if ($LASTEXITCODE -ne 11 -or [IO.File]::ReadAllText($pending) -cne 'new') {
        throw 'Exclusive publication did not preserve both the candidate and known-good destination.'
    }
    Write-Output 'Windows private folder, existing output replacement, and exclusive known-good preservation passed.'
} finally { [IO.Directory]::Delete($scratch, $true) }
