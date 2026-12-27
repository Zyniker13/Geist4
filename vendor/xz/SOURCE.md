# Vendored reference: XZ Utils

The reference implementation and its test files, vendored to test against.
They are test tooling only and are never part of the `XZ` product.

## What and where it came from

- **Project:** XZ Utils, the reference implementation of the `.xz` file format.
- **Release:** `v5.8.5` (the latest stable release when M0 started).
- **Source:** the project's git tag, taken with
  `git clone --depth 1 --branch v5.8.5 https://github.com/tukaani-project/xz.git`,
  never from a release tarball.
- **Tag commit:** `4ff438ec456af147cd881dc2e168c7d555ef5b51`
  (`git rev-parse HEAD` at the `v5.8.5` tag).
- **Backdoor check:** the ROADMAP forbids 5.6.0 and 5.6.1, the releases whose
  tarballs carried a backdoor in 2024. This is `v5.8.5`; `git describe --tags`
  confirms it and it is not 5.6.0 or 5.6.1. Checked when vendoring.

## What is vendored

- `vendor/xz/src/` — the `liblzma` and `xz` C sources (203 `.c`/`.h` files).
- `vendor/xz/tests/files/` — the reference test files (98 `.xz`/`.lzma`/`.lz`
  files plus the `README` that describes each).
- `vendor/xz/build-aux/`, `vendor/xz/m4/`, `vendor/xz/po/`, `vendor/xz/lib/`,
  `vendor/xz/debug/`, and the top-level `configure`, `Makefile.in`,
  `aclocal.m4`, `config.h.in`, `configure.ac`, `Makefile.am`, `COPYING`, and
  `COPYING.0BSD` — the pre-generated autotools build system, so
  `scripts/build-reference.sh` can build the `xz` tool with the runner's C
  compiler and no autotools installed. These generated files are not part of
  the upstream git tag; they were produced once with `autogen.sh` (autoconf,
  automake, libtool, gettext) and committed so CI needs no setup action.

A checksum of the vendored `src/` and `tests/files/` trees (the files that
matter for correctness), computed as
`find vendor/xz/src vendor/xz/tests/files -type f -exec shasum -a 256 {} \; |
sort -k2 | shasum -a 256`:

```
3225882309cdff2767941670099312d03e905103031ba91cb3dc2c096b2fca3c
```

## Licenses

- The `liblzma` and `xz` sources are **0BSD** (each file carries
  `SPDX-License-Identifier: 0BSD`; see `vendor/xz/COPYING.0BSD`).
- The test files and their `README` are **0BSD** (stated in
  `vendor/xz/tests/files/README`).
- The gnulib `lib/` sources (getopt) are **GPL-2.0-or-later**; they are only
  built when the system lacks a working `getopt`, which modern macOS and Linux
  do not, so they are not compiled in practice.
- The pre-generated autotools files (`configure`, `Makefile.in`, `m4/`,
  `build-aux/`, `aclocal.m4`, `config.h.in`) are derived from the upstream
  build system and carry the upstream licenses (0BSD for the project's own
  files, GPL/Autoconf exceptions for the generated tooling).

## Building the reference tool

`scripts/build-reference.sh` configures and builds `liblzma` and `xz` from
this tree with `make -C src`, and places the `xz` binary in `.build/reference`.
It uses the vendored pre-generated `configure`, so no autotools need be
installed. The C sources are never part of the product.
