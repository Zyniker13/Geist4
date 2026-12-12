import Foundation

// MARK: - Verify-sample entry set
//
// The committed `verify-sample-<format>.tar` archives (in `Tests/Fixtures`)
// are the writer's own output, written in each format by `TarWriter`.
// `scripts/gen-fixtures.py --verify` reads them back with Python's `tarfile`
// and checks every entry against `verify-manifest.json`.
//
// This file is the single source of truth for the entry set and the archive
// bytes. Both the sync test (`TarVerifySampleTests`) and the generator
// script (`scripts/gen-verify-sample.swift`) build from `verifySampleEntries`
// and `verifySampleArchiveBytes`, so a writer change that alters the output
// is caught by the test, and the committed bytes never drift from the code.

/// A representative spread of entries: a normal file, a long name, a
/// non-ASCII name, a symlink, a directory, a big uid, a fractional mtime,
/// and a negative mtime (the last two only fit gnu/pax).
///
/// `kind` is the `tarfile` member type the entry maps to, recorded in the
/// manifest so `--verify` can check it.
public struct VerifySampleEntry: Sendable {
    public let name: String
    public let linkName: String
    public let mode: Int64
    public let uid: Int64
    public let gid: Int64
    public let modTimeSec: Int64
    public let modTimeNan: Int64?
    public let typeFlag: UInt8
    public let devMajor: Int64?
    public let devMinor: Int64?
    public let hasContent: Bool
    public let kind: String
}

/// The fixed content buffer every file entry carries. The same bytes are used
/// for every file, so the content SHA-256 is stable and known ahead of time.
public let verifySampleContent: [UInt8] = {
    var b = [UInt8]()
    for i in 0..<512 {
        b.append(UInt8(i % 251))
    }
    return b
}()

/// The canonical entry set the verify samples hold.
public let verifySampleEntries: [VerifySampleEntry] = [
    VerifySampleEntry(name: "file-512", linkName: "", mode: 0o644, uid: 1000, gid: 1000,
                      modTimeSec: 1700000000, modTimeNan: nil, typeFlag: 0x30,
                      devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
    VerifySampleEntry(name: String(repeating: "a", count: 155), linkName: "", mode: 0o644,
                      uid: 1000, gid: 1000, modTimeSec: 1700000000, modTimeNan: nil,
                      typeFlag: 0x30, devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
    VerifySampleEntry(name: "non-ascii-\u{e9}\u{4e2d}\u{6587}", linkName: "", mode: 0o644,
                      uid: 1000, gid: 1000, modTimeSec: 1700000000, modTimeNan: nil,
                      typeFlag: 0x30, devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
    VerifySampleEntry(name: "link-short", linkName: "file-512", mode: 0o777, uid: 1000,
                      gid: 1000, modTimeSec: 1700000000, modTimeNan: nil, typeFlag: 0x32,
                      devMajor: nil, devMinor: nil, hasContent: false, kind: "symlink"),
    VerifySampleEntry(name: "a-directory", linkName: "", mode: 0o755, uid: 1000, gid: 1000,
                      modTimeSec: 1700000000, modTimeNan: nil, typeFlag: 0x35,
                      devMajor: nil, devMinor: nil, hasContent: false, kind: "dir"),
    VerifySampleEntry(name: "big-uid", linkName: "", mode: 0o644, uid: 1 << 40, gid: 1000,
                      modTimeSec: 1700000000, modTimeNan: nil, typeFlag: 0x30,
                      devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
    VerifySampleEntry(name: "mtime-fraction", linkName: "", mode: 0o644, uid: 1000, gid: 1000,
                      modTimeSec: 1700000000, modTimeNan: 500_000_000, typeFlag: 0x30,
                      devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
    VerifySampleEntry(name: "mtime-negative", linkName: "", mode: 0o644, uid: 1000, gid: 1000,
                      modTimeSec: -5, modTimeNan: nil, typeFlag: 0x30,
                      devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
]

/// Build a `TarEntry` from a sample entry.
public func verifySampleTarEntry(_ s: VerifySampleEntry) -> TarEntry {
    let content: TarContent = s.hasContent
        ? TarContent(inline: verifySampleContent)
        : TarContent(inline: [])
    return TarEntry(
        name: s.name,
        linkName: s.linkName,
        mode: s.mode,
        uid: s.uid,
        gid: s.gid,
        modTimeSec: s.modTimeSec,
        modTimeNan: s.modTimeNan,
        typeFlag: s.typeFlag,
        size: s.hasContent ? Int64(verifySampleContent.count) : 0,
        devMajor: s.devMajor,
        devMinor: s.devMinor,
        content: content
    )
}

/// The archive bytes for `format`: the sample entries that fit it, written by
/// `TarWriter`. Entries that do not fit the format are skipped, mirroring the
/// per-entry skip in `scripts/gen-fixtures.py`.
public func verifySampleArchiveBytes(format: TarFormat) throws -> [UInt8] {
    let writer = TarWriter(format: format)
    var tarEntries: [TarEntry] = []
    for s in verifySampleEntries {
        let e = verifySampleTarEntry(s)
        do {
            _ = try writer.encode(TarArchive(entries: [e]))
            tarEntries.append(e)
        } catch {
            // Skipped: does not fit this format.
        }
    }
    return try writer.encode(TarArchive(entries: tarEntries))
}

/// The sample entries that fit `format`, in order.
public func verifySampleKeptEntries(format: TarFormat) -> [VerifySampleEntry] {
    let writer = TarWriter(format: format)
    var kept: [VerifySampleEntry] = []
    for s in verifySampleEntries {
        do {
            _ = try writer.encode(TarArchive(entries: [verifySampleTarEntry(s)]))
            kept.append(s)
        } catch {
            // Skipped: does not fit this format.
        }
    }
    return kept
}

/// The effective mtime a format preserves. ustar and gnu store the mtime in
/// an unsigned octal field, so they truncate the fraction (and cannot hold a
/// negative value); pax carries it in a pax record, so the fraction survives.
public func verifySampleEffectiveMtime(_ s: VerifySampleEntry, format: TarFormat) -> (sec: Int64, nan: Int64?) {
    if format.contains(.pax) {
        return (s.modTimeSec, s.modTimeNan)
    }
    return (s.modTimeSec, nil)
}

/// The bare format name for the sample file names.
public func verifySampleFormatLabel(_ format: TarFormat) -> String {
    if format.contains(.ustar) { return "ustar" }
    if format.contains(.gnu) { return "gnu" }
    if format.contains(.pax) { return "pax" }
    return "unknown"
}
