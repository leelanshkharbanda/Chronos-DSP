param([Parameter(Mandatory=$true)][string] $Erl)
$ErrorActionPreference = 'Stop'

# Observe a released IPv4 loopback port separately from the Studio startup check.
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
try {
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
} finally { $listener.Stop() }

$eval = @(
    '[RawPort] = init:get_plain_arguments(), Port = list_to_integer(RawPort),'
    'Probe = fun(T) -> case gen_tcp:connect({127,0,0,1}, Port, [binary,{active,false}], T) of'
    '{ok,S} -> gen_tcp:close(S), accepted; {error,econnrefused} -> refused;'
    '{error,timeout} -> timeout; {error,_} -> other end end,'
    'Outcome = case Probe(300) of timeout -> [timeout,Probe(2000)]; First -> [First] end,'
    'io:put_chars(lists:join(47, lists:map(fun erlang:atom_to_list/1, Outcome))), io:nl(), halt(0).'
) -join ' '
$policy = $ErrorActionPreference
$previousExit = $global:LASTEXITCODE
try {
    $ErrorActionPreference = 'Continue'
    $global:LASTEXITCODE = $null
    $result = @(& $Erl -noshell -noinput +S 2:2 -start_epmd false -eval $eval -extra $port 2>&1)
    $status = $global:LASTEXITCODE
} finally {
    $global:LASTEXITCODE = $previousExit
    $ErrorActionPreference = $policy
}

$allowed = @('refused','accepted','other','timeout/refused','timeout/accepted','timeout/other','timeout/timeout')
if ($null -eq $status -or $status -ne 0 -or $result.Count -ne 1 -or $result[0] -isnot [string] -or
    [Array]::IndexOf($allowed, $result[0]) -lt 0) {
    throw 'Pinned Windows OTP did not return an approved closed-loopback observation.'
}
Write-Output ('OBSERVED: pinned OTP released IPv4 loopback at 300 ms then 2000 ms if needed: ' + $result[0])
