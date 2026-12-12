// Generates the committed verify-sample archives and their manifest.
//
// The samples are the writer's output, written by `TarWriter` in each format
// (ustar, gnu, pax). `scripts/gen-fixtures.py --verify` reads them back with
// Python's `tarfile` and checks every entry against `verify-manifest.json`,
// which is the ground truth this generator records.
//
// Build and run:
//   swift build
//   swiftc -I .build/debug -L .build/debug -lTar scripts/gen-verify-sample.swift \
//       -o /tmp/gen-verify-sample
//   /tmp/gen-verify-sample <path-to-Tests/Fixtures>
//
// The entry set is fixed, so the output is deterministic and the committed
// bytes are stable.

import Foundation
import Tar

// MARK: - Deterministic content

/// A small, fixed content buffer. The same bytes are used for every file
/// entry, so the content SHA-256 is stable and known ahead of time.
let sampleContent: [UInt8] = {
    var b = [UInt8]()
    for i in 0..<512 {
        b.append(UInt8(i % 251))
    }
    return b
}()

// MARK: - SHA-256 (same algorithm as the test target's SHA256.swift)

func sha256Hex(_ data: [UInt8]) -> String {
    let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]
    var h: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]
    var msg = data
    let bitLen = UInt64(data.count) * 8
    msg.append(0x80)
    while msg.count % 64 != 56 { msg.append(0) }
    for i in (0..<8).reversed() {
        msg.append(UInt8((bitLen >> (8 * i)) & 0xff))
    }
    for chunk in stride(from: 0, to: msg.count, by: 64) {
        var w = [UInt32](repeating: 0, count: 64)
        for t in 0..<16 {
            let o = chunk + t * 4
            w[t] = (UInt32(msg[o]) << 24) | (UInt32(msg[o + 1]) << 16)
                | (UInt32(msg[o + 2]) << 8) | UInt32(msg[o + 3])
        }
        for t in 16..<64 {
            let s0 = rotR(w[t - 15], 7) ^ rotR(w[t - 15], 18) ^ (w[t - 15] >> 3)
            let s1 = rotR(w[t - 2], 17) ^ rotR(w[t - 2], 19) ^ (w[t - 2] >> 10)
            w[t] = w[t - 16] &+ s0 &+ w[t - 7] &+ s1
        }
        var a = h[0], b = h[1], c = h[2], d = h[3]
        var e = h[4], f = h[5], g = h[6], hh = h[7]
        for t in 0..<64 {
            let S1 = rotR(e, 6) ^ rotR(e, 11) ^ rotR(e, 25)
            let ch = (e & f) ^ (~e & g)
            let t1 = hh &+ S1 &+ ch &+ k[t] &+ w[t]
            let S0 = rotR(a, 2) ^ rotR(a, 13) ^ rotR(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let t2 = S0 &+ maj
            hh = g; g = f; f = e; e = d &+ t1
            d = c; c = b; b = a; a = t1 &+ t2
        }
        h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d
        h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
    }
    return h.map { String(format: "%08x", $0) }.joined()
}

@inline(__always)
func rotR(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }

// MARK: - The fixed entry set

/// The entries the samples hold. A representative spread: a normal file, a
/// long name, a non-ASCII name, a symlink, a directory, a big uid, a
/// fractional mtime, and a negative mtime (the last two only fit gnu/pax).
///
/// `kind` is the tarfile member type the entry maps to, recorded in the
/// manifest so `--verify` can check it.
struct SampleEntry {
    let name: String
    let linkName: String
    let mode: Int64
    let uid: Int64
    let gid: Int64
    let modTimeSec: Int64
    let modTimeNan: Int64?
    let typeFlag: UInt8
    let devMajor: Int64?
    let devMinor: Int64?
    let hasContent: Bool
    let kind: String   // "file", "symlink", "dir", ...
}

