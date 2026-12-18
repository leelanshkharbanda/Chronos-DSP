param(
    [Parameter(Mandatory=$true)][ValidateSet('BeamTools')][string] $Mode,
    [Parameter(Mandatory=$true)][string] $BuildRoot
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../priv/windows/Security.ps1')
. (Join-Path $PSScriptRoot 'Package.ps1')

$phase = 'protected disposable Windows BEAM build paths'

function Require([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw $Message }
}

function Invoke-Checked([string] $Command, [string[]] $Arguments) {
    $policy = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $console = @(& $Command @Arguments 2>&1)
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $policy }
    if ($code -ne 0) {
        $diagnostic = $console -join "`n"
        $reason = switch -Regex ($diagnostic) {
            'please re-compile this module with an Erlang/OTP' { 'BEAM bytecode incompatible' ; break }
            'unknown[_ ]ca|certificate verify failed' { 'TLS certificate chain rejected' ; break }
            'registry signature|checksum mismatch' { 'registry signature or checksum rejected' ; break }
            'nxdomain|econnrefused|timeout' { 'network request failed or timed out' ; break }
            'lockfile.*(?:out of date|changes)|pending changes to the lockfile' { 'production lock disagreement' ; break }
            default { 'native tool failed' }
        }
        [Console]::Error.WriteLine(('BLOCKED: Windows BEAM ' + $reason))
        throw 'The pinned BEAM bootstrap command failed.'
    }
    return ($console -join "`n")
}

