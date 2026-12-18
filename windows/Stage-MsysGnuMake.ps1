# Internal QA helper. The caller has already confined WorkRoot to the hosted builder.
$msysMakeSigner = '5F944B027F7FE2091985AA2EFA11531AA0AA7F57'
$msysMakeBinarySha = '91b7e155590d59db22e5eb0a3ffeec6350149f70f9ed2c242d133e584eb72fee'

function Assert-MsysMakePrerequisites([string] $MsysBin, [string] $Keyring, [string] $System) {
    foreach ($name in @('bash.exe','cygpath.exe','gpg.exe','gpgv.exe','bsdtar.exe','msys-2.0.dll','msys-intl-8.dll')) {
        $script:phase = 'preinstalled MSYS2 ' + $name
        $file = Join-Path $MsysBin $name
        RequireFile $file ('Missing official MSYS2 ' + $name)
        Assert-PeX64 $file
    }
    $script:phase = 'preinstalled MSYS2 keyring release 20261203'
    SameHash (Join-Path $Keyring 'msys2.gpg') 'f8bd4d9e2015a326f35d1d7574fae3a4c67ab03482457cd109ae81cf6698ab31'
    SameHash (Join-Path $Keyring 'msys2-trusted') 'a8d39040a7b6cc14bf4394b5d9c838443925c32b00a7d34e8729c972392dca04'
    SameHash (Join-Path $Keyring 'msys2-revoked') '62b67ba0217745c7df189092a70d6b7a5781577f6428a5391dccd897edb5756a'
    foreach ($name in @('curl.exe','cmd.exe')) {
        $script:phase = 'preinstalled Windows ' + $name
        RequireFile (Join-Path $System $name) 'Missing Windows system executable.'
    }
}

function Read-MsysProof([string] $Exe, [string[]] $Arguments) {
    $policy = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& $Exe @Arguments 2>$null)
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $policy }
    Require ($code -eq 0) 'MSYS2 verification command failed.'
    return $output
}

