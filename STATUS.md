# Status

- **Current milestone:** M5 (writer) — starting.
- **Last done:** M4 — streaming `TarStreamReader` (chunked `TarSource`, `next()` header + `readContentPiece` pieces, `inputBytesUsed`), four limits, parity, 1 GB memory, seeded fuzz. Pushed `0b320f9`, CI green (macOS 8m21s, ubuntu 2m7s).
- **Next step:** M5 (writer) — read `ROADMAP.md` M5 "Done when", then build.
- **Blocked on:** nothing.

## M4 progress (done)

- `Sources/Tar/TarSource.swift`: `TarSource` protocol, `ChunkedSource`, `TarLimits` (four `Int64` limits, default `Int64.max`), `BufferedSource` (one chunk + unconsumed tail; `takeExactly` snapshot/restore so a short read consumes nothing).
- `Sources/Tar/TarStreamReader.swift` (329): `next()` computes metadata only (never materializes content), `enforceLimits`, `readSpecialFile`; `TarStreamReaderContent.swift` (221): `readContentPiece(maxSize:)`, PAX 1.0 inline map parse; `TarStreamReaderSparse.swift` (61): streaming old-GNU sparse map; `TarStreamReaderPAX.swift` (84): `parsePAX` with the PAX record size limit.
- `docs/decisions/0005-streaming-and-limits.md`: one shared block-walker, `TarSource`, buffered reader never holds a whole entry, `inputBytesUsed` counts every byte, `TarLimits` = four `Int64` limits, fix the latent zero-block crash.
- `Tests/TarTests/TarStreamReaderTests.swift` (396): parity (every fixture + Go archive, chunk sizes 1…64), four limits tests (each stops a hostile archive with its exact `malformed` message), 1 GB memory test (peak under 16 MiB via a lazily-generated `PeakTrackingSource` + shared `PeakBox`).
- `Tests/TarTests/TarFuzzTests.swift`: seeded xorshift64 fuzz; mutates the fixtures + Go archives; reads each with both readers; every input reads or throws `TarError`, never a crash or a hang. 5,000 iterations by default (`TAR_FUZZ_ITERATIONS` env for the 100,000 full mode).

## M4 conformance (all green)

- Parity: streaming == one-shot for every fixture and Go archive at every chunk size 1…64.
- Memory: 1 GB archive streamed, peak bytes held under 16 MiB (54 s).
- Limits: `maxPAXRecordSize`, `maxNameLength`, `maxEntryCount`, `maxTotalSize` each stop a hostile archive with its error.
- Fuzz: 5,000 mutated archives (default), every input reads or errors, no crash or hang (5.7 s).
- Full suite: 58 tests, 0 failures (141.9 s). `scripts/check.sh` OK.

## Needs the Maintainer

- Nothing yet.

## Log

- 2026-12-12: M4 streaming reader + limits + parity + 1 GB memory + seeded fuzz; pushed `0b320f9`, CI green.
- 2026-12-12: M3 sparse files + decision 0004.