try {
    Require ($env:GITHUB_ACTIONS -ceq 'true' -and $env:RUNNER_ENVIRONMENT -ceq 'github-hosted' -and
        $env:GITHUB_REPOSITORY -ceq 'leelanshkharbanda/Chronos-DSP' -and
        $env:GITHUB_REF -ceq 'refs/heads/wayfinder/implementation' -and $env:GITHUB_EVENT_NAME -ceq 'push' -and
        $env:RUNNER_OS -ceq 'Windows' -and $env:RUNNER_ARCH -ceq 'X64' -and
        $PSVersionTable.PSVersion.Major -eq 5 -and $PSVersionTable.PSVersion.Minor -eq 1 -and
        [Environment]::Is64BitProcess) 'Only the disposable Windows x64 verification job is allowed.'
    $BuildRoot = [IO.Path]::GetFullPath($BuildRoot)
    $parent = [IO.Path]::GetFullPath($env:RUNNER_TEMP).TrimEnd('\')
    Require ([IO.Path]::GetDirectoryName($BuildRoot) -ieq $parent -and
        [IO.Path]::GetFileName($BuildRoot) -cmatch '\Achronos-tools-[a-f0-9]{32}\z') 'Use the protected verifier build folder.'
    Assert-PrivateItem $BuildRoot
    Require ($env:MIX_HOME -ieq (Join-Path $BuildRoot 'mix') -and $env:HEX_HOME -ieq (Join-Path $BuildRoot 'hex')) 'Use isolated Mix and Hex homes.'
    foreach ($name in @('HEX_UNSAFE_HTTPS','HEX_UNSAFE_REGISTRY','HEX_NO_VERIFY_REPO_ORIGIN',
        'HEX_MIRROR_URL','HEX_TRUSTED_MIRROR_URL')) {
        Require ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($name))) 'No alternate or unsafe registry configuration is allowed.'
    }
    Require ([string]::IsNullOrWhiteSpace($env:MIX_REBAR3) -and
        $env:REBAR_CACHE_DIR -ieq (Join-Path $BuildRoot 'rebar-cache')) 'Use only the isolated local Rebar installation.'
    Assert-PrivateItem $env:REBAR_CACHE_DIR
    Initialize-PrivateDirectory $env:MIX_HOME
    Initialize-PrivateDirectory $env:HEX_HOME

    $phase = 'exact Hex source and Rebar download hashes'
    $otpRoot = Join-Path $BuildRoot 'otp'
    $elixirRoot = Join-Path $BuildRoot 'elixir'
    $escript = Join-Path $otpRoot 'bin/escript.exe'
    $mix = Join-Path $elixirRoot 'bin/mix.bat'
    $hexSource = Join-Path $BuildRoot 'hex-source.tar.gz'
    $rebar = Join-Path $BuildRoot 'rebar3'
    foreach ($file in @($escript,$mix,$hexSource,$rebar)) { Assert-NormalPath $file }
    Require ((Get-Hash $hexSource) -ceq 'f8325b410131753aba91b28b341cac0b375a3f8f48db6560f58804135f8fa963' -and
        (Get-Hash $rebar) -ceq '924576737f0d3098e1fa4691e6f542bf61036d234c61ebdc18aafef8e2bccf67') 'Official Hex or Rebar source pin mismatch.'

    $phase = 'Hex 2.8.0 archive build with the pinned OTP toolchain'
    $env:MIX_ENV = 'prod'
    $tar = Join-Path ([Environment]::SystemDirectory) 'tar.exe'
    [void] (Invoke-Checked $tar @('-xf',$hexSource,'-C',$BuildRoot))
    $source = Join-Path $BuildRoot 'hex-a0e90d9519aebef0bc49b679a8caa9869e76b1e3'
    Assert-NormalPath $source
    $archive = Join-Path $BuildRoot 'hex-2.8.0.ez'
    Push-Location -LiteralPath $source
    try { [void] (Invoke-Checked $mix @('archive.build','-o',$archive)) }
    finally { Pop-Location }

    $phase = 'native Hex State OTP 28 and Rebar 3.25.1 activation'
    $probe = Join-Path $BuildRoot 'check-hex-state.exs'
    [IO.File]::WriteAllText($probe, @'
{:win32, _} = :os.type()
"1.19.5" = System.version()
"28" = to_string(:erlang.system_info(:otp_release))
"16.2" = to_string(:erlang.system_info(:version))
root = to_string(:code.root_dir())
"28.3.1" = root |> Path.join("releases/28/OTP_VERSION") |> File.read!() |> String.trim()
true = String.downcase(Path.expand(root)) == String.downcase(Path.expand(System.fetch_env!("CHRONOS_VERIFY_OTP_ROOT")))
{:ok, _} = Application.ensure_all_started(:hex)
Hex.State = Code.ensure_loaded!(Hex.State)
"2.8.0" = to_string(Application.spec(:hex, :vsn))
nil = Mix.Rebar.env_rebar_path(:rebar3)
path = Mix.Rebar.local_rebar_path(:rebar3)
{"escript.exe", [^path, "version"]} = Mix.Rebar.rebar_args(:rebar3, ["version"])
expected = "924576737f0d3098e1fa4691e6f542bf61036d234c61ebdc18aafef8e2bccf67"
^expected = path |> File.read!() |> then(&:crypto.hash(:sha256, &1)) |> Base.encode16(case: :lower)
'@)
    Push-Location -LiteralPath $BuildRoot
    try {
        [void] (Invoke-Checked $mix @('archive.install',$archive,'--force'))
        $actualRebar = Invoke-Checked $escript @($rebar,'version')
        Require ($actualRebar -match '\Arebar 3\.25\.1 on Erlang/OTP 28 Erts 16\.2(?:\s|\z)') 'Rebar did not run the approved version on the pinned OTP.'
        [void] (Invoke-Checked $mix @('local.rebar','rebar3',$rebar,'--force'))
        [void] (Invoke-Checked $mix @('run','--no-mix-exs','--no-start',$probe))
    } finally { Pop-Location }
    Write-Output 'PASS: Hex 2.8.0 compiled from official source, loaded Hex.State, and native Rebar 3.25.1 ran on OTP 28.3.1'

    $phase = 'fresh tracked production dependency snapshot'
    $repo = [IO.Path]::GetFullPath($env:CHRONOS_VERIFY_REPO)
    $sha = $env:GITHUB_SHA
    Require ($sha -cmatch '\A[a-f0-9]{40}\z') 'Invalid verified source commit.'
    $snapshot = Join-Path $BuildRoot 'dependency-input.zip'
    $project = Join-Path $BuildRoot 'dependency-project'
    Push-Location -LiteralPath $repo
    try {
        Require ((Invoke-Checked git @('rev-parse','HEAD')) -ceq $sha) 'Dependency snapshot does not match the reviewed event.'
        [void] (Invoke-Checked git @('archive','--format=zip',('--output=' + $snapshot),$sha,
            'mix.exs','mix.lock','.tool-versions','config'))
    } finally { Pop-Location }
    [IO.Compression.ZipFile]::ExtractToDirectory($snapshot,$project)
    Assert-NormalPath $project

    $phase = 'fresh exact locked production dependency resolution'
    Push-Location -LiteralPath $project
    try {
        $lock = Get-Hash 'mix.lock'
        [void] (Invoke-Checked $mix @('deps.get','--only','prod','--check-locked'))
        Require ((Get-Hash 'mix.lock') -ceq $lock) 'The production dependency lock changed.'
    } finally { Pop-Location }
    Write-Output 'PASS: fresh Windows Mix production dependencies resolved with the exact unchanged lock'
} catch {
    [Console]::Error.WriteLine(('BLOCKED: Windows BEAM ' + $phase))
    exit 1
}