let sampleEntries: [SampleEntry] = [
    SampleEntry(name: "file-512", linkName: "", mode: 0o644, uid: 1000, gid: 1000,
                modTimeSec: 1700000000, modTimeNan: nil, typeFlag: 0x30,
                devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
    SampleEntry(name: String(repeating: "a", count: 155), linkName: "", mode: 0o644,
                uid: 1000, gid: 1000, modTimeSec: 1700000000, modTimeNan: nil,
                typeFlag: 0x30, devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
    SampleEntry(name: "non-ascii-\u{e9}\u{4e2d}\u{6587}", linkName: "", mode: 0o644,
                uid: 1000, gid: 1000, modTimeSec: 1700000000, modTimeNan: nil,
                typeFlag: 0x30, devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
    SampleEntry(name: "link-short", linkName: "file-512", mode: 0o777, uid: 1000,
                gid: 1000, modTimeSec: 1700000000, modTimeNan: nil, typeFlag: 0x32,
                devMajor: nil, devMinor: nil, hasContent: false, kind: "symlink"),
    SampleEntry(name: "a-directory", linkName: "", mode: 0o755, uid: 1000, gid: 1000,
                modTimeSec: 1700000000, modTimeNan: nil, typeFlag: 0x35,
                devMajor: nil, devMinor: nil, hasContent: false, kind: "dir"),
    SampleEntry(name: "big-uid", linkName: "", mode: 0o644, uid: 1 << 40, gid: 1000,
                modTimeSec: 1700000000, modTimeNan: nil, typeFlag: 0x30,
                devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
    SampleEntry(name: "mtime-fraction", linkName: "", mode: 0o644, uid: 1000, gid: 1000,
                modTimeSec: 1700000000, modTimeNan: 500_000_000, typeFlag: 0x30,
                devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
    SampleEntry(name: "mtime-negative", linkName: "", mode: 0o644, uid: 1000, gid: 1000,
                modTimeSec: -5, modTimeNan: nil, typeFlag: 0x30,
                devMajor: nil, devMinor: nil, hasContent: true, kind: "file"),
]

// MARK: - Writing

func tarEntry(_ s: SampleEntry) -> TarEntry {
    let content: TarContent = s.hasContent
        ? TarContent(inline: sampleContent)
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
        size: s.hasContent ? Int64(sampleContent.count) : 0,
        devMajor: s.devMajor,
        devMinor: s.devMinor,
        content: content
    )
}

/// Write `entries` in `format`; return the entries that fit (the writer
/// rejects the rest, mirroring the per-entry skip in `gen-fixtures.py`).
func writeFormat(_ entries: [SampleEntry], format: TarFormat, dir: String) throws
    -> (kept: [SampleEntry], bytes: [UInt8]) {
    let writer = TarWriter(format: format)
    var kept: [SampleEntry] = []
    var tarEntries: [TarEntry] = []
    for s in entries {
        let e = tarEntry(s)
        do {
            _ = try writer.encode(TarArchive(entries: [e]))
            kept.append(s)
            tarEntries.append(e)
        } catch {
            // Skipped: does not fit this format.
        }
    }
    let bytes = try writer.encode(TarArchive(entries: tarEntries))
    let path = dir + "/verify-sample-\(format.label).tar"
    try Data(bytes).write(to: URL(fileURLWithPath: path))
    return (kept, bytes)
}

extension TarFormat {
    /// The bare format name for the sample file names.
    var label: String {
        if contains(.ustar) { return "ustar" }
        if contains(.gnu) { return "gnu" }
        if contains(.pax) { return "pax" }
        return "unknown"
    }
}

// MARK: - Manifest

/// The effective mtime a format preserves. ustar and gnu store the mtime in
/// an unsigned octal field, so they truncate the fraction (and cannot hold a
/// negative value); pax carries it in a pax record, so the fraction survives.
func effectiveMtime(_ s: SampleEntry, format: TarFormat) -> (sec: Int64, nan: Int64?) {
    if format.contains(.pax) {
        return (s.modTimeSec, s.modTimeNan)
    }
    return (s.modTimeSec, nil)
}

func manifestEntry(_ s: SampleEntry, format: TarFormat) -> [String: Any] {
    let (sec, nan) = effectiveMtime(s, format: format)
    var e: [String: Any] = [
        "name": s.name,
        "kind": s.kind,
        "mode": s.mode,
        "uid": s.uid,
        "gid": s.gid,
        "mtime": sec,
        "size": s.hasContent ? sampleContent.count : 0,
    ]
    if !s.linkName.isEmpty { e["linkname"] = s.linkName }
    if nan != nil { e["mtime_nan"] = nan! }
    if let dm = s.devMajor { e["devmajor"] = dm }
    if let dmi = s.devMinor { e["devminor"] = dmi }
    if s.hasContent { e["content_sha256"] = sha256Hex(sampleContent) }
    return e
}

func main() throws {
    let args = CommandLine.arguments
    guard args.count >= 2 else {
        FileHandle.standardError.write("usage: gen-verify-sample <fixtures-dir>\n".data(using: .utf8)!)
        exit(2)
    }
    let dir = args[1]
    var archives: [String: Any] = [:]
    for format in [TarFormat.ustar, TarFormat.gnu, TarFormat.pax] {
        let (kept, bytes) = try writeFormat(sampleEntries, format: format, dir: dir)
        var entries: [[String: Any]] = []
        for s in kept { entries.append(manifestEntry(s, format: format)) }
        archives[format.label] = [
            "entries": entries,
            "sha256": sha256Hex(bytes),
        ]
        print("verify-sample-\(format.label).tar: \(kept.count) entries, \(sha256Hex(bytes).prefix(12))")
    }
    let manifest: [String: Any] = [
        "description": "Expected entries for the verify-sample archives, written by the M5 writer and read back by tarfile in scripts/gen-fixtures.py --verify.",
        "content_sha256": sha256Hex(sampleContent),
        "archives": archives,
    ]
    let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: URL(fileURLWithPath: dir + "/verify-manifest.json"))
    print("wrote verify-manifest.json")
}

try main()
