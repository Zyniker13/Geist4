import XCTest
@testable import Tar

/// Direct unit tests for the sparse-map parsing helpers in TarSparse.swift.
///
/// The most important case here is a regression test for the
/// non-zero-`startIndex` `ArraySlice` trap: `parseSparseArray` builds
/// `block[base..<base + 12]` windows whose `startIndex` is `base` (non-zero
/// for every entry after the first). Indexing such a slice with `[0]` traps
/// with "Index out of bounds"; the code must use `.first` instead. A block
/// with at least two entries (entry 0 non-zero so the loop reaches entry 1)
/// exercises that path.
final class TarSparseTests: XCTestCase {
    /// Encode an Int64 as a 12-byte octal field, left-justified and space
    /// padded, the way tar headers store numeric fields.
    private func octalField(_ value: Int64) -> [UInt8] {
        var digits: [UInt8] = []
        var v = value
        if v == 0 {
            digits.append(0x30) // "0"
        } else {
            while v > 0 {
                digits.append(0x30 + UInt8(v & 7))
                v >>= 3
            }
            digits.reverse()
        }
        var bytes = [UInt8](repeating: 0x20, count: 12)
        for (i, d) in digits.enumerated() {
            bytes[i] = d
        }
        return bytes
    }

    /// Build a 512-byte sparse-array block from a list of (offset, length)
    /// entries. Entries beyond the list are left zero (the terminator).
    private func makeBlock(_ entries: [(Int64, Int64)]) -> [UInt8] {
        var block = [UInt8](repeating: 0x00, count: 512)
        for (i, e) in entries.enumerated() {
            let base = i * 24
            let off = octalField(e.0)
            let len = octalField(e.1)
            for j in 0..<12 {
                block[base + j] = off[j]
                block[base + 12 + j] = len[j]
            }
        }
        return block
    }

    /// A single-entry block: entry 0 non-zero, then the terminator.
    func testParseSparseArraySingleEntry() {
        let block = makeBlock([(100, 50)])
        let r = parseSparseArray(block)
        XCTAssertEqual(r.entries.count, 1)
        XCTAssertEqual(r.entries[0].offset, 100)
        XCTAssertEqual(r.entries[0].length, 50)
        XCTAssertFalse(r.isExtended)
    }

    /// The regression case: two entries so the loop reaches entry 1 (base 24,
    /// a non-zero `startIndex` slice). The old `offsetBytes[0]` trapped here;
    /// the fixed `.first` must parse cleanly.
    func testParseSparseArrayMultiEntryNonZeroStartIndex() {
        let block = makeBlock([(100, 50), (200, 30)])
        let r = parseSparseArray(block)
        XCTAssertEqual(r.entries.count, 2)
        XCTAssertEqual(r.entries[0].offset, 100)
        XCTAssertEqual(r.entries[0].length, 50)
        XCTAssertEqual(r.entries[1].offset, 200)
        XCTAssertEqual(r.entries[1].length, 30)
        XCTAssertFalse(r.isExtended)
    }

    /// A full block of 21 entries (512 / 24) with the isExtended flag set at
    /// byte 504.
    func testParseSparseArrayFullBlockExtended() {
        var entries: [(Int64, Int64)] = []
        for i in 0..<21 {
            entries.append((Int64(i) * 1000, 100))
        }
        var block = makeBlock(entries)
        block[504] = 1 // isExtended flag.
        let r = parseSparseArray(block)
        XCTAssertEqual(r.entries.count, 21)
        XCTAssertTrue(r.isExtended)
    }

    /// An empty block (all zeros) yields no entries and no extension.
    func testParseSparseArrayEmpty() {
        let r = parseSparseArray([UInt8](repeating: 0x00, count: 512))
        XCTAssertEqual(r.entries.count, 0)
        XCTAssertFalse(r.isExtended)
    }

