#!/bin/bash
# Refresca las librerias vendorizadas (libssh2 + OpenSSL) desde Homebrew arm64.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BREW="${BREW_PREFIX:-/opt/homebrew}"
LIB="$ROOT/Vendor/lib"
INC="$ROOT/Sources/CLibSSH2/include"
LIC="$ROOT/Packaging/Licenses"
mkdir -p "$LIB" "$INC" "$LIC"
for a in libssh2.a libcrypto.a libssl.a; do
  [ -e "$BREW/lib/$a" ] || { echo "falta $BREW/lib/$a (brew install libssh2 openssl@3)" >&2; exit 1; }
  cp -L "$BREW/lib/$a" "$LIB/$a"
done
for h in libssh2.h libssh2_sftp.h libssh2_publickey.h; do
  cp -L "$BREW/include/$h" "$INC/$h"
done
[ -f "$BREW/opt/libssh2/COPYING" ] && cp -L "$BREW/opt/libssh2/COPYING" "$LIC/libssh2-LICENSE.txt" || true
[ -f "$BREW/opt/openssl@3/LICENSE.txt" ] && cp -L "$BREW/opt/openssl@3/LICENSE.txt" "$LIC/openssl-LICENSE.txt" || true
lipo -info "$LIB"/*.a
echo "Vendor OK"
