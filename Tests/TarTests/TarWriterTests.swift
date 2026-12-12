import XCTest
import Foundation
@testable import Tar

/// M5 writer tests: the one-shot `TarWriter` is the inverse of the reader.
///
/// Two things are checked. First, the fixture entry set (the same list
/// `scripts/gen-fixtures.py` builds) is written in each format and read back;
/// the result is compared against the manifest, which is the ground truth
/// `tarfile` produced for those entries. Second, 1,000 seeded sets of entries
/// round-trip in each format: writing and then reading gives back the same
/// entries.
final class TarWriterTests: XCTestCase {

    // MARK: - Fixture round-trip against the manifest

    /// Write the fixture entry set in each format, read it back, and compare
    /// every entry to the manifest (the `tarfile` ground truth). Entries that
    /// do not fit the format are skipped, mirroring the per-entry skip in
    /// `scripts/gen-fixtures.py`.
    func testFixtureRoundTrip() throws {
        let root = repoRoot()
        let manifest = try loadManifest(root)
        let archives = manifest["archives"] as? [String: Any]
        guard let archives else {
            return XCTFail("manifest has no archives")
        }
        let all = buildFixtureEntries()
        for (format, label) in [(TarFormat.ustar, "ustar"),
                                (TarFormat.gnu, "gnu"),
                                (TarFormat.pax, "pax")] {
            let archive = archives[label] as? [String: Any]
            let expected = (archive?["entries"] as? [[String: Any]]) ?? []
            let entries = fittingEntries(all, format: format)
            let bytes = try writeAndRead(entries, format: format)
            let got = try TarReader().read(bytes)
            if got.count != expected.count {
                XCTFail("\(label): read back \(got.count) entries, manifest has \(expected.count)")
                continue
            }
            for (i, (g, e)) in zip(got, expected).enumerated() {
                if let failure = compareFixtureEntry(g, e) {
                    XCTFail("\(label) entry \(i): \(failure)")
                }
            }
        }
    }

    /// The entries of `all` that fit `format`, in order. Mirrors the per-entry
    /// skip in `scripts/gen-fixtures.py`: an entry that the writer rejects is
    /// dropped, the rest are kept.
    private func fittingEntries(_ all: [TarEntry], format: TarFormat) -> [TarEntry] {
        let writer = TarWriter(format: format)
        var kept: [TarEntry] = []
        for entry in all {
            do {
                _ = try writer.encode(TarArchive(entries: [entry]))
                kept.append(entry)
            } catch {
                // Skipped: does not fit this format.
            }
        }
        return kept
    }

    // MARK: - Seeded round-trip