    /// validateSparseEntries accepts a well-formed, non-overlapping map and
    /// rejects a negative length and an out-of-range end.
    func testValidateSparseEntries() {
        XCTAssertTrue(validateSparseEntries(
            [SparseEntry(offset: 0, length: 100), SparseEntry(offset: 200, length: 50)],
            size: 300
        ))
        XCTAssertFalse(validateSparseEntries(
            [SparseEntry(offset: 0, length: -1)], size: 100
        ))
        XCTAssertFalse(validateSparseEntries(
            [SparseEntry(offset: 0, length: 100)], size: 50
        ))
    }

    /// invertSparseEntries turns data regions into the holes between them.
    func testInvertSparseEntries() {
        // Data at [0,100) and [200,250): holes at [100,200) and [250,300).
        let holes = invertSparseEntries(
            [SparseEntry(offset: 0, length: 100), SparseEntry(offset: 200, length: 50)],
            size: 300
        )
        XCTAssertEqual(holes.count, 2)
        XCTAssertEqual(holes[0].offset, 100)
        XCTAssertEqual(holes[0].length, 100)
        XCTAssertEqual(holes[1].offset, 250)
        XCTAssertEqual(holes[1].length, 50)
    }

    /// An empty map is one hole covering the whole file.
    func testInvertSparseEmptyEntries() {
        let holes = invertSparseEntries([], size: 1000)
        XCTAssertEqual(holes.count, 1)
        XCTAssertEqual(holes[0].offset, 0)
        XCTAssertEqual(holes[0].length, 1000)
    }

    // MARK: - Archive-level malformed sparse map

    /// Build a valid 512-byte ustar header block for a GNU sparse file
    /// (typeflag 'S') whose sparse map is deliberately malformed: the single
    /// data region (0, 1000) extends past the real size (500), so
    /// `validateSparseEntries` must reject it. The header itself is well
    /// formed (valid checksum, parseable numeric fields) so the reader gets
    /// all the way to the sparse validation and throws there.
    private func makeMalformedSparseHeader() -> [UInt8] {
        var b = [UInt8](repeating: 0x00, count: 512)
        func put(_ s: String, at off: Int) {
            for (i, u) in s.utf8.enumerated() { b[off + i] = u }
        }
        put("sparse", at: 0)                       // name
        put("644", at: 100)                        // mode
        put("0", at: 108)                          // uid
        put("0", at: 116)                          // gid
        put("1000", at: 124)                       // size (physical, 512)
        put("0", at: 136)                          // modtime
        b[156] = 0x53                              // typeflag 'S'
        put("ustar", at: 257)                      // magic (NUL at 262)
        put("00", at: 263)                         // version
        // Sparse array: entry 0 = (offset 0, length 1000) at bytes 386..410.
        let off = octalField(0)
        let len = octalField(1000)
        for j in 0..<12 {
            b[386 + j] = off[j]
            b[398 + j] = len[j]
        }
        b[482] = 0                                 // isExtended flag (none)
        let real = octalField(500)                 // real size at 483..495
        for j in 0..<12 { b[483 + j] = real[j] }
        // Checksum: sum of all bytes with the checksum field (148..156)
        // treated as spaces, stored as a 6-digit octal field.
        var sum: Int64 = 0
        for (i, c) in b.enumerated() {
            sum += Int64((148...155).contains(i) ? 0x20 : c)
        }
        var cs = String(sum, radix: 8)
        while cs.count < 6 { cs = "0" + cs }
        for (i, u) in cs.utf8.enumerated() { b[148 + i] = u }
        b[154] = 0x00                              // NUL terminator
        b[155] = 0x20                              // space
        return b
    }

    /// A malformed old-GNU sparse map must make the reader throw
    /// `TarError.malformed` (not trap) when the archive is read.
    func testMalformedSparseMapThrows() {
        let header = makeMalformedSparseHeader()
        var data = header
        data.append(contentsOf: [UInt8](repeating: 0x00, count: 512)) // content
        data.append(contentsOf: [UInt8](repeating: 0x00, count: 512)) // EOF
        let reader = TarReader()
        XCTAssertThrowsError(try reader.read(data)) { error in
            guard case TarError.malformed(let msg) = error else {
                XCTFail("expected TarError.malformed, got \(error)")
                return
            }
            XCTAssertEqual(msg, "invalid sparse entries")
        }
    }
}
