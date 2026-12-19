# Portable tests of the actual parent proof reader; no Windows account, network or package.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'MaintainedCryptoPhases.ps1')
. (Join-Path $PSScriptRoot 'SupportStoragePhases.ps1')
. (Join-Path $PSScriptRoot 'HostedProofMarkers.ps1')

function Get-ScriptAst([string] $Name) {
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot $Name), [ref] $tokens, [ref] $errors)
    if ($errors.Count -ne 0) { throw "Could not parse $Name." }
    return $ast
}
$driver = Get-ScriptAst 'Verify-Hosted.ps1'
$invoke = $driver.Find({ param($Node) $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
    $Node.Name -ceq 'Invoke-Proof' }, $false)
. ([scriptblock]::Create($invoke.Extent.Text))

# Any renamed package milestone must have a deliberately reviewed public receipt.
$build = Get-ScriptAst 'Build-Trial.ps1'
$packagePhases = @($build.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.CommandAst] -and
    $Node.GetCommandName() -ceq 'Start-BuildPhase' }, $true) | ForEach-Object { $_.CommandElements[1].Value })
if ((@($packagePhases | Sort-Object) -join ';') -cne (@($script:HostedPackagePhases | Sort-Object) -join ';')) {
    throw 'Hosted package phase catalog drifted.'
}

function Start-Process {
    param($FilePath, $ArgumentList, $WorkingDirectory, $RedirectStandardOutput, $RedirectStandardError,
        [switch] $Wait, [switch] $PassThru, $Credential, [switch] $LoadUserProfile)
    [IO.File]::WriteAllLines($RedirectStandardOutput, [string[]] $script:MockOut)
    [IO.File]::WriteAllLines($RedirectStandardError, [string[]] $script:MockErr)
    $process = [pscustomobject]@{ ExitCode = $script:MockExitCode }
    Add-Member -InputObject $process -MemberType ScriptMethod -Name Dispose -Value {} -PassThru
}
function New-FixtureStream([string[]] $Lines) {
    $text = if ($Lines.Count) { ($Lines -join "`n") + "`n" } else { '' }
    return [pscustomobject]@{ BaseStream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($text)) }
}
function Start-SupportProof([string] $Arguments) {
    $process = [pscustomobject]@{
        ExitCode = $script:MockExitCode
        StandardOutput = New-FixtureStream $script:MockOut
        StandardError = New-FixtureStream $script:MockErr
    }
    Add-Member -InputObject $process -MemberType ScriptMethod -Name Dispose -Value {
        $this.StandardOutput.BaseStream.Dispose()
        $this.StandardError.BaseStream.Dispose()
    }
    Add-Member -InputObject $process -MemberType ScriptMethod -Name WaitForExit -Value {
        param($Timeout)
        if ($Timeout -ne 60000 -or $script:MockWaitUnavailable) { throw 'Synthetic wait unavailable.' }
        return $true
    }
    return $process
}
function Assert-Proof([string] $Mode, $ExitCode, [string[]] $Stdout, [string[]] $Stderr, [string[]] $Public,
    [string] $ErrorText = '', [switch] $Fallback, [switch] $WaitUnavailable) {
    $script:MockOut = $Stdout
    $script:MockErr = $Stderr
    $script:MockExitCode = $ExitCode
    $script:MockWaitUnavailable = $WaitUnavailable.IsPresent
    $reported = [Collections.Generic.List[string]]::new()
    $failure = $null
    try {
        Invoke-Proof 'unexecuted-fixture.ps1' $Mode -StandardUser:($Mode -cin @('Host', 'Lifecycle', 'SupportStorage')) |
            ForEach-Object { $reported.Add($_) }
    } catch { $failure = $_.Exception }
    $expectedFailure = $ErrorText -cne ''
    if (($null -ne $failure) -ne $expectedFailure -or ($expectedFailure -and
        ($failure.Message -cne $ErrorText -or ($failure.Data['ChronosHostedPrerequisite'] -eq $true) -ne $Fallback.IsPresent)) -or
        (($reported -join "|") -cne ($Public -join "|"))) {
        throw ("Unexpected public result from synthetic " + $Mode + ' proof/exit case.')
    }
    if (@([IO.Directory]::EnumerateFileSystemEntries($tools)).Count -ne 0) { throw 'Proof captures were not removed.' }
}

