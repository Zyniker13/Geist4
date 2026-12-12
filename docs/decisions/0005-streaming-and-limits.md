# 0005 — Streaming reader and limits

## Context

M4 requires a streaming reader that "takes input in chunks of any size and
hands each entry's header and then its content in pieces, never holding a
whole entry in memory, and gives the same entries as the one-shot call," plus
fixed limits (pax record size, name length, entry count, total size) that stop
hostile archives.

While scoping M4 I found a latent crash in the one-shot reader: an archive that
is a zero block followed by a partial (non-512) non-zero tail traps with
`Swift/Array.swift:430: Fatal error: Array index is out of range` (exit 133).
The `next()` end-of-archive check reads the "next block" with
`data[offset..<offset + 512]` without first checking that 512 bytes remain.
The M4 fuzz (100,000 mutated archives) would surface this as a crash, which the
roadmap forbids ("a malformed archive is an error, never a crash or a hang").

## Decision

1. **One shared block-walker.** Both the one-shot and streaming readers drive
   the same core `next()` logic, so they give the same entries. The only thing
   that differs is how bytes are pulled: the one-shot reads from a `[UInt8]`
   slice; the streaming reads from a `TarSource` in chunks of any size through
   an internal buffered reader.

2. **`TarSource` protocol.** `func read() throws -> [UInt8]?` returns the next
   chunk (any size) or `nil` at end of input. A `ChunkedSource` wraps a
   `[UInt8]` and hands it out in a fixed chunk size, which is how the parity
   test feeds the streaming reader at chunk sizes 1…64.

3. **Buffered reader.** The streaming reader keeps a small internal buffer
   (one 512-byte block plus the current content piece) and pulls from the
   source only when the buffer is short. It never holds a whole entry in
   memory: `readContent()` yields the current entry's content in pieces.

4. **`inputBytesUsed`.** The buffered reader counts every byte pulled from the
   source and exposes it as `inputBytesUsed`.

5. **`TarLimits`.** A public struct with `maxPAXRecordSize`, `maxNameLength`,
   `maxEntryCount`, and `maxTotalSize` (all `Int64`, default `Int64.max`).
   The reader checks each as it walks and throws `TarError.malformed` with a
   distinct message when one is exceeded.

6. **Fix the latent crash.** The end-of-archive check guards that 512 bytes
   remain before reading the "next block"; a zero block followed by a partial
   tail is now `malformed("truncated header block")`, not a trap.

## Consequences

- The one-shot `read(_:)` is unchanged in behavior for valid and previously
  handled archives; the partial-tail case now throws instead of trapping.
- The streaming reader is a new public type; the one-shot is not rewritten, so
  the M2/M3 conformance results are preserved.
- Limits default to unlimited, so existing callers are unaffected.
- The fuzz test feeds mutated archives through both readers and asserts every
  input either reads or throws — never traps.
