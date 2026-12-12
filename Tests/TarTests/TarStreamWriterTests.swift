import XCTest
import Foundation
@testable import Tar

/// M5 streaming-writer tests.
///
/// `TarStreamWriter` must produce byte-identical output to the one-shot
/// `TarWriter` for the same entries, whether the content is fed in one piece
/// or in many. It must also round-trip through the reader, and it must reject
/// misuse (content size mismatch, calls in the wrong order) with an error
/// rather than corrupting the archive.
final class TarStreamWriterTests: XCTestCase {

    // MARK: - Parity with the one-shot writer

    /// For each format, the verify-sample entries written by the streaming
    /// writer (content fed in pieces) are byte-identical to the one-shot
    /// writer's output.
    func testParityWithOneShot() throws {
        for (format, label) in [(TarFormat.ustar, "ustar"),
                                (TarFormat.gnu, "gnu"),
                                (TarFormat.pax, "pax")] {
            let entries = verifySampleKeptEntries(format: format).map { verifySampleTarEntry($0) }
            let expected = try verifySampleArchiveBytes(format: format)
            for pieceSize in [1, 3, 511, 512, 513, 1024] {
                let got = try streamWrite(entries, format: format, pieceSize: pieceSize)
                if got != expected {
                    XCTFail("\(label) pieceSize \(pieceSize): streaming bytes differ from one-shot "
                            + "(got \(got.count), expected \(expected.count))")
                }
            }
        }
    }

    /// Feeding the whole content in a single piece also matches the one-shot
    /// writer, via the `writeEntry` convenience.
    func testParityViaWriteEntry() throws {
        for (format, label) in [(TarFormat.ustar, "ustar"),
                                (TarFormat.gnu, "gnu"),
                                (TarFormat.pax, "pax")] {
            let entries = verifySampleKeptEntries(format: format).map { verifySampleTarEntry($0) }
            let expected = try verifySampleArchiveBytes(format: format)
            var w = TarStreamWriter(format: format)
            for entry in entries {
                try w.writeEntry(entry)
            }
            let got = try w.finish()
            if got != expected {
                XCTFail("\(label): writeEntry bytes differ from one-shot "
                        + "(got \(got.count), expected \(expected.count))")
            }
        }
    }

    // MARK: - Round-trip through the reader

    /// Entries written by the streaming writer read back as the same entries.
    func testRoundTrip() throws {
        for (format, label) in [(TarFormat.ustar, "ustar"),
                                (TarFormat.gnu, "gnu"),
                                (TarFormat.pax, "pax")] {
            let entries = verifySampleKeptEntries(format: format).map { verifySampleTarEntry($0) }
            let bytes = try streamWrite(entries, format: format, pieceSize: 7)
            let got = try TarReader().read(bytes)
            if got.count != entries.count {
                XCTFail("\(label): read back \(got.count), wrote \(entries.count)")
                continue
            }
            for (i, (g, w)) in zip(got, entries).enumerated() {
                if let failure = compareEntry(g, w, format: format) {
                    XCTFail("\(label) entry \(i): \(failure)")
                }
            }
        }
    }

    // MARK: - Misuse is an error, never corruption

    /// Feeding more content than the entry declares throws.
    func testTooMuchContentThrows() throws {
        let entry = TarEntry(name: "f", typeFlag: 0x30, size: 4,
                             content: TarContent(inline: [1, 2, 3, 4]))
        var w = TarStreamWriter(format: .pax)
        try w.beginEntry(entry)
        do {
            try w.writeContentPiece([1, 2, 3, 4, 5])
            XCTFail("expected too-much-content to throw")
        } catch {
            // Expected.
        }
    }

    /// Ending an entry whose content is short of the declared size throws.
    func testTooLittleContentThrows() throws {
        let entry = TarEntry(name: "f", typeFlag: 0x30, size: 4,
                             content: TarContent(inline: [1, 2, 3, 4]))
        var w = TarStreamWriter(format: .pax)
        try w.beginEntry(entry)
        try w.writeContentPiece([1, 2])
        do {
            try w.endEntry()
            XCTFail("expected size-mismatch to throw")
        } catch {
            // Expected.
        }
    }

    /// Writing content with no active entry throws.
    func testWriteWithNoEntryThrows() {
        var w = TarStreamWriter(format: .pax)
        do {
            try w.writeContentPiece([1])
            XCTFail("expected no-active-entry to throw")
        } catch {
            // Expected.
        }
    }

    /// Ending with no active entry throws.
    func testEndWithNoEntryThrows() {
        var w = TarStreamWriter(format: .pax)
        do {
            try w.endEntry()
            XCTFail("expected no-active-entry to throw")
        } catch {
            // Expected.
        }
    }

    /// Beginning a second entry before ending the first throws.
    func testBeginWhileActiveThrows() throws {
        let e1 = TarEntry(name: "a", typeFlag: 0x30, size: 0)
        let e2 = TarEntry(name: "b", typeFlag: 0x30, size: 0)
        var w = TarStreamWriter(format: .pax)
        try w.beginEntry(e1)
        do {
            try w.beginEntry(e2)
            XCTFail("expected already-active to throw")
        } catch {
            // Expected.
        }
    }

    /// Finishing while an entry is still active throws.
    func testFinishWhileActiveThrows() throws {
        let e1 = TarEntry(name: "a", typeFlag: 0x30, size: 0)
        var w = TarStreamWriter(format: .pax)
        try w.beginEntry(e1)
        do {
            _ = try w.finish()
            XCTFail("expected active-entry to throw")
        } catch {
            // Expected.
        }
    }

    // MARK: - Helpers

    /// Write `entries` with the streaming writer, feeding each entry's content
    /// in pieces of `pieceSize` bytes.
    private func streamWrite(_ entries: [TarEntry], format: TarFormat,
                             pieceSize: Int) throws -> [UInt8] {
        var w = TarStreamWriter(format: format)
        for entry in entries {
            try w.beginEntry(entry)
            if !isHeaderOnlyType(entry.typeFlag) {
                let content = entry.content.materialize()
                var offset = 0
                while offset < content.count {
                    let end = min(offset + pieceSize, content.count)
                    try w.writeContentPiece(Array(content[offset..<end]))
                    offset = end
                }
            }
            try w.endEntry()
        }
        return try w.finish()
    }

    /// Compare a read-back entry against the entry that was written.
    private func compareEntry(_ got: TarEntry, _ want: TarEntry,
                              format: TarFormat) -> String? {
        if got.name != want.name { return "name \(got.name) != \(want.name)" }
        if got.typeFlag != want.typeFlag {
            return "typeFlag \(got.typeFlag) != \(want.typeFlag)"
        }
        if got.size != want.size { return "size \(got.size) != \(want.size)" }
        if got.linkName != want.linkName {
            return "linkName \(got.linkName) != \(want.linkName)"
        }
        // ustar and gnu truncate the fractional mtime; pax keeps it.
        if format.contains(.pax) {
            if got.modTimeSec != want.modTimeSec {
                return "modTimeSec \(got.modTimeSec) != \(want.modTimeSec)"
            }
        }
        let gc = got.content.materialize()
        let wc = want.content.materialize()
        if gc != wc { return "content differs (\(gc.count) vs \(wc.count) bytes)" }
        return nil
    }
}