$tools = Join-Path ([IO.Path]::GetTempPath()) ('chronos-proof-protocol-' + [Guid]::NewGuid().ToString('N'))
$fixture = $tools
$psExe = 'unexecuted-powershell'
$hiddenPass = 'PASS: innocuous text that is not an approved public receipt'
$hiddenBlock = 'BLOCKED: innocuous text that is not an approved public receipt'
[void] [IO.Directory]::CreateDirectory($tools)
try {
    foreach ($mode in 'Host', 'BeamTools', 'Maintained', 'StockDebug', 'Lifecycle', 'SupportStorage') {
        $terminal = $script:HostedProofTerminal[$mode]
        $fixed = if ($mode -ceq 'SupportStorage') { 'BLOCKED: standard-user private support storage missing or invalid completion marker' }
            else { 'Windows proof did not complete.' }
        $blocker = @(if ($mode -cne 'SupportStorage') { 'BLOCKED: Windows ' + $mode + ' proof missing successful terminal receipt' })
        $wrongTerminal = if ($mode -ceq 'Host') { $script:HostedProofTerminal.BeamTools } else { $script:HostedProofTerminal.Host }
        Assert-Proof $mode 0 @($terminal) @($hiddenBlock) @($terminal)
        Assert-Proof $mode 0 @($terminal, $terminal) @() $blocker $fixed
        Assert-Proof $mode 1 @($terminal, $hiddenPass) @($hiddenBlock) $blocker $fixed
        $noExit = if ($mode -ceq 'SupportStorage') {
            'BLOCKED: standard-user private support storage controller exit unavailable'
        } else { $fixed }
        Assert-Proof $mode $null @($terminal) @() $blocker $noExit
        Assert-Proof $mode 0 @($hiddenPass, ($terminal + ' innocent suffix'), $wrongTerminal) @($hiddenBlock) $blocker $fixed
    }

    $beam = $script:HostedProgressMarkers.BeamTools[0]
    $knownBeam = 'BLOCKED: Windows BEAM native tool failed'
    $beamBlock = 'BLOCKED: Windows BeamTools proof missing successful terminal receipt'
    Assert-Proof BeamTools 1 @($beam, "$beam suffix", $script:HostedProofTerminal.BeamTools) @($knownBeam, "$knownBeam suffix") @($beam, $knownBeam, $beamBlock) 'Windows proof did not complete.'
    Assert-Proof BeamTools 0 @($beam, $script:HostedProofTerminal.BeamTools) @($knownBeam) @($beam, $knownBeam, $beamBlock) 'Windows proof did not complete.'

    $native = 'PASS: Windows maintained crypto native prerequisites'
    $cryptoReason = 'BLOCKED: Windows crypto preinstalled MSYS2 gpgv.exe'
    $prerequisite = $script:HostedProofPrerequisite
    $maintainedFailed = 'BLOCKED: Windows Maintained proof missing successful terminal receipt'
    Assert-Proof Maintained 78 @($native) @($cryptoReason, "$cryptoReason suffix", $prerequisite) @($native, $cryptoReason, $prerequisite) 'Windows maintained crypto prerequisites blocked.' -Fallback
    Assert-Proof Maintained 78 @() @($prerequisite, $prerequisite) @($maintainedFailed) 'Windows proof did not complete.'
    Assert-Proof Maintained 78 @() @("$prerequisite suffix") @($maintainedFailed) 'Windows proof did not complete.'
    Assert-Proof Maintained 78 @($script:HostedProofTerminal.Maintained) @($prerequisite) @($maintainedFailed) 'Windows proof did not complete.'
    Assert-Proof Maintained 1 @() @($prerequisite) @($maintainedFailed) 'Windows proof did not complete.'

    $vs = 'PASS: Visual Studio active x64 toolset 14.52.37025 uses VC145'
    $crt = 'PASS: vcruntime140_1.dll version 14.52.37029.0 Microsoft Authenticode Valid'
    $phase = 'PASS: Windows package locked native Cargo tests'
    $stock = $script:HostedProofTerminal.StockDebug
    Assert-Proof StockDebug 0 @($vs, $crt, $phase, $native, "$crt suffix", $vs.Replace('VC145','VC143'), $stock) @() @(
        'PASS: approved Visual Studio x64 VC145 toolset', 'PASS: verified x64 Microsoft Authenticode vcruntime140_1.dll', $phase, $stock)

    $knownStage = 'BLOCKED: Windows staged check native wall replay process'
    $knownStudio = 'BLOCKED: Windows staged check studio check desktop loopback listener'
    $unknownStage = 'BLOCKED: Windows staged check synthetic unknown stage'
    Assert-Proof StockDebug 1 @() @($knownStage, $knownStudio, $unknownStage) @(
        $knownStage, $knownStudio, 'BLOCKED: Windows StockDebug proof missing successful terminal receipt') 'Windows proof did not complete.'

    $support = 'BLOCKED: standard-user private support storage private creation denied'
    $supportFail = 'BLOCKED: standard-user private support storage missing or invalid completion marker'
    Assert-Proof SupportStorage 1 @() @($support, "$support suffix") @() $support
    $supportGeneric = 'BLOCKED: standard-user private support storage'
    foreach ($phase in 'shared fixture setup', 'shared fixture refusal', 'shared fixture output check') {
        $receipt = "$supportGeneric $phase"
        Assert-Proof SupportStorage 1 @() @($receipt) @() $receipt
    }
    Assert-Proof SupportStorage 0 @($script:HostedProofTerminal.SupportStorage) @() @() "$supportGeneric controller wait unavailable" -WaitUnavailable
    foreach ($receipt in "$supportGeneric controller wait unavailable", "$supportGeneric controller exit unavailable") {
        if ((Read-SupportStorageMarker $receipt -Controller) -cne $receipt) { throw 'Controller classification cannot reach the public receipt.' }
    }
    Assert-Proof SupportStorage 1 @() @($supportGeneric) @() "$supportGeneric helper completion"
    Assert-Proof SupportStorage 1 @() @('BLOCKED: host preflight') @() "$supportGeneric host preflight"
    Assert-Proof SupportStorage 1 @($script:HostedProofTerminal.SupportStorage) @('BLOCKED: host preflight') @() $supportFail
    Assert-Proof SupportStorage 1 @() @($support, $support) @() $supportFail
    Assert-Proof SupportStorage 0 @($script:HostedProofTerminal.SupportStorage, $hiddenPass) @() @() $supportFail
    Write-Output 'PASS: public proof protocol rejects unknown text, wrong modes, missing exits, duplicate and false terminal receipts'
} finally { [IO.Directory]::Delete($tools, $true) }

