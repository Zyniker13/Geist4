# 0001 — Generate the Go conformance expectations instead of hand-writing them

## Context

`ROADMAP.md` says the expected headers for the vendored Go `archive/tar`
archives go in `Tests/Conformance/go/expected.json` "by hand, with the Go test
name beside each." Hand-transcribing 63 entries across 39 archives from
`reader_test.go` is error-prone and would drift the moment the pinned Go
commit changes.

## Decision

Generate `expected.json` with a committed Go program,
`scripts/gen-go-expected.go`, that runs Go's own `archive/tar` reader over
every vendored archive and writes the headers (and any error) it reports,
along with the covering Go test name in a `go_test` field. The generator is a
build-time-only tool, like `scripts/gen-fixtures.py`: it needs a Go toolchain,
is not part of the Swift build, and is re-run only to refresh the file from a
new pinned Go commit.

## Consequences

- `expected.json` cannot drift from what Go's reader actually does, because it
  *is* the reader's output.
- The `go_test` field records provenance for every archive, satisfying the
  "Go test name beside each" requirement.
- A Go toolchain is a generator dependency, not a build dependency, so
  `scripts/check.sh` and CI are unaffected.
- The file is still committed, so the Swift harness and CI never need Go.
