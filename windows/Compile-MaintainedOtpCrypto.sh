#!/usr/bin/env bash
# Internal build stage invoked by Build-MaintainedOtpCrypto.ps1, not a release tool.
set -euo pipefail
[[ $# == 4 && $(uname -s) == MSYS_NT-* ]] || exit 2
export ERL_TOP=$(cygpath -u "$1")
ssl=$(cygpath -u "$2")
stock=$(cygpath -u "$3")
vcbin=$(cygpath -u "$4")
export SHELL=/usr/bin/bash PATH="$vcbin:$PATH"
cd "$ERL_TOP"
setup=$(./otp_build env_msys64)
eval "$setup"
[[ $OVERRIDE_TARGET == win32 && $CONFIG_SUBTYPE == win64 ]] || exit 2
[[ $(cygpath -am "$(command -v cl.exe)") == "$(cygpath -am "$vcbin/cl.exe")" ]] || exit 2
./otp_build configure --without-wx --without-javac --without-odbc \
  --with-ssl="$ssl" --disable-dynamic-ssl-lib --disable-otp-test-engine
rules=lib/crypto/c_src/win32/Makefile
grep -qx 'SSL_CRYPTO_LIBNAME = libcrypto_static' "$rules"
grep -qx 'SSL_SSL_LIBNAME = libssl_static' "$rules"
grep -qx 'DISABLE_OTP_TEST_ENGINE = yes' "$rules"
for header in erl_nif.h erl_nif_api_funcs.h erl_drv_nif.h; do
  cmp "erts/emulator/beam/$header" "$stock/erts-16.2/include/$header"
done
# Use the verified target ABI header even if configure added tool-specific comments.
cp "$stock/erts-16.2/include/erl_int_sizes_config.h" erts/include/win32/
make -j2 -C lib/crypto/c_src TARGET=win32 TYPE=opt opt