# Exercise the same staged readiness gate and normal Windows stderr record types.
$studio = (Get-ScriptAst 'Test-Release.ps1').Find({
    param($Node) $Node -is [Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -ceq 'Assert-StagedStudioReady'
}, $false)
. ([scriptblock]::Create($studio.Extent.Text))

function Native-Stderr([string] $Text, [string] $Id = 'NativeCommandError') {
    return [Management.Automation.ErrorRecord]::new([Exception]::new($Text), $Id,
        [Management.Automation.ErrorCategory]::NotSpecified, $null)
}
function Assert-StudioFixture($ExitCode, [object[]] $Receipt, [string] $Expected = '', [switch] $Manual) {
    $failure = $null
    try { Assert-StagedStudioReady $ExitCode $Receipt -HostedProof:(-not $Manual) }
    catch { $failure = $_.Exception }
    if (-not $Expected -and -not $Manual) {
        if ($failure) { throw 'Valid staged studio readiness did not pass.' }
        return
    }
    if (-not $failure -or $failure.Message -cne 'Windows native DSP/listener check failed.' -or
        [string] $failure.Data['ChronosStagedStudioPhase'] -cne $Expected) {
        throw 'Unexpected staged studio verification classification.'
    }
    if ($Expected) {
        foreach ($mode in 'StockDebug', 'Maintained') {
            if (-not (Test-HostedProofMarker $mode "BLOCKED: Windows staged check $Expected" -Blocked)) {
                throw 'Known staged studio verification phase cannot reach the public receipt.'
            }
        }
    }
}

$fresh = 'Chronos Studio: native DSP ready on http://127.0.0.1:45678 (new).'
$loopback = 'chronos-studio: Cannot verify the private loopback listener.'
$unknown = Native-Stderr 'synthetic unexpected runtime stderr'
Assert-StudioFixture 1 @((Native-Stderr $loopback)) 'studio check desktop loopback listener'
Assert-StudioFixture 1 @((Native-Stderr $loopback NativeCommandErrorMessage)) 'studio check desktop loopback listener'
$occupied = 'chronos-studio: Port 0 is in use by an unverified process. No browser was opened. Retry with --port and a free local port.'
Assert-StudioFixture 1 @((Native-Stderr $occupied)) 'studio check port occupied'
foreach ($entry in (@{
    'The local studio connection check timed out.' = 'studio check loopback connect timeout'
    'The system denied the local studio connection.' = 'studio check loopback connect denied'
    'The local studio address is unavailable.' = 'studio check loopback address unavailable'
    'Cannot check the local studio connection.' = 'studio check loopback connect other failure'
}).GetEnumerator()) {
    Assert-StudioFixture 1 @((Native-Stderr ('chronos-studio: ' + $entry.Key + ' No browser was opened.'))) $entry.Value
}
Assert-StudioFixture 1 @($unknown) 'studio check nonzero exit'
Assert-StudioFixture $null @() 'studio check exit unavailable'
Assert-StudioFixture 0 @($fresh.Replace('(new)','(existing)')) 'studio check existing listener'
foreach ($validPort in @('1', '45679', '65535')) {
    Assert-StudioFixture 0 @($fresh.Replace('45678', $validPort))
}
foreach ($invalidPort in @('0', '01', '65536')) {
    Assert-StudioFixture 0 @($fresh.Replace('45678', $invalidPort)) 'studio check missing or invalid readiness receipt'
}
Assert-StudioFixture 0 @($fresh.Replace('127.0.0.1','127.0.0.2')) 'studio check missing or invalid readiness receipt'
Assert-StudioFixture 0 @($fresh, $unknown) 'studio check missing or invalid readiness receipt'
Assert-StudioFixture 0 @($fresh, $fresh) 'studio check missing or invalid readiness receipt'
Assert-StudioFixture 0 @('harmless fixture stdout', $fresh) 'studio check missing or invalid readiness receipt'
Assert-StudioFixture 1 @($fresh) 'studio check nonzero exit'
Assert-StudioFixture $null @($fresh) 'studio check exit unavailable'
Assert-StudioFixture 1 @((Native-Stderr $loopback)) -Manual
Write-Output 'PASS: staged studio readiness requires a clean native result and reports only fixed hosted phases'
