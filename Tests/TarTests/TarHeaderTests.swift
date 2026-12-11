import Foundation
@testable import Tar
import XCTest

/// M1 section-named unit tests for the header decoder.
///
/// Each test names the rule it covers and the source that defines it:
/// the POSIX ustar/pax specification, the GNU tar documentation, or the
/// Go `archive/tar` reference implementation.
final class TarHeaderTests: XCTestCase {

    // MARK: - Helpers

    /// Build a 512-byte header block with the given fields, then fix up the
    /// checksum so the block is valid.
    private func makeBlock(
        name: String = "file",
        mode: Int64 = 0o644,
        uid: Int64 = 0,
        gid: Int64 = 0,
        size: Int64 = 0,
        modTime: Int64 = 0,
        typeFlag: UInt8 = 0x30, // '0'
        linkName: String = "",
        userName: String = "",
        groupName: String = "",
        devMajor: Int64 = 0,
        devMinor: Int64 = 0,
        prefix: String = "",
        magic: [UInt8] = Array("ustar\0".utf8),
        version: [UInt8] = Array("00".utf8),
        trailer: [UInt8] = [0, 0, 0, 0]
    ) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 512)
        func put(_ s: String, at offset: Int, width: Int) {
            let bytes = Array(s.utf8)
            for i in 0..<min(bytes.count, width) {
                b[offset + i] = bytes[i]
            }
        }
        func putNum(_ v: Int64, at offset: Int, width: Int) {
            // Octal, right-justified, NUL-terminated.
            let s = String(v, radix: 8)
            let bytes = Array(s.utf8)
            let start = offset + width - bytes.count
            for i in 0..<bytes.count {
                b[start + i] = bytes[i]
            }
        }
        put(name, at: 0, width: 100)
        putNum(mode, at: 100, width: 8)
        putNum(uid, at: 108, width: 8)
        putNum(gid, at: 116, width: 8)
        putNum(size, at: 124, width: 12)
        putNum(modTime, at: 136, width: 12)
        // Checksum placeholder: spaces.
        for i in 148..<156 { b[i] = 0x20 }
        b[156] = typeFlag
        put(linkName, at: 157, width: 100)
        for (i, c) in magic.enumerated() { b[257 + i] = c }
        for (i, c) in version.enumerated() { b[263 + i] = c }
        put(userName, at: 265, width: 32)
        put(groupName, at: 297, width: 32)
        putNum(devMajor, at: 329, width: 8)
        putNum(devMinor, at: 337, width: 8)
        put(prefix, at: 345, width: 155)
        for (i, c) in trailer.enumerated() { b[508 + i] = c }
        // Fix the checksum.
        let (unsigned, _) = TarHeader.checksum(of: b)
        let cs = String(unsigned, radix: 8)
        let csBytes = Array(cs.utf8)
        let start = 148 + 8 - csBytes.count
        for i in 0..<csBytes.count { b[start + i] = csBytes[i] }
        return b
    }

    // MARK: - Field offsets and widths

    /// POSIX ustar: name is bytes 0–99 (100 bytes).
    func test_ustar_name_offset_0_width_100() throws {
        let b = makeBlock(name: String(repeating: "a", count: 100))
        let h = try TarHeader.decode(b)
        XCTAssertEqual(h.rawName.count, 100)
        XCTAssertEqual(h.name, String(repeating: "a", count: 100))
    }

    /// POSIX ustar: mode is bytes 100–107 (8 bytes).
    func test_ustar_mode_offset_100_width_8() throws {
        let h = try TarHeader.decode(makeBlock(mode: 0o755))
        XCTAssertEqual(h.mode, 0o755)
    }

    /// POSIX ustar: uid is bytes 108–115 (8 bytes).
    func test_ustar_uid_offset_108_width_8() throws {
        let h = try TarHeader.decode(makeBlock(uid: 1000))
        XCTAssertEqual(h.uid, 1000)
    }

    /// POSIX ustar: gid is bytes 116–123 (8 bytes).
    func test_ustar_gid_offset_116_width_8() throws {
        let h = try TarHeader.decode(makeBlock(gid: 2000))
        XCTAssertEqual(h.gid, 2000)
    }

    /// POSIX ustar: size is bytes 124–135 (12 bytes).
    func test_ustar_size_offset_124_width_12() throws {
        let h = try TarHeader.decode(makeBlock(size: 12345))
        XCTAssertEqual(h.size, 12345)
    }

    /// POSIX ustar: modtime is bytes 136–147 (12 bytes).
    func test_ustar_modtime_offset_136_width_12() throws {
        let h = try TarHeader.decode(makeBlock(modTime: 1700000000))
        XCTAssertEqual(h.modTime, 1700000000)
    }

    /// POSIX ustar: chksum is bytes 148–155 (8 bytes).
    func test_ustar_chksum_offset_148_width_8() throws {
        let b = makeBlock()
        // The checksum field is at 148–155; verify it parses as octal.
        XCTAssertNotNil(TarHeader.parseOctal(b[148..<156]))
    }

    /// POSIX ustar: typeflag is byte 156 (1 byte).
    func test_ustar_typeflag_offset_156_width_1() throws {
        let h = try TarHeader.decode(makeBlock(typeFlag: 0x35)) // '5'
        XCTAssertEqual(h.typeFlag, 0x35)
    }

    /// POSIX ustar: linkname is bytes 157–256 (100 bytes).
    func test_ustar_linkname_offset_157_width_100() throws {
        let h = try TarHeader.decode(makeBlock(linkName: "target"))
        XCTAssertEqual(h.linkName, "target")
    }

    /// POSIX ustar: magic is bytes 257–262 (6 bytes).
    func test_ustar_magic_offset_257_width_6() throws {
        let h = try TarHeader.decode(makeBlock())
        XCTAssertTrue(h.format.contains(.ustar))
    }

    /// POSIX ustar: version is bytes 263–264 (2 bytes).
    func test_ustar_version_offset_263_width_2() throws {
        let h = try TarHeader.decode(makeBlock())
        XCTAssertTrue(h.format.contains(.ustar))
    }

    /// POSIX ustar: uname is bytes 265–296 (32 bytes).
    func test_ustar_uname_offset_265_width_32() throws {
        let h = try TarHeader.decode(makeBlock(userName: "alice"))
        XCTAssertEqual(h.userName, "alice")
    }

    /// POSIX ustar: gname is bytes 297–328 (32 bytes).
    func test_ustar_gname_offset_297_width_32() throws {
        let h = try TarHeader.decode(makeBlock(groupName: "staff"))
        XCTAssertEqual(h.groupName, "staff")
    }

    /// POSIX ustar: devmajor is bytes 329–336 (8 bytes).
    func test_ustar_devmajor_offset_329_width_8() throws {
        let h = try TarHeader.decode(makeBlock(devMajor: 8))
        XCTAssertEqual(h.devMajor, 8)
    }

    /// POSIX ustar: devminor is bytes 337–344 (8 bytes).
    func test_ustar_devminor_offset_337_width_8() throws {
        let h = try TarHeader.decode(makeBlock(devMinor: 24))
        XCTAssertEqual(h.devMinor, 24)
    }

    /// POSIX ustar: prefix is bytes 345–499 (155 bytes).
    func test_ustar_prefix_offset_345_width_155() throws {
        let h = try TarHeader.decode(makeBlock(prefix: "dir"))
        XCTAssertEqual(h.prefix, "dir")
    }

    // MARK: - Octal numbers with space or NUL terminators

    /// POSIX ustar: octal fields are right-justified and NUL-terminated.
    func test_octal_nul_terminated() throws {
        // A size of 1 in a 12-byte field: "000000000001\0".
        let h = try TarHeader.decode(makeBlock(size: 1))
        XCTAssertEqual(h.size, 1)
    }

    /// POSIX ustar: octal fields may be space-padded (some writers).
    func test_octal_space_padded() throws {
        var b = makeBlock(size: 42)
        // Overwrite the size field with space-padded octal.
        let s = String(42, radix: 8) // "52"
        for i in 124..<136 { b[i] = 0x20 }
        let bytes = Array(s.utf8)
        for i in 0..<bytes.count { b[124 + i] = bytes[i] }
        // Re-fix the checksum.
        let (unsigned, _) = TarHeader.checksum(of: b)
        let cs = String(unsigned, radix: 8)
        let csBytes = Array(cs.utf8)
        let start = 148 + 8 - csBytes.count
        for i in 0..<csBytes.count { b[start + i] = csBytes[i] }
        let h = try TarHeader.decode(b)
        XCTAssertEqual(h.size, 42)
    }

    /// Go archive/tar: parseOctal trims spaces and NULs before parsing.
    func test_go_parseOctal_trims_spaces_and_nuls() {
        // "  17\0\0" -> 15 (octal 17 = decimal 15)
        let b: [UInt8] = [0x20, 0x20, 0x31, 0x37, 0x00, 0x00, 0x00, 0x00]
        XCTAssertEqual(TarHeader.parseOctal(b[0..<8]), 15)
        // All spaces -> 0
        let empty: [UInt8] = [0x20, 0x20, 0x20, 0x20]
        XCTAssertEqual(TarHeader.parseOctal(empty[0..<4]), 0)
        // Empty -> 0
        XCTAssertEqual(TarHeader.parseOctal([UInt8]()[0..<0]), 0)
    }

    // MARK: - Base-256 numbers, positive and negative

    /// GNU tar: base-256 positive numbers (high bit set).
    func test_base256_positive() {
        // 256 in a 12-byte field: 0x80 0x00 ... 0x01 0x00
        var b = [UInt8](repeating: 0, count: 12)
        b[0] = 0x80
        b[10] = 0x01
        XCTAssertEqual(TarHeader.parseNumeric(b[0..<12]), 256)
    }

    /// GNU tar: base-256 negative numbers (two's complement).
    func test_base256_negative() {
        // -1 in 8 bytes: all 0xff.
        let b = [UInt8](repeating: 0xff, count: 8)
        XCTAssertEqual(TarHeader.parseNumeric(b[0..<8]), -1)
        // -2 in 8 bytes: 0xff ... 0xfe.
        var b2 = [UInt8](repeating: 0xff, count: 8)
        b2[7] = 0xfe
        XCTAssertEqual(TarHeader.parseNumeric(b2[0..<8]), -2)
    }

    /// GNU tar: base-256 overflow is an error.
    func test_base256_overflow() {
        // A positive base-256 number whose top data bit is set overflows
        // int64: 0x80 (sign bit, positive) then 0x80 then seven 0xff.
        var b = [UInt8](repeating: 0xff, count: 9)
        b[0] = 0x80
        XCTAssertNil(TarHeader.parseNumeric(b[0..<9]))
        // A negative that fits: 9 bytes all 0xff is -1.
        let neg = [UInt8](repeating: 0xff, count: 9)
        XCTAssertEqual(TarHeader.parseNumeric(neg[0..<9]), -1)
    }

    // MARK: - Checksum, signed and unsigned

    /// POSIX ustar: the checksum is the sum of all bytes with the checksum
    /// field treated as spaces; it may be stored signed or unsigned.
    func test_checksum_unsigned() throws {
        let b = makeBlock()
        let (unsigned, _) = TarHeader.checksum(of: b)
        let stored = TarHeader.parseOctal(b[148..<156])
        XCTAssertEqual(stored, unsigned)
    }

    /// POSIX ustar: a header with a bad checksum is malformed.
    func test_checksum_bad_is_malformed() {
        var b = makeBlock()
        b[148] = 0x30 // '0' — corrupt the checksum
        XCTAssertThrowsError(try TarHeader.decode(b)) { error in
            guard case TarError.malformed = error else {
                return XCTFail("expected malformed, got \(error)")
            }
        }
    }

    // MARK: - ustar prefix + name join

    /// POSIX ustar: when a prefix is present, the name is prefix + "/" + name.
    func test_ustar_prefix_name_join() throws {
        let h = try TarHeader.decode(makeBlock(name: "file", prefix: "dir"))
        XCTAssertEqual(h.name, "dir/file")
        XCTAssertEqual(h.rawName, "file")
        XCTAssertEqual(h.prefix, "dir")
    }

    /// POSIX ustar: when no prefix is present, the name is just the name.
    func test_ustar_no_prefix() throws {
        let h = try TarHeader.decode(makeBlock(name: "file"))
        XCTAssertEqual(h.name, "file")
        XCTAssertEqual(h.prefix, "")
    }

    // MARK: - Type flags

    /// POSIX ustar / GNU tar: the type flag byte identifies the entry kind.
    func test_typeflags() throws {
        let cases: [(UInt8, String)] = [
            (0x30, "regular file '0'"),
            (0x00, "regular file NUL"),
            (0x31, "hard link '1'"),
            (0x32, "symlink '2'"),
            (0x33, "char device '3'"),
            (0x34, "block device '4'"),
            (0x35, "directory '5'"),
            (0x36, "fifo '6'"),
            (0x37, "contiguous '7'"),
            (0x78, "pax x header 'x'"),
            (0x67, "pax g header 'g'"),
            (0x53, "gnu sparse 'S'"),
            (0x4c, "gnu long name 'L'"),
            (0x4b, "gnu long link 'K'"),
        ]
        for (flag, label) in cases {
            let h = try TarHeader.decode(makeBlock(typeFlag: flag))
            XCTAssertEqual(h.typeFlag, flag, "\(label)")
        }
    }

    // MARK: - Format detection by magic and version

    /// POSIX ustar: magic "ustar\0" version "00" -> USTAR | PAX.
    func test_format_ustar() throws {
        let h = try TarHeader.decode(makeBlock())
        XCTAssertEqual(h.format, [.ustar, .pax])
    }

    /// GNU tar: magic "ustar " version " \0" -> GNU.
    func test_format_gnu() throws {
        let h = try TarHeader.decode(makeBlock(
            magic: Array("ustar ".utf8),
            version: [0x20, 0x00]))
        XCTAssertEqual(h.format, .gnu)
    }

    /// STAR: magic "ustar\0" trailer "tar\0" -> STAR.
    func test_format_star() throws {
        let h = try TarHeader.decode(makeBlock(
            trailer: Array("tar\0".utf8)))
        XCTAssertEqual(h.format, .star)
    }

    /// V7: no magic -> V7.
    func test_format_v7() throws {
        let h = try TarHeader.decode(makeBlock(
            magic: [0, 0, 0, 0, 0, 0],
            version: [0, 0]))
        XCTAssertEqual(h.format, .v7)
    }

    // MARK: - Format name (Go Format.String)

    /// Go archive/tar: Format.String() for a single bit is the bare name.
    func test_format_name_single() {
        XCTAssertEqual(TarFormat.ustar.name, "USTAR")
        XCTAssertEqual(TarFormat.gnu.name, "GNU")
        XCTAssertEqual(TarFormat.pax.name, "PAX")
        XCTAssertEqual(TarFormat.v7.name, "V7")
        XCTAssertEqual(TarFormat.star.name, "STAR")
    }

    /// Go archive/tar: Format.String() for multiple bits is "(A | B)".
    func test_format_name_combined() {
        XCTAssertEqual(TarFormat([.ustar, .pax]).name, "(USTAR | PAX)")
    }

    /// Go archive/tar: Format.String() for no bits is "<unknown>".
    func test_format_name_unknown() {
        XCTAssertEqual(TarFormat.unknown.name, "<unknown>")
    }

    // MARK: - Block size

    /// POSIX ustar: a header block is exactly 512 bytes.
    func test_block_size_512() {
        XCTAssertThrowsError(try TarHeader.decode([UInt8](repeating: 0, count: 511)))
        XCTAssertThrowsError(try TarHeader.decode([UInt8](repeating: 0, count: 513)))
    }
}