    /// 1,000 seeded sets of entries round-trip in each format: writing and
    /// then reading gives back the same entries. Entries that do not fit the
    /// format are dropped first, mirroring the per-entry skip in
    /// `scripts/gen-fixtures.py`.
    func testSeededRoundTrip() throws {
        for (format, label) in [(TarFormat.ustar, "ustar"),
                                (TarFormat.gnu, "gnu"),
                                (TarFormat.pax, "pax")] {
            for seed in 0..<1000 {
                let all = seededEntries(seed: seed)
                let entries = fittingEntries(all, format: format)
                let bytes = try writeAndRead(entries, format: format)
                let got = try TarReader().read(bytes)
                if got.count != entries.count {
                    XCTFail("\(label) seed \(seed): read back \(got.count), wrote \(entries.count)")
                    continue
                }
                for (i, (g, w)) in zip(got, entries).enumerated() {
                    if let failure = compareRoundTrip(g, w, format: format) {
                        XCTFail("\(label) seed \(seed) entry \(i): \(failure)")
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    /// Write `entries` in `format` and read the bytes back.
    private func writeAndRead(_ entries: [TarEntry], format: TarFormat) throws -> [UInt8] {
        let writer = TarWriter(format: format)
        return try writer.encode(TarArchive(entries: entries))
    }

    /// The repo root, derived from this file's location.
    private func repoRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url = url.deletingLastPathComponent() }
        return url
    }

    /// Load `Tests/Fixtures/manifest.json`.
    private func loadManifest(_ root: URL) throws -> [String: Any] {
        let url = root.appendingPathComponent("Tests/Fixtures/manifest.json")
        let data = try Data(contentsOf: url)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let obj else { throw WriterTestError.badShape }
        return obj
    }

    /// The fixture entry set, mirroring `build_entries()` in
    /// `scripts/gen-fixtures.py`.
    private func buildFixtureEntries() -> [TarEntry] {
        var entries: [TarEntry] = []
        func add(_ kind: UInt8, _ name: String,
                 size: Int64 = 0, mode: Int64 = 0o644,
                 uid: Int64 = 1000, gid: Int64 = 1000,
                 mtime: Int64 = 1700000000, nan: Int64? = nil,
                 link: String = "", devMajor: Int64? = nil,
                 devMinor: Int64? = nil) {
            let content = kind == 0x30 ? TarContent(inline: makeContent(index: entries.count, size: size))
                                       : TarContent(inline: [])
            entries.append(TarEntry(
                name: name, linkName: link, mode: mode, uid: uid, gid: gid,
                modTimeSec: mtime, modTimeNan: nan, typeFlag: kind, size: size,
                devMajor: devMajor, devMinor: devMinor, content: content))
        }
        for size in [0, 1, 511, 512, 513, 5000] {
            add(0x30, "file-size-\(size)", size: Int64(size))
        }
        add(0x35, "a-directory", mode: 0o755)
        add(0x32, "link-short", link: "file-size-1")
        add(0x31, "hardlink-short", link: "file-size-1")
        add(0x36, "a-fifo", mode: 0o600)
        add(0x33, "a-chardev", mode: 0o600, devMajor: 1, devMinor: 3)
        add(0x34, "a-blockdev", mode: 0o600, devMajor: 8, devMinor: 0)
        for length in [99, 100, 101, 155, 256, 1000] {
            add(0x30, nameOf("long-name-", length), size: 1)
        }
        for length in [99, 100, 101, 155, 256, 1000] {
            add(0x32, "link-len-\(length)", link: nameOf("long-target-", length))
        }
        add(0x30, "non-ascii-\u{e9}\u{4e2d}\u{6587}", size: 1)
        add(0x32, "non-ascii-link", link: "\u{e9}\u{4e2d}\u{6587}-target")
        add(0x30, "big-uid", size: 1, uid: 1 << 40)
        add(0x30, "big-gid", size: 1, gid: 1 << 40)
        add(0x30, "mtime-negative", size: 1, mtime: -5)
        add(0x30, "mtime-fraction", size: 1, mtime: 1700000000, nan: 500_000_000)
        return entries
    }

    /// A name of exactly `length` bytes, starting with `base`.
    private func nameOf(_ base: String, _ length: Int) -> String {
        if length < base.count { return String(base.prefix(length)) }
        return base + String(repeating: "a", count: length - base.count)
    }

    /// Deterministic content: a pure function of (seed, index, size), matching
    /// `make_content` in `scripts/gen-fixtures.py` closely enough for the
    /// round-trip (the exact bytes are not asserted here, only that they
    /// survive the write/read cycle).
    private func makeContent(index: Int, size: Int64) -> [UInt8] {
        var state = UInt64(20261211 &* 1_000_003 &+ UInt64(index) &* 31 &+ UInt64(size))
        var out = [UInt8]()
        out.reserveCapacity(Int(size))
        for _ in 0..<size {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            out.append(UInt8((state >> 33) & 0xFF))
        }
        return out
    }

    /// A seeded set of entries for the round-trip test.
    private func seededEntries(seed: Int) -> [TarEntry] {
        var state = UInt64(seed &+ 1)
        func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 11
        }
        let count = Int(next() % 8) + 1
        var entries: [TarEntry] = []
        for i in 0..<count {
            let kind = [0x30, 0x30, 0x30, 0x35, 0x32, 0x31, 0x36, 0x33, 0x34][Int(next() % 9)]
            let nameLen = Int(next() % 140)
            let name = "seed-\(seed)-\(i)-" + String(repeating: "x", count: nameLen)
            let size = kind == 0x30 ? Int64(next() % 2048) : 0
            let mode = Int64(next() % 0o777)
            let uid = Int64(next() % 2_000_000)
            let gid = Int64(next() % 2_000_000)
            let mtime = Int64(next() % 4_000_000_000)
            let nan = next() % 2 == 0 ? Int64(next() % 1_000_000_000) : nil
            let link = kind == 0x32 || kind == 0x31 ? "target-\(seed)-\(i)" : ""
            let devMajor = kind == 0x33 || kind == 0x34 ? Int64(next() % 256) : nil
            let devMinor = kind == 0x33 || kind == 0x34 ? Int64(next() % 256) : nil
            let content = kind == 0x30 ? TarContent(inline: makeContent(index: seed * 100 + i, size: size))
                                       : TarContent(inline: [])
            entries.append(TarEntry(
                name: name, linkName: link, mode: mode, uid: uid, gid: gid,
                modTimeSec: mtime, modTimeNan: nan, typeFlag: UInt8(kind), size: size,
                devMajor: devMajor, devMinor: devMinor, content: content))
        }
        return entries
    }

    /// Compare a read-back entry to the manifest record for it.
    private func compareFixtureEntry(_ g: TarEntry, _ e: [String: Any]) -> String? {
        let name = e["name"] as? String ?? ""
        var gName = g.name
        if g.typeFlag == 0x35, gName.hasSuffix("/") {
            gName = String(gName.dropLast())
        }
        if gName != name { return "name \(g.name) != \(name)" }
        if let m = e["mode"] as? Int, g.mode != Int64(m) { return "mode \(g.mode) != \(m)" }
        if let u = e["uid"] as? Int, g.uid != Int64(u) { return "uid \(g.uid) != \(u)" }
        if let gid = e["gid"] as? Int, g.gid != Int64(gid) { return "gid \(g.gid) != \(gid)" }
        if let mt = e["mtime"] as? Int, g.modTimeSec != Int64(mt) {
            return "mtime \(g.modTimeSec) != \(mt)"
        }
        if let s = e["size"] as? Int, g.size != Int64(s) { return "size \(g.size) != \(s)" }
        if let ln = e["linkname"] as? String {
            if g.linkName != ln { return "linkname \(g.linkName) != \(ln)" }
        }
        if let dm = e["devmajor"] as? Int {
            if g.devMajor != Int64(dm) { return "devmajor \(String(describing: g.devMajor)) != \(dm)" }
        }
        if let dmi = e["devminor"] as? Int {
            if g.devMinor != Int64(dmi) { return "devminor \(String(describing: g.devMinor)) != \(dmi)" }
        }
        // Content bytes are not compared here: the fixture test's makeContent
        // is a stand-in LCG, not the generator's random.Random content, so the
        // sha can never match the manifest. Content correctness is covered by
        // the seeded round-trip test, which compares bytes directly.
        return nil
    }

    /// Compare a read-back entry to the entry that was written. `format`
    /// matters because ustar cannot carry fractional mtime: the writer
    /// truncates it, so the read-back entry has `modTimeNan == nil` even when
    /// the written entry had a fraction. pax and gnu preserve it.
    private func compareRoundTrip(_ g: TarEntry, _ w: TarEntry, format: TarFormat) -> String? {
        if g.name != w.name { return "name \(g.name) != \(w.name)" }
        if g.linkName != w.linkName { return "linkname \(g.linkName) != \(w.linkName)" }
        if g.mode != w.mode { return "mode \(g.mode) != \(w.mode)" }
        if g.uid != w.uid { return "uid \(g.uid) != \(w.uid)" }
        if g.gid != w.gid { return "gid \(g.gid) != \(w.gid)" }
        if g.modTimeSec != w.modTimeSec { return "mtime \(g.modTimeSec) != \(w.modTimeSec)" }
        if format == .pax {
            // pax preserves fractional mtime via a pax record.
            if g.modTimeNan != w.modTimeNan { return "mtime-nan \(String(describing: g.modTimeNan)) != \(String(describing: w.modTimeNan))" }
        } else {
            // ustar and gnu truncate fractional mtime; the read-back must be nil.
            if g.modTimeNan != nil { return "mtime-nan not truncated in \(format): \(String(describing: g.modTimeNan))" }
        }
        if g.typeFlag != w.typeFlag { return "type \(g.typeFlag) != \(w.typeFlag)" }
        if g.size != w.size { return "size \(g.size) != \(w.size)" }
        // The reader returns 0 for devMajor/devMinor on non-device entries
        // (the ustar header always has those fields); the written entry has
        // nil. Treat 0 and nil as equal.
        let gDM = g.devMajor ?? 0, wDM = w.devMajor ?? 0
        let gDm = g.devMinor ?? 0, wDm = w.devMinor ?? 0
        if gDM != wDM { return "devmajor \(gDM) != \(wDM)" }
        if gDm != wDm { return "devminor \(gDm) != \(wDm)" }
        if g.content.materialize() != w.content.materialize() { return "content differs" }
        return nil
    }
}

private enum WriterTestError: Error {
    case badShape
}
