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
$folder = [IO.Path]::Combine([IO.Path]::GetTempPath(), [Guid]::NewGuid().ToString('N'))
[void] [IO.Directory]::CreateDirectory($folder)
try {
    $out = Join-Path $folder 'worker.out'
    $err = Join-Path $folder 'worker.err'
    $label = 'preinstalled native Python'
    $failure = 'BLOCKED: Windows crypto ' + $label
    $fallback = 'native crypto worker exit with no fixed phase'
    $marker = 'PASS: Windows maintained crypto native prerequisites'

    Set-Content -LiteralPath $err -Value $failure -Encoding Ascii
    $withoutStdout = Read-WindowsCryptoWorkerResult 1 $out $err $marker
    if ($withoutStdout.FailurePhase -cne $label -or $withoutStdout.Completed -or $withoutStdout.MakeVerified) {
        throw 'A fixed refusal must survive missing stdout without producing PASS.'
    }

    Set-Content -LiteralPath $out -Value @($script:WindowsCryptoMakeMarker, $marker) -Encoding Ascii
    Set-Content -LiteralPath $err -Value 'A routine worker note' -Encoding Ascii
    $unknown = Read-WindowsCryptoWorkerResult 1 $out $err $marker
    Set-Content -LiteralPath $err -Value @($failure, 'BLOCKED: Windows crypto preinstalled NASM') -Encoding Ascii
    $ambiguous = Read-WindowsCryptoWorkerResult 1 $out $err $marker
    Remove-Item -LiteralPath $err
    $missing = Read-WindowsCryptoWorkerResult 1 $out $err $marker
    foreach ($result in @($unknown, $ambiguous, $missing)) {
        if ($result.FailurePhase -cne $fallback -or $result.Completed -or -not $result.MakeVerified) {
            throw 'Missing, unrecognized or ambiguous refusals must stay blocked, even with completion output.'
        }
    }

    foreach ($exitCode in @($null, -1)) {
        $withoutSuccessfulExit = Read-WindowsCryptoWorkerResult $exitCode $out $err $marker
        if ($withoutSuccessfulExit.FailurePhase -cne $fallback -or $withoutSuccessfulExit.Completed) {
            throw 'Exact completion output cannot replace an observed exit zero.'
        }
    }

    $success = Read-WindowsCryptoWorkerResult 0 $out $err $marker
    if ($success.FailurePhase -or -not $success.Completed -or -not $success.MakeVerified) {
        throw 'Exact completion with exit zero must preserve both fixed markers.'
    }
    $entry = 'PROGRESS: Windows crypto worker script entered'
    foreach ($record in @(($entry + ' (note)'), $entry)) {
        Set-Content -LiteralPath $out -Value @($record, $record) -Encoding Ascii
        if ((Read-WindowsCryptoWorkerResult 1 $out $err $marker $entry).FailurePhase -cne $fallback) {
            throw 'Ordinary notes or duplicate records cannot confirm worker entry.'
        }
    }
    Set-Content -LiteralPath $out -Value @($entry, $script:WindowsCryptoMakeMarker) -Encoding Ascii
    $entered = Read-WindowsCryptoWorkerResult 1 $out $err $marker $entry
    if ($entered.FailurePhase -cne 'native crypto worker entered but exited with no fixed phase' -or $entered.Completed) {
        throw 'Exact entry must refine the blocker without confirming completion.'
    }
    if ((Read-WindowsCryptoWorkerResult 0 $out $err $marker $entry).Completed) {
        throw 'Neither entry nor exit zero can replace a missing completion marker.'
    }
    Set-Content -LiteralPath $err -Value $failure -Encoding Ascii
    if ((Read-WindowsCryptoWorkerResult 1 $out $err $marker $entry).FailurePhase -cne $label) {
        throw 'A fixed worker refusal must take priority over entry.'
    }

    Set-Content -LiteralPath $out -Value @($entry, $failure, $marker) -Encoding Ascii
    $both = Read-WindowsCryptoWorkerResult 1 $out $err $marker $entry
    if ($both.Completed -or $both.FailurePhase -cne $entered.FailurePhase) {
        throw 'Duplicate refusals across streams must stay blocked without a specific phase.'
    }
    Remove-Item -LiteralPath $err
    $fromOutput = Read-WindowsCryptoWorkerResult 1 $out $err $marker $entry
    if ($fromOutput.FailurePhase -cne $label -or $fromOutput.Completed) {
        throw 'A fixed stdout refusal must survive nonzero exit without stderr.'
    }
    foreach ($code in @($null, 0)) {
        $withoutNonzeroExit = Read-WindowsCryptoWorkerResult $code $out $err $marker $entry
        if ($withoutNonzeroExit.FailurePhase -ceq $label -or $withoutNonzeroExit.Completed) {
            throw 'A stdout refusal without an observed nonzero exit cannot certify a phase or completion.'
        }
    }
} finally {
    Remove-Item -LiteralPath $folder -Recurse
}
Write-Output 'PASS: maintained crypto known controller and worker phases round-trip; unreviewed data does not'
