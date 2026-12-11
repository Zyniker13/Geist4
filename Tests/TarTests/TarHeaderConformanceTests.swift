import Foundation
@testable import Tar
import XCTest

/// M1 conformance: every header block in every good fixture and Go archive
/// decodes without error, and the detected format of each real entry header
/// is a superset of the oracle's recorded format for that entry.
///
/// A block is a header iff its checksum validates (and it is not all zero).
/// Data blocks never validate: the checksum is a sum over all 512 bytes with
/// the checksum field treated as spaces, and a data block's bytes 148..156
/// are arbitrary, so the stored value matches the recomputed sum only by a
/// 1-in-2^32 coincidence. This scan finds every header block (including PAX
/// `x`/`g` and GNU `L`/`K` blocks) without a reader, and is immune to the
/// sparse-file problem (a sparse header's `size` is the logical size, not
/// the stored data length).
final class TarHeaderConformanceTests: XCTestCase {
    private var repoRoot: URL!

    override func setUpWithError() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url = url.deletingLastPathComponent() }
        repoRoot = url
    }

    /// Map an oracle format string to its `TarFormat` bit.
    private func oracleBit(_ s: String) -> TarFormat {
        switch s {
        case "V7": return .v7
        case "USTAR": return .ustar
        case "PAX": return .pax
        case "GNU": return .gnu
        case "STAR": return .star
        default: return .unknown
        }
    }

    /// Scan every 512-byte block of `data`. Each block that validates as a
    /// header is decoded (throwing on a malformed header). Returns the total
    /// number of header blocks decoded, and the detected format of each
    /// *entry* header (typeflag not `x`, `L`, or `K` — the auxiliary blocks
    /// that merge into the following entry), in block order.
    private func scanHeaders(_ data: [UInt8]) throws -> (total: Int, entries: [TarFormat]) {
        let n = data.count
        var total = 0
        var entries: [TarFormat] = []
        var offset = 0
        while offset + 512 <= n {
            let block = Array(data[offset..<offset+512])
            offset += 512
            // All-zero block: not a header (checksum would be 512, stored 0).
            if block.allSatisfy({ $0 == 0 }) { continue }
            // A header validates its checksum; a data block does not.
            let (unsigned, signed) = TarHeader.checksum(of: block)
            guard let stored = TarHeader.parseOctal(block[148..<156]) else { continue }
            if stored != unsigned && stored != signed { continue }
            // This block is a header: it must decode fully.
            let header = try TarHeader.decode(block)
            total += 1
            switch header.typeFlag {
            case 0x78, 0x4C, 0x4B: // 'x' 'L' 'K' — auxiliary, merges into next entry.
                continue
            default:
                entries.append(header.format)
            }
        }
        return (total, entries)
    }

    // MARK: - Fixtures

    func testFixtureHeaders() throws {
        let fixtures = repoRoot.appendingPathComponent("Tests/Fixtures")
        let mobj = try JSONSerialization.jsonObject(
            with: Data(contentsOf: fixtures.appendingPathComponent("manifest.json")))
            as! [String: Any]
        let archives = mobj["archives"] as! [String: Any]

        for (label, arcAny) in archives {
            guard label != "empty" else { continue }
            let arc = arcAny as! [String: Any]
            let file = arc["file"] as! String
            let oracle: String
            switch label {
            case "ustar": oracle = "USTAR"
            case "gnu": oracle = "GNU"
            case "pax": oracle = "PAX"
            default: continue
            }
            let want = oracleBit(oracle)
            let bytes = [UInt8](try Data(contentsOf:
                fixtures.appendingPathComponent(file)))
            let (_, formats) = try scanHeaders(bytes)
            XCTAssertFalse(formats.isEmpty, "\(label): no entry headers found")
            for (i, f) in formats.enumerated() {
                if !f.contains(want) {
                    XCTFail("\(label): entry \(i) detected \(f.name), oracle wants \(oracle)")
                }
            }
        }
    }

    // MARK: - Go archives

    func testGoArchiveHeaders() throws {
        let go = repoRoot.appendingPathComponent("Tests/Conformance/go")
        let eobj = try JSONSerialization.jsonObject(
            with: Data(contentsOf: go.appendingPathComponent("expected.json")))
            as! [String: Any]

        for (file, arcAny) in eobj {
            let arc = arcAny as! [String: Any]
            guard let entries = arc["entries"] as? [[String: Any]],
                  !entries.isEmpty else { continue }
            let bytes = [UInt8](try Data(contentsOf:
                go.appendingPathComponent(file)))
            let (total, formats) = try scanHeaders(bytes)
            // Every header block decoded (total > 0), and the number of entry
            // headers matches the oracle's entry count: the scan finds every
            // entry and no data block.
            XCTAssertGreaterThan(total, 0, "\(file): no headers decoded")
            XCTAssertEqual(formats.count, entries.count,
                           "\(file): found \(formats.count) entry headers, oracle has \(entries.count)")
            for (i, entry) in entries.enumerated() {
                let want = oracleBit(entry["format"] as? String ?? "unknown")
                guard want != .unknown else { continue }
                let f = formats[i]
                if !f.contains(want) {
                    XCTFail("\(file): entry \(i) detected \(f.name), oracle wants \(entry["format"] as? String ?? "?")")
                }
            }
        }
    }
}
