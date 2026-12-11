# Log

Older log lines moved out of `STATUS.md` (kept there under 60 lines). Newest first.

- 2026-12-11: M0 harness + `expected-failures.txt` + starting pass counts (0/43) (`3747c0a`).
- 2026-12-11: vendored Go conformance archives + generated `expected.json` + decision 0001 (`d7f4228`).
- 2026-12-11: fixture generator + committed tar fixtures (`9b693ac`).
- 2026-12-11: `Tar` package skeleton, `check.sh`, CI (`c750b84`).
- 2026-12-11: repository set up with README, AGENTS, ROADMAP, and STATUS.

## M0 starting pass counts

Reader is a stub (`TarReader.read` throws `TarError.notImplemented`), so every archive fails. The harness loads all 43 archives and prints the pass count per source and per format; `expected-failures.txt` lists all 43, so the run is green and the list only ever shrinks.

```
fixtures: 0/4 passing
go:       0/39 passing
by format:
  GNU: 0/12, PAX: 0/10, USTAR: 0/5, <unknown>: 0/3,
  empty: 0/1, gnu: 0/1, pax: 0/1, ustar: 0/1, unknown: 0/9
```
