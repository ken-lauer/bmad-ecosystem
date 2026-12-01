#!/bin/bash
#
# Download the Fortran compiler for WebAssembly and the libraries Bmad needs: the release of
# the toolchain named in toolchain.env, unpacked in $BMAD_WASM_TOOLCHAIN
# (default ~/.cache/bmad-wasm-toolchain). Nothing is done if that release is already there.
#
# A toolchain built from source in that directory (see the toolchain's README) is left alone.

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/toolchain.env"

TC=${BMAD_WASM_TOOLCHAIN:-$HOME/.cache/bmad-wasm-toolchain}
host="$(uname -s | tr '[:upper:]' '[:lower:]')-$(uname -m)"
# TOOLCHAIN_BASE_URL: where the archives are, if not in the release on GitHub (EG a mirror).
base=${TOOLCHAIN_BASE_URL:-https://github.com/$TOOLCHAIN_REPO/releases/download/$TOOLCHAIN_VERSION}

if [ -d "$TC/llvm-project" ]; then
  echo "$TC holds a toolchain built from source: using it as it is."
  exit 0
fi
if grep -qx "version=$TOOLCHAIN_VERSION" "$TC/share/VERSION" 2>/dev/null; then
  echo "Toolchain $TOOLCHAIN_VERSION is in $TC"
  exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for archive in "bmad-wasm-toolchain-$host" bmad-wasm-toolchain-libs; do
  echo "Downloading $base/$archive.tar.zst"
  if ! curl -fsSL "$base/$archive.tar.zst" -o "$tmp/$archive.tar.zst"; then
    echo "ERROR: no $archive.tar.zst in release $TOOLCHAIN_VERSION of $TOOLCHAIN_REPO." >&2
    echo "If there is no compiler for this machine ($host), build the toolchain from source." >&2
    exit 1
  fi
done

rm -rf "$TC"
mkdir -p "$TC"
for archive in "$tmp"/*.tar.zst; do
  zstd -dc "$archive" | tar -xf - -C "$TC" --strip-components=1
done
cat "$TC/share/VERSION"
