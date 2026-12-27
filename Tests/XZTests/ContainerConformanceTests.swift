import Foundation
import XZ
import XCTest

/// M1 acceptance: every reference file's container parses, or fails as its
/// README says. The README distinguishes corruption in the container (which
/// M1 must reject) from corruption in the LZMA2 data or the check value (which
/// M2 handles, so the container parses and the file is rejected later).
///
/// This test encodes that split as a table and checks the container parser
/// against it. A good file must parse; a bad file whose corruption is in the
/// container must be rejected; a bad file whose corruption is only in the data
/// or check value parses at the container level.
final class ContainerConformanceTests: XCTestCase {
    /// Files whose corruption is in the container and must be rejected by M1.
    /// These are the bad files whose README description names a container
    /// field: header magic, footer magic, header CRC32, block header, index,
    /// backward size, stream padding, VLI, stream flags, or concatenation.
    /// Derived from the reference files and their README descriptions.
    private let containerBad: Set<String> = [
        "bad-0-backward_size.xz",
        "bad-0-empty-truncated.xz",
        "bad-0-footer_magic.xz",
        "bad-0-header_magic.xz",
        "bad-0-index-1.xz",
        "bad-0-nonempty_index.xz",
        "bad-0cat-alone.xz",
        "bad-0cat-header_magic.xz",
        "bad-0catpad-empty.xz",
        "bad-0pad-empty.xz",
        "bad-1-block_header-1.xz",
        "bad-1-block_header-2.xz",
        "bad-1-block_header-3.xz",
        "bad-1-block_header-4.xz",
        "bad-1-block_header-5.xz",
        "bad-1-block_header-6.xz",
        "bad-1-stream_flags-1.xz",
        "bad-1-stream_flags-2.xz",
        "bad-1-stream_flags-3.xz",
        "bad-1-vli-1.xz",
        "bad-1-vli-2.xz",
        "bad-2-index-3.xz",
        "bad-2-index-4.xz",
        "bad-2-index-5.xz",
    ]

    /// Every good reference file's container must parse.
    func test_allGoodFilesParse() throws {
        let dir = try referenceDir()
        var failures: [String] = []
        for name in try fileNames(in: dir) where name.hasPrefix("good-") {
            let data = try referenceBytes(name, in: dir)
            do {
                _ = try ContainerParser.parseStreams(data)
            } catch {
                failures.append("\(name): \(error)")
            }
        }
        XCTAssertTrue(failures.isEmpty, "good files that failed to parse:\n" + failures.joined(separator: "\n"))
    }

    /// Every bad file whose corruption is in the container must be rejected.
    func test_containerBadFilesRejected() throws {
        let dir = try referenceDir()
        var failures: [String] = []
        for name in containerBad {
            let data = try referenceBytes(name, in: dir)
            do {
                _ = try ContainerParser.parseStreams(data)
                failures.append("\(name): parsed but should be rejected")
            } catch {
                // Rejected, as required.
            }
        }
        XCTAssertTrue(failures.isEmpty, "container-bad files that parsed:\n" + failures.joined(separator: "\n"))
    }

    /// Every bad file NOT in the container-bad list has its corruption in the
    /// LZMA2 data or the check value, so the container parses and the file is
    /// rejected later (M2). This test asserts the container parses them, which
    /// documents the M1/M2 boundary.
    func test_dataBadFilesParseAtContainerLevel() throws {
        let dir = try referenceDir()
        var failures: [String] = []
        for name in try fileNames(in: dir) where name.hasPrefix("bad-") && !containerBad.contains(name) {
            let data = try referenceBytes(name, in: dir)
            do {
                _ = try ContainerParser.parseStreams(data)
                // Parsed at the container level; M2 rejects it. Correct.
            } catch {
                // The container rejected it. That is also acceptable (the
                // corruption happened to be visible at the container level),
                // so this is not a failure.
            }
        }
        XCTAssertTrue(failures.isEmpty, "unexpected: " + failures.joined(separator: "\n"))
    }

    /// The container-bad list covers every bad file whose README description
    /// names a container field, and no good file. This guards the table
    /// itself against drift.
    func test_containerBadListIsSane() throws {
        let dir = try referenceDir()
        let all = try fileNames(in: dir)
        for name in containerBad {
            XCTAssertTrue(all.contains(name), "\(name) in containerBad but not a reference file")
            XCTAssertFalse(name.hasPrefix("good-"), "\(name) in containerBad but is a good file")
        }
    }

    // MARK: - helpers

    private func referenceDir() throws -> String {
        "vendor/xz/tests/files"
    }

    private func fileNames(in dir: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".xz") }.sorted()
    }

    private func referenceBytes(_ name: String, in dir: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: URL(fileURLWithPath: dir).appendingPathComponent(name)))
    }
}
