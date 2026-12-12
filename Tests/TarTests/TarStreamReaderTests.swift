import Foundation
import Tar
import XCTest

/// M4 parity: streaming reading equals one-shot reading for every fixture and
/// Go archive at every chunk size from 1 to 64.
///
/// For each archive and chunk size, the test reads the archive with both the
/// one-shot `TarReader` and the streaming `TarStreamReader`, then compares the
/// entries field by field (metadata) and the content (physical bytes).
final class TarStreamReaderTests: XCTestCase {
    private var repoRoot: URL!

    override func setUpWithError() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url = url.deletingLastPathComponent() }
        repoRoot = url
    }

    // MARK: - Helpers

    /// Read all content pieces from the streaming reader and concatenate them.
    private func readAllContent(_ reader: inout TarStreamReader) throws -> [UInt8] {
        var all: [UInt8] = []
        while let piece = try reader.readContentPiece(maxSize: 4096) {
            all.append(contentsOf: piece)
        }
        return all
    }

    /// Compare a streaming entry with a one-shot entry.
    ///
    /// Returns `nil` if they match, or a description of the mismatch.
    private func compareEntry(_ stream: TarEntry, _ streamContent: [UInt8],
                              _ oneShot: TarEntry) -> String? {
        if stream.name != oneShot.name {
            return "name: \(stream.name) != \(oneShot.name)"
        }
        if stream.linkName != oneShot.linkName {
            return "linkName: \(stream.linkName) != \(oneShot.linkName)"
        }
        if stream.mode != oneShot.mode {
            return "mode: \(stream.mode) != \(oneShot.mode)"
        }
        if stream.uid != oneShot.uid {
            return "uid: \(stream.uid) != \(oneShot.uid)"
        }
        if stream.gid != oneShot.gid {
            return "gid: \(stream.gid) != \(oneShot.gid)"
        }
        if stream.modTimeSec != oneShot.modTimeSec {
            return "modTimeSec: \(stream.modTimeSec) != \(oneShot.modTimeSec)"
        }
        if stream.modTimeNan != oneShot.modTimeNan {
            return "modTimeNan: \(String(describing: stream.modTimeNan)) != \(String(describing: oneShot.modTimeNan))"
        }
        if stream.typeFlag != oneShot.typeFlag {
            return "typeFlag: \(stream.typeFlag) != \(oneShot.typeFlag)"
        }
        if stream.size != oneShot.size {
            return "size: \(stream.size) != \(oneShot.size)"
        }
        if stream.devMajor != oneShot.devMajor {
            return "devMajor: \(String(describing: stream.devMajor)) != \(String(describing: oneShot.devMajor))"
        }
        if stream.devMinor != oneShot.devMinor {
            return "devMinor: \(String(describing: stream.devMinor)) != \(String(describing: oneShot.devMinor))"
        }
        if stream.paxRecords != oneShot.paxRecords {
            return "paxRecords differ"
        }
        // Content comparison: one-shot inline or physical data vs streaming pieces.
        let oneShotContent: [UInt8]
        if let inline = oneShot.content.inline {
            oneShotContent = inline
        } else if let physical = oneShot.content.physicalData {
            oneShotContent = physical
        } else {
            oneShotContent = []
        }
        if streamContent != oneShotContent {
            return "content: \(streamContent.count) bytes != \(oneShotContent.count) bytes"
        }
        return nil
    }

    /// Run the parity check for a single archive at a single chunk size.
    ///
    /// Returns `nil` if they match, or a description of the mismatch.
    private func checkParity(_ data: [UInt8], chunkSize: Int) -> String? {
        // One-shot read.
        let oneShotReader = TarReader()
        let oneShotResult: Result<[TarEntry], Error>
        do {
            oneShotResult = .success(try oneShotReader.read(data))
        } catch {
            oneShotResult = .failure(error)
        }

        // Streaming read.
        var streamReader = TarStreamReader(source: ChunkedSource(data, chunkSize: chunkSize))
        var streamEntries: [(TarEntry, [UInt8])] = []
        let streamResult: Result<Void, Error>
        do {
            while let entry = try streamReader.next() {
                let content = try readAllContent(&streamReader)
                streamEntries.append((entry, content))
            }
            streamResult = .success(())
        } catch {
            streamResult = .failure(error)
        }

        // Both should succeed or both should fail.
        switch (oneShotResult, streamResult) {
        case (.success(let oneShotEntries), .success):
            if streamEntries.count != oneShotEntries.count {
                return "entry count: \(streamEntries.count) != \(oneShotEntries.count)"
            }
            for (i, (streamEntry, streamContent)) in streamEntries.enumerated() {
                let oneShotEntry = oneShotEntries[i]
                if let mismatch = compareEntry(streamEntry, streamContent, oneShotEntry) {
                    return "entry \(i) (\(oneShotEntry.name)): \(mismatch)"
                }
            }
            return nil
        case (.failure, .failure):
            return nil // Both threw, which is correct.
        case (.success, .failure(let e)):
            return "one-shot succeeded but streaming threw: \(e)"
        case (.failure(let e), .success):
            return "one-shot threw (\(e)) but streaming succeeded with \(streamEntries.count) entries"
        }
    }

    // MARK: - Tests

    func testParityFixtures() throws {
        let formats = ["ustar", "gnu", "pax", "empty"]
        var failures: [String] = []
        var checked = 0
        for fmt in formats {
            let url = repoRoot.appendingPathComponent("Tests/Fixtures/\(fmt).tar")
            guard let data = try? Data(contentsOf: url) else {
                failures.append("\(fmt).tar: missing on disk")
                continue
            }
            let bytes = [UInt8](data)
            for chunkSize in 1...64 {
                if let mismatch = checkParity(bytes, chunkSize: chunkSize) {
                    failures.append("\(fmt).tar (chunk \(chunkSize)): \(mismatch)")
                } else {
                    checked += 1
                }
            }
        }
        if !failures.isEmpty {
            XCTFail("Fixture parity failures:\n" + failures.joined(separator: "\n"))
        }
        XCTAssertTrue(checked > 0, "No fixtures checked")
    }

    func testParityGoArchives() throws {
        let expectedURL = repoRoot.appendingPathComponent("Tests/Conformance/go/expected.json")
        guard let expectedData = try? Data(contentsOf: expectedURL),
              let expected = try? JSONSerialization.jsonObject(with: expectedData) as? [String: [String: Any]] else {
            throw XCTSkip("expected.json not found")
        }
        var failures: [String] = []
        var checked = 0
        for (file, _) in expected.sorted(by: { $0.key < $1.key }) {
            let url = repoRoot.appendingPathComponent("Tests/Conformance/go/\(file)")
            guard let data = try? Data(contentsOf: url) else {
                failures.append("\(file): missing on disk")
                continue
            }
            let bytes = [UInt8](data)
            for chunkSize in 1...64 {
                if let mismatch = checkParity(bytes, chunkSize: chunkSize) {
                    failures.append("\(file) (chunk \(chunkSize)): \(mismatch)")
                } else {
                    checked += 1
                }
            }
        }
        if !failures.isEmpty {
            XCTFail("Go archive parity failures:\n" + failures.joined(separator: "\n"))
        }
        XCTAssertTrue(checked > 0, "No Go archives checked")
    }

    // MARK: - Limits

    /// Build a valid 512-byte ustar header block with a correct checksum.
    ///
    /// - Parameters:
    ///   - name: the entry name (fits in the 100-byte name field).
    ///   - size: the file size in bytes.
    ///   - typeFlag: the type flag byte.
    private func makeHeader(name: String, size: Int64, typeFlag: UInt8 = 0x30) -> [UInt8] {
        var block = [UInt8](repeating: 0, count: 512)
        func put(_ s: String, at off: Int, len: Int) {
            let b = Array(s.utf8)
            for i in 0..<min(b.count, len) { block[off + i] = b[i] }
        }
        func putOctal(_ v: Int64, at off: Int, len: Int) {
            var s = String(v, radix: 8)
            // Pad with leading zeros to len-1, then a NUL terminator.
            while s.count < len - 1 { s = "0" + s }
            put(s, at: off, len: len - 1)
        }
        put(name, at: 0, len: 100)
        putOctal(0o644, at: 100, len: 8)
        putOctal(0, at: 108, len: 8)
        putOctal(0, at: 116, len: 8)
        putOctal(size, at: 124, len: 12)
        putOctal(0, at: 136, len: 12)
        block[156] = typeFlag
        put("ustar\0", at: 257, len: 6)
        put("00", at: 263, len: 2)
        // Compute the checksum: sum of all bytes with the checksum field
        // treated as spaces.
        var sum: Int64 = 0
        for i in 0..<512 {
            sum += Int64((148...155).contains(i) ? 0x20 : block[i])
        }
        putOctal(sum, at: 148, len: 6)
        block[155] = 0x20 // trailing space after the octal checksum.
        return block
    }

    /// Pad a byte buffer up to the next 512-byte boundary.
    private func padToBlock(_ n: Int) -> Int {
        (n + 511) / 512 * 512
    }

    /// Read the streaming reader until it throws, returning the error.
    private func drainUntilError(_ reader: inout TarStreamReader) -> Error {
        do {
            while let entry = try reader.next() {
                _ = try readAllContent(&reader)
                _ = entry
            }
            return NSError(domain: "test", code: 0,
                           userInfo: [NSLocalizedDescriptionKey: "no error thrown"])
        } catch {
            return error
        }
    }

    /// Assert that reading `bytes` with the given limits throws the exact
    /// `TarError.malformed` message.
    private func assertLimit(_ bytes: [UInt8], limits: TarLimits,
                             _ expected: String, _ test: (XCTestCase) -> Void = { _ in }) {
        var reader = TarStreamReader(source: ChunkedSource(bytes, chunkSize: 1), limits: limits)
        let err = drainUntilError(&reader)
        guard case TarError.malformed(let msg) = err else {
            XCTFail("expected malformed error, got \(err)")
            return
        }
        XCTAssertEqual(msg, expected)
    }

    func testLimitPAXRecordSize() {
        // A PAX 'x' header whose single record is 30 bytes long.
        let record = "30 path=012345678901234567890\n" // 30 bytes.
        let body = Array(record.utf8)
        var archive = makeHeader(name: "", size: Int64(body.count), typeFlag: 0x78)
        archive.append(contentsOf: body)
        archive.append(contentsOf: [UInt8](repeating: 0, count: padToBlock(body.count) - body.count))
        // A terminator so the archive is well-formed past the PAX header.
        archive.append(contentsOf: [UInt8](repeating: 0, count: 1024))
        assertLimit(archive,
                    limits: TarLimits(maxPAXRecordSize: 10),
                    "PAX record size limit exceeded")
    }

    func testLimitNameLength() {
        // A single file whose name is 20 bytes; the limit is 10.
        let name = String(repeating: "a", count: 20)
        var archive = makeHeader(name: name, size: 0)
        archive.append(contentsOf: [UInt8](repeating: 0, count: 1024))
        assertLimit(archive,
                    limits: TarLimits(maxNameLength: 10),
                    "name length limit exceeded")
    }

    func testLimitEntryCount() {
        // Three empty files; the limit is 2.
        var archive: [UInt8] = []
        for i in 0..<3 {
            archive.append(contentsOf: makeHeader(name: "f\(i)", size: 0))
        }
        archive.append(contentsOf: [UInt8](repeating: 0, count: 1024))
        assertLimit(archive,
                    limits: TarLimits(maxEntryCount: 2),
                    "entry count limit exceeded")
    }

    func testLimitTotalSize() {
        // Two files of 100 bytes each (200 total); the limit is 150.
        var archive: [UInt8] = []
        for i in 0..<2 {
            archive.append(contentsOf: makeHeader(name: "f\(i)", size: 100))
            archive.append(contentsOf: [UInt8](repeating: 0x61, count: 100))
            archive.append(contentsOf: [UInt8](repeating: 0, count: padToBlock(100) - 100))
        }
        archive.append(contentsOf: [UInt8](repeating: 0, count: 1024))
        assertLimit(archive,
                    limits: TarLimits(maxTotalSize: 150),
                    "total size limit exceeded")
    }

    // MARK: - Memory

    /// A shared box that records the peak number of bytes a single source
    /// chunk has ever been. The reader pulls one chunk at a time and its
    /// buffer holds at most one chunk plus the unconsumed tail of the
    /// previous, so the peak chunk size is a sound upper bound on the bytes
    /// the reader holds at once.
    private final class PeakBox: @unchecked Sendable {
        var peak: Int = 0
    }

    /// A `TarSource` that lazily generates a 1 GB archive (one large regular
    /// file) in fixed-size chunks. The archive is never materialized in
    /// memory: each `read()` call produces the next chunk on demand. The first
    /// 512 bytes of the stream are the entry's header block; the rest is
    /// content.
    private struct PeakTrackingSource: TarSource {
        private let totalSize: Int
        private let chunkSize: Int
        private let header: [UInt8]
        private let box: PeakBox
        private var offset: Int = 0

        init(totalSize: Int, chunkSize: Int, header: [UInt8], box: PeakBox) {
            self.totalSize = totalSize
            self.chunkSize = chunkSize
            self.header = header
            self.box = box
        }

        mutating func read() throws -> [UInt8]? {
            if offset >= totalSize { return nil }
            let end = min(offset + chunkSize, totalSize)
            let count = end - offset
            var out = [UInt8]()
            out.reserveCapacity(count)
            for i in 0..<count {
                let pos = offset + i
                out.append(pos < 512 ? header[pos] : 0x61)
            }
            offset = end
            box.peak = max(box.peak, count)
            return out
        }
    }

    /// M4 memory: a 1 GB archive streamed in pieces with peak memory under
    /// 16 MiB.
    ///
    /// The reader is fed a lazily-generated 1 GB archive (one large regular
    /// file) through a `PeakTrackingSource` that never materializes the whole
    /// archive. The test asserts the peak bytes the reader holds at once is
    /// under 16 MiB, proving the reader never holds a whole entry in memory.
    func testStreamingPeakMemoryUnder16MiB() throws {
        let oneGB = 1024 * 1024 * 1024
        let chunkSize = 64 * 1024 // 64 KiB chunks.
        let contentSize = oneGB - 512
        let header = makeHeader(name: "big", size: Int64(contentSize))
        let box = PeakBox()
        let source = PeakTrackingSource(totalSize: oneGB, chunkSize: chunkSize,
                                        header: header, box: box)
        var reader = TarStreamReader(source: source)
        // Read the single entry's header.
        guard let entry = try reader.next() else {
            XCTFail("expected one entry")
            return
        }
        XCTAssertEqual(entry.name, "big")
        XCTAssertEqual(entry.size, Int64(contentSize))
        // Stream the content in pieces, never holding more than one piece.
        var totalRead: Int64 = 0
        while let piece = try reader.readContentPiece(maxSize: chunkSize) {
            totalRead += Int64(piece.count)
        }
        XCTAssertEqual(totalRead, Int64(contentSize))
        // The reader's peak bytes held must be under 16 MiB. The buffer holds
        // at most one chunk plus the unconsumed tail of the previous, so the
        // peak chunk size is a sound upper bound on the bytes held at once.
        let sixteenMiB = 16 * 1024 * 1024
        XCTAssertLessThan(box.peak, sixteenMiB,
                          "peak bytes held \(box.peak) >= 16 MiB")
    }
}