function Stage-MsysGnuMake([string] $MsysBin, [string] $Keyring, [string] $Work, [string] $System, [string] $Dumpbin) {
    $stage = Join-Path $Work 'msys-make'
    Initialize-PrivateDirectory $stage
    Require (@(Get-ChildItem -LiteralPath $stage -Force).Count -eq 0) 'Expected a fresh MSYS2 Make folder.'
    $pgpHome = Join-Path $stage 'verify'
    $toolBin = Join-Path $stage 'bin'
    Initialize-PrivateDirectory $pgpHome
    Initialize-PrivateDirectory $toolBin
    $archive = Join-Path $stage 'make.pkg.tar.zst'
    $sig = "$archive.sig"
    $url = 'https://repo.msys2.org/msys/x86_64/make-4.4.1-3-x86_64.pkg.tar.zst'
    $curl = Join-Path $System 'curl.exe'
    $cmd = Join-Path $System 'cmd.exe'
    $oldPath = $env:PATH
    Push-Location -LiteralPath $stage
    try {
        $env:PATH = "$MsysBin;$System;$env:SystemRoot"
        $script:phase = 'pinned MSYS2 GNU Make HTTPS transfer and SHA256'
        $download = @('--disable','--proto','=https','--fail','--silent','--connect-timeout','8','--max-time','20')
        RunTool $curl ($download + @('--max-filesize','514683','--output',$archive,$url))
        RunTool $curl ($download + @('--max-filesize','566','--output',$sig,"$url.sig"))
        SameHash $archive 'af0bdba17f06fe037f0194069adaa31a8fe45f1a11381501896aea1fae37bd5d'
        SameHash $sig '7f53c96aeb1a29d9917e2b00e9f709fbdc5b0458e6535e88b1fed69365191265'

        $script:phase = 'MSYS2 GNU Make detached signature and trusted signer'
        $masters = @('69985C5EB351011C78DF7F6D755B8182ACD22879',
            '6E8FEAFF9644F54EED90EEA0790AE56A1D3CFDDC','D55E7A6D7CE9BA1587C0ACACF40D263ECA25678A')
        $trust = @(Get-Content -LiteralPath (Join-Path $Keyring 'msys2-trusted'))
        foreach ($master in $masters) {
            Require (('{0}:4:' -f $master) -cin $trust) 'Expected official MSYS2 trust anchor is missing.'
        }
        $revocations = Get-Content -LiteralPath (Join-Path $Keyring 'msys2-revoked') -Raw
        Require ($revocations -notmatch ('(?i)' + $msysMakeSigner)) 'MSYS2 package signing key is revoked.'
        $ring = Join-Path $pgpHome 'msys2-public.gpg'
        # Import-export converts installed public keys without importing to a user keyring.
        RunTool (Join-Path $MsysBin 'gpg.exe') @('--no-options','--homedir',$pgpHome,'--batch','--no-tty',
            '--no-autostart','--output',$ring,'--import-options','import-export','--import',(Join-Path $Keyring 'msys2.gpg'))
        RequireFile $ring 'Failed to prepare an isolated MSYS2 public key set.'
        $status = @(Read-MsysProof (Join-Path $MsysBin 'gpgv.exe') @('--homedir',$pgpHome,'--keyring','msys2-public.gpg',
            '--status-fd','1',$sig,$archive))
        $valid = @($status | Where-Object { $_ -cmatch '^\[GNUPG:\] VALIDSIG ' })
        $bad = @($status | Where-Object { $_ -cmatch '^\[GNUPG:\] (EXPKEYSIG|EXPSIG|REVKEYSIG|BADSIG|ERRSIG|NO_PUBKEY) ' })
        $match = '^\[GNUPG:\] VALIDSIG {0} \S+ \S+ 0 4 0 1 10 00 {0}$' -f $msysMakeSigner
        Require ($valid.Count -eq 1 -and $valid[0] -cmatch $match -and $bad.Count -eq 0) 'Expected detached SHA-512 signature from MSYS2 signer.'

        $script:phase = 'single pinned MSYS2 GNU Make PE and imports'
        # Stream just the pre-verified member. PowerShell 5.1 pipelines are not binary-safe.
        $make = Join-Path $toolBin 'make.exe'
        $tar = Join-Path $MsysBin 'bsdtar.exe'
        Require ($tar -cmatch '\A[A-Za-z]:[\\/][A-Za-z0-9._\\/-]+\z') 'Expected ordinary MSYS2 path for cmd.exe.'
        RunTool $cmd @('/d','/c',"$tar -xOf $archive -- usr/bin/make.exe > $make")
        SameHash $make $msysMakeBinarySha
        Assert-PeX64 $make
        $imports = (Read-MsysProof $Dumpbin @('/nologo','/imports',$make)) -join [Environment]::NewLine
        $dlls = @([regex]::Matches($imports, '(?im)^\s+([a-z0-9_.-]+\.dll)[ \t]*\r?$') |
            ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() } | Sort-Object)
        Require (($dlls -join ',') -ceq 'kernel32.dll,msys-2.0.dll,msys-intl-8.dll') 'Unexpected MSYS2 Make PE dependencies.'

        $env:PATH = "$toolBin;$env:PATH"
        $script:phase = 'MSYS2 GNU Make native cmd.exe version'
        $version = @(Read-MsysProof $cmd @('/d','/c',"$make --version"))
        Require ('GNU Make 4.4.1' -cin $version -and 'Built for x86_64-pc-cygwin' -cin $version) 'Wrong native MSYS2 Make banner.'
        $recipe = @'
.PHONY: all child
all:
	@$(MAKE) --no-print-directory -f "$(lastword $(MAKEFILE_LIST))" child
child:
	@shopt -s nocasematch; [[ "$$(cygpath -alm "$$(command -v make.exe)")" == "$(EXPECTED)" ]]
	@printf '%s\n' CHRONOS_MSYS_MAKE_OK
'@
        $shell = @'
set -eu
case $(uname -s) in MSYS_NT-*) ;; *) exit 2;; esac
p=$(cygpath -u "$1")
cd -- "$(cygpath -u "$2")"
expected=$(cygpath -alm "$p")
actual=$(cygpath -alm "$(command -v make.exe)")
shopt -s nocasematch
[[ $actual == "$expected" ]]
"$p" --no-print-directory SHELL=/usr/bin/bash EXPECTED="$expected"
'@
        [IO.File]::WriteAllText((Join-Path $stage 'Makefile'), $recipe.Replace([string][char]13, '') + [char]10, [Text.Encoding]::ASCII)
        [IO.File]::WriteAllText((Join-Path $stage 'smoke.sh'), $shell.Replace([string][char]13, '') + [char]10, [Text.Encoding]::ASCII)
        $smoke = Read-MsysProof (Join-Path $MsysBin 'cygpath.exe') @('-u',(Join-Path $stage 'smoke.sh'))
        $script:phase = 'MSYS2 GNU Make native shell and recursive recipe'
        $check = @(Read-MsysProof (Join-Path $MsysBin 'bash.exe') @('--noprofile','--norc',$smoke,$make,$stage))
        Require ($check.Count -eq 1 -and $check[0] -ceq 'CHRONOS_MSYS_MAKE_OK') 'MSYS2 shell or recursive Make smoke failed.'
        return $make
    } finally {
        $env:PATH = $oldPath
        Pop-Location
    }
}
