#!/usr/bin/env bash
# Build the reference `xz` command-line tool from the vendored XZ Utils
# sources, into a scratch folder. The C sources are test tooling only; they
# are never part of a product.
#
#   scripts/build-reference.sh [output-dir]
#
# Uses the runner's C compiler and the vendored, pre-generated build system
# (vendor/xz/configure and its Makefile.in files), so no autotools need be
# installed. Builds liblzma and xz with `make -C src` (the tests and other
# optional subdirectories are not built). The `xz` binary is placed in the
# output dir (default: .build/reference).
set -eu
cd "$(dirname "$0")/.."
REPO="$PWD"

OUT="${1:-.build/reference}"
SRC="vendor/xz"
BUILD="$OUT/build"
# Resolve OUT to an absolute path so the log redirects work whether the
# caller passed a relative or absolute output dir.
case "$OUT" in
    /*) ;;
    *) OUT="$REPO/$OUT" ;;
esac
BUILD="$OUT/build"

if [ ! -x "$REPO/$SRC/configure" ]; then
    echo "build-reference: $SRC/configure not found or not executable" >&2
    exit 1
fi

rm -rf "$BUILD"
mkdir -p "$BUILD" "$OUT"

# Configure out of tree. --disable-nls keeps the build from needing gettext;
# the vendored po/ build files satisfy config.status either way.
(
    cd "$BUILD"
    "$REPO/$SRC/configure" --srcdir="$REPO/$SRC" \
        --disable-shared --enable-static --disable-doc --disable-nls \
        CC="${CC:-cc}" > "$OUT/configure.log" 2>&1
)

# Build liblzma and xz only; the tests and other subdirectories are not built.
# The autotools tools are passed as make variables set to `:` so make does not
# try to regenerate configure/Makefile.in from the autotools sources (which
# would need autoconf, automake, and gettext installed). The vendored tree
# ships the pre-generated build system, so regeneration is never needed.
make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)" -C "$BUILD/src" \
    AUTOCONF=: ACLOCAL=: AUTOMAKE=: AUTOHEADER=: MAKEINFO=: \
    > "$OUT/make.log" 2>&1

XZ_BIN="$BUILD/src/xz/xz"
if [ ! -x "$XZ_BIN" ]; then
    echo "build-reference: the xz binary was not built; see $OUT/make.log" >&2
    tail -20 "$OUT/make.log" >&2 || true
    exit 1
fi
cp "$XZ_BIN" "$OUT/xz"
echo "build-reference: built $OUT/xz ($("$OUT/xz" --version | head -1))"
