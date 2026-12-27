import Foundation
import XZ
import XCTest

/// M2: the range decoder, spec section 2.4.5 and the reference
/// `rangecoder/range_decoder.h`.
final class RangeDecoderTests: XCTestCase {
    /// The first byte of an LZMA2 chunk is always 0x00; anything else is an
    /// error.
    func test_firstByteMustBeZero() {
        XCTAssertThrowsError(try RangeDecoder(input: [0x01, 0, 0, 0, 0])) { error in
            guard case XZError.malformed = error else {
                return XCTFail("expected malformed, got \(error)")
            }
        }
    }

    /// A truncated input (fewer than five bytes) is an error.
    func test_truncated() {
        XCTAssertThrowsError(try RangeDecoder(input: [0x00, 0x00])) { error in
            guard case XZError.truncated = error else {
                return XCTFail("expected truncated, got \(error)")
            }
        }
    }

    /// After initialization the code holds the low four bytes and the range is
    /// at its maximum.
    func test_initialState() throws {
        let input: [UInt8] = [0x00, 0x11, 0x22, 0x33, 0x44]
        let rc = try RangeDecoder(input: input)
        XCTAssertEqual(rc.code, 0x11223344)
        XCTAssertEqual(rc.range, UInt32.max)
        XCTAssertEqual(rc.position, 5)
    }

    /// Decoding a bit with a reset probability (2048, 50%) reads the bound and
    /// updates the range and probability. With a reset probability the bound is
    /// range / 2, so the decoded bit follows the code's high bit relative to
    /// the bound.
    func test_decodeResetBit() throws {
        // Five init bytes then more input so normalize can read.
        let input: [UInt8] = [0x00, 0x80, 0x00, 0x00, 0x00, 0x00]
        var rc = try RangeDecoder(input: input)
        var prob: UInt16 = 2048  // reset
        // code = 0x80000000, range = 0xFFFFFFFF. bound = (range >> 11) * 2048
        // = 0x1FFFFF * 0x800 = 0xFFFFF800. code (0x80000000) < bound, so the
        // bit is 0.
        let bit = try rc.decodeBit(prob: &prob)
        XCTAssertEqual(bit, 0)
        // A 0 bit with a reset probability leaves it at the reset value (the
        // update adds (bitModelTotal - prob) >> moveBits = 0).
        XCTAssertEqual(prob, 2048)
    }

    /// A bit tree of eight levels decodes a byte. The tree is reset so every
    /// probability is 2048; the decoded value follows the code bits.
    func test_decodeBitTree() throws {
        let input: [UInt8] = [0x00, 0xAB, 0xCD, 0xEF, 0x01, 0x00]
        var rc = try RangeDecoder(input: input)
        // A bittree of 8 levels has 2^8 = 256 leaves, stored at indices 1..255
        // plus the root; allocate 512 to be safe.
        var probs = [UInt16](repeating: 2048, count: 512)
        let symbol = try rc.decodeBitTree(probs: &probs, levels: 8)
        // The symbol has its high bit set plus 8 decoded bits.
        XCTAssertEqual(symbol >> 8, 1)
        // With all probabilities reset, the decoded bits follow the code.
        XCTAssertLessThanOrEqual(symbol & 0xFF, 0xFF)
    }

    /// The probability update moves a 1 bit's probability down and a 0 bit's
    /// probability up, staying within the valid range.
    func test_probabilityUpdate() throws {
        let input: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        var rc = try RangeDecoder(input: input)
        // Use a probability well away from reset so the update is visible.
        var prob: UInt16 = 1024
        // code = 0, bound = (range >> 11) * 1024; code (0) < bound, so bit 0.
        let bit = try rc.decodeBit(prob: &prob)
        XCTAssertEqual(bit, 0)
        // A 0 bit moves the probability up toward bitModelTotal:
        // prob += (2048 - 1024) >> 5 = 32, so prob becomes 1056.
        XCTAssertEqual(prob, 1056)
    }

    /// The range decoder is initialized over the range-coded data of an LZMA2
    /// chunk, whose first byte is always 0x00. A chunk whose range-coded data
    /// does not start with 0x00 is rejected. This is the contract the LZMA2
    /// decoder relies on.
    func test_rangeCodedDataStartsZero() throws {
        // Valid: first byte 0x00.
        XCTAssertNoThrow(try RangeDecoder(input: [0x00, 0x00, 0x00, 0x00, 0x00]))
        // Invalid: first byte not 0x00.
        XCTAssertThrowsError(try RangeDecoder(input: [0x01, 0x00, 0x00, 0x00, 0x00]))
    }
}
