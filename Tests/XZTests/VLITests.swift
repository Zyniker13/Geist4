import Foundation
import XZ
import XCTest

/// M1: variable-length integers, spec section 2.1.1.5.
final class VLITests: XCTestCase {
    /// 2.1.1.5: a one-byte VLI holds 0x00–0x7F.
    func test_oneByte() throws {
        for v: UInt64 in [0, 1, 0x7F] {
            let encoded = try VLI.encode(v)
            XCTAssertEqual(encoded.count, 1)
            let (got, next) = try VLI.decode(encoded, offset: 0)
            XCTAssertEqual(got, v)
            XCTAssertEqual(next, 1)
        }
    }

    /// 2.1.1.5: the encoding is little-endian seven-bit groups, high bit set
    /// on every byte but the last.
    func test_twoByte() throws {
        // 0x00 is 0x00; 0x80 is 0x80 0x01; 0x3FFF is 0xFF 0x7F.
        let cases: [(UInt64, [UInt8])] = [
            (0x80, [0x80, 0x01]),
            (0xFF, [0xFF, 0x01]),
            (0x3FFF, [0xFF, 0x7F]),
        ]
        for (v, expected) in cases {
            XCTAssertEqual(try VLI.encode(v), expected)
            let (got, _) = try VLI.decode(expected, offset: 0)
            XCTAssertEqual(got, v)
        }
    }

    /// 2.1.1.5: a VLI is at most nine bytes and its value at most UInt64.max/2.
    func test_maxValue() throws {
        let encoded = try VLI.encode(VLI.max)
        XCTAssertEqual(encoded.count, VLI.maxBytes)
        let (got, _) = try VLI.decode(encoded, offset: 0)
        XCTAssertEqual(got, VLI.max)
    }

    /// 2.1.1.5: a value over the maximum is an error.
    func test_overMax() {
        XCTAssertThrowsError(try VLI.encode(VLI.max + 1))
    }

    /// 2.1.1.5: the encoding must be the most compact form; a multi-byte VLI
    /// whose most significant seven-bit group is zero is rejected.
    func test_notCompact() {
        // 0x00 0x00 decodes to a two-byte zero, which is not compact.
        XCTAssertThrowsError(try VLI.decode([0x80, 0x00], offset: 0))
    }

    /// 2.1.1.5: a VLI longer than nine bytes is rejected.
    func test_tooLong() {
        // Ten continuation bytes then a terminator.
        var data = [UInt8](repeating: 0x80, count: 10)
        data[9] = 0x01
        XCTAssertThrowsError(try VLI.decode(data, offset: 0))
    }

    /// A truncated VLI (the high bit set on the last available byte) is an
    /// error carrying the offset.
    func test_truncated() {
        XCTAssertThrowsError(try VLI.decode([0x80], offset: 0)) { error in
            guard case XZError.truncated(let offset) = error else {
                return XCTFail("expected truncated, got \(error)")
            }
            XCTAssertEqual(offset, 1)
        }
    }

    /// Decoding at a nonzero offset reads from there and returns the next
    /// offset.
    func test_offset() throws {
        var data: [UInt8] = [0xAA, 0xBB]  // prefix
        data.append(contentsOf: try VLI.encode(0x1234))
        let (got, next) = try VLI.decode(data, offset: 2)
        XCTAssertEqual(got, 0x1234)
        XCTAssertEqual(next, data.count)
    }

    /// Round-trip a spread of values.
    func test_roundTrip() throws {
        for v: UInt64 in [0, 1, 63, 64, 127, 128, 255, 16383, 16384,
                          1_000_000, UInt64.max / 2 - 1, UInt64.max / 2] {
            let encoded = try VLI.encode(v)
            let (got, _) = try VLI.decode(encoded, offset: 0)
            XCTAssertEqual(got, v, "round trip failed for \(v)")
        }
    }
}
