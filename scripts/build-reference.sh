#!/usr/bin/env bash
# Build the reference `xz` command-line tool from the vendored XZ Utils
# sources, into a scratch folder. The C sources are test tooling only; they
# are never part of a product.
#
#   scripts/build-reference.sh [output-dir]
#
# Uses the runner's C compiler (no setup action). Builds the liblzma and xz
# sources from vendor/xz/ with a minimal configure, then places the `xz`
# binary in the output dir (default: .build/reference).
set -eu
cd "$(dirname "$0")/.."

OUT="${1:-.build/reference}"
SRC="vendor/xz"
mkdir -p "$OUT"

if [ ! -d "$SRC/src/liblzma" ]; then
    echo "build-reference: $SRC/src/liblzma not found; vendor the sources first" >&2
    exit 1
fi

BUILD="$OUT/build"
rm -rf "$BUILD"
mkdir -p "$BUILD"

# Configure and build liblzma, then xz, from the vendored sources. The
# vendored tree is a git checkout, so autogen may be needed; fall back to a
# direct compile if configure is not present.
if [ -x "$SRC/configure" ]; then
    ( cd "$BUILD" && "$SRC/configure" --disable-shared --enable-static \
        --disable-doc --disable-tests CC="${CC:-cc}" )
    ( cd "$BUILD" && make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)" \
        -C src/liblzma xz -C src/xz xz )
elif [ -f "$SRC/autogen.sh" ]; then
    ( cd "$SRC" && sh autogen.sh )
    ( cd "$BUILD" && "$SRC/configure" --disable-shared --enable-static \
        --disable-doc --disable-tests CC="${CC:-cc}" )
    ( cd "$BUILD" && make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)" )
else
    echo "build-reference: no configure or autogen.sh in $SRC" >&2
    exit 1
fi

# Locate the built xz binary.
XZ_BIN=""
for cand in "$BUILD/src/xz/xz" "$BUILD/src/xz/.libs/xz" "$BUILD/xz"; do
    if [ -x "$cand" ]; then XZ_BIN="$cand"; break; fi
done
if [ -z "$XZ_BIN" ]; then
    echo "build-reference: could not find the built xz binary" >&2
    exit 1
fi
cp "$XZ_BIN" "$OUT/xz"
echo "build-reference: built $OUT/xz"
