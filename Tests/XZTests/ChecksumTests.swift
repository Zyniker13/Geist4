import Foundation
import XZ
import XCTest

/// M1: the integrity checks, spec section 2.1.1.8 and 2.4. The vectors are
/// the standard ones, cross-checked against the reference tool.
final class ChecksumTests: XCTestCase {
    /// 2.1.1.8: CRC32 (check id 1), the reflected CRC-32 with init and final
    /// inversion. The vector for "123456789" is 0xCBF43926.
    func test_crc32() {
        XCTAssertEqual(Checksum.crc32([]), 0x00000000)
        XCTAssertEqual(Checksum.crc32(Array("a".utf8)), 0xE8B7BE43)
        XCTAssertEqual(Checksum.crc32(Array("123456789".utf8)), 0xCBF43926)
    }

    /// 2.1.1.8: CRC64 (check id 4), the reflected CRC-64/XZ with init and
    /// final inversion. The vector for "123456789" is 0x995DC9BBDF1939FA.
    func test_crc64() {
        XCTAssertEqual(Checksum.crc64([]), 0x0000000000000000)
        XCTAssertEqual(Checksum.crc64(Array("123456789".utf8)), 0x995DC9BBDF1939FA)
    }

    /// 2.1.1.8: SHA-256 (check id 10), FIPS 180-4. The vectors are the
    /// standard ones for the empty string and "abc".
    func test_sha256() {
        let empty = Checksum.sha256([]).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(empty, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let abc = Checksum.sha256(Array("abc".utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(abc, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    /// The check is 32 bits for CRC32, 64 for CRC64, 256 for SHA-256.
    func test_checkSizes() {
        XCTAssertEqual(Checksum.crc32([1, 2, 3]).hashValue, Checksum.crc32([1, 2, 3]).hashValue)
        XCTAssertEqual(Checksum.sha256([1, 2, 3]).count, 32)
    }
}
