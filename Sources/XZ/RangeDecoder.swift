import Foundation

/// The range decoder of the LZMA range coder (spec section 2.4.5 and the
/// reference `rangecoder/range_decoder.h`).
///
/// The decoder keeps a `range` and a `code`. Decoding a bit with a probability
/// computes a bound from the probability, compares the code to it, and updates
/// the range, the code, and the probability. When the range falls below the
/// top value, a new input byte is shifted in (`normalize`).
///
/// Probabilities are 16-bit values in the range 1 to 4095 (`bitModelTotal - 1`);
/// a reset probability is `bitModelTotal / 2` (2048), meaning 50%.
public struct RangeDecoder {
    /// The constants of the range coder, from `range_common.h`.
    public static let shiftBits = 8
    public static let topBits = 24
    public static let topValue: UInt32 = 1 << topBits  // 1 << 24
    public static let bitModelTotalBits = 11
    public static let bitModelTotal: UInt32 = 1 << bitModelTotalBits  // 2048
    public static let moveBits = 5

    /// The decoded range.
    public var range: UInt32
    /// The decoded code.
    public var code: UInt32
    /// The input bytes.
    public var input: [UInt8]
    /// The current read position in `input`.
    public var position: Int

    /// Create a range decoder over `input`.
    ///
    /// The first five bytes initialize the decoder: the first byte must be
    /// 0x00 (the LZMA2 chunk format always includes it), and the next four
    /// become the initial code.
    ///
    /// - Throws: `XZError` when the input is truncated or the first byte is
    ///   not 0x00.
    public init(input: [UInt8]) throws {
        self.input = input
        self.position = 0
        self.range = UInt32.max
        self.code = 0
        // Read the first five bytes.
        for i in 0..<5 {
            guard position < input.count else {
                throw XZError.truncated(offset: Int64(position))
            }
            let byte = input[position]
            if i == 0 && byte != 0x00 {
                // The first byte of an LZMA2 chunk is always 0x00.
                throw XZError.malformed(rule: "LZMA2 chunk first byte is not 0x00", offset: Int64(position))
            }
            code = (code << 8) | UInt32(byte)
            position += 1
        }
    }

    /// Whether decoding has finished cleanly: the code is zero.
    public var isFinished: Bool {
        code == 0
    }

    /// Shift in a new input byte when the range is too small.
    ///
    /// - Throws: `XZError.truncated` when more input is needed but none is
    ///   available.
    public mutating func normalize() throws {
        if range < RangeDecoder.topValue {
            range <<= RangeDecoder.shiftBits
            guard position < input.count else {
                throw XZError.truncated(offset: Int64(position))
            }
            code = (code << RangeDecoder.shiftBits) | UInt32(input[position])
            position += 1
        }
    }

    /// Decode one bit with probability `prob` (a 16-bit value).
    ///
    /// - Returns: the decoded bit (0 or 1).
    /// - Throws: `XZError.truncated` when more input is needed.
    @discardableResult
    public mutating func decodeBit(prob: inout UInt16) throws -> UInt32 {
        try normalize()
        // bound = (range >> bitModelTotalBits) * prob
        let bound = (range >> RangeDecoder.bitModelTotalBits) * UInt32(prob)
        if code < bound {
            // Bit is 0.
            range = bound
            prob += UInt16((RangeDecoder.bitModelTotal - UInt32(prob)) >> RangeDecoder.moveBits)
            return 0
        } else {
            // Bit is 1.
            range -= bound
            code -= bound
            prob -= UInt16(UInt32(prob) >> RangeDecoder.moveBits)
            return 1
        }
    }

    /// Decode a bit tree of `levels` levels, returning the decoded index.
    ///
    /// The tree is stored in `probs` in level order: the root is `probs[1]`,
    /// its children `probs[2]` and `probs[3]`, and so on, so a node at index
    /// `i` has children `probs[2*i]` and `probs[2*i + 1]`. The decoded index
    /// has its high bit set (the path from the root), with `levels` bits below
    /// it.
    ///
    /// - Throws: `XZError.truncated` when more input is needed.
    public mutating func decodeBitTree(probs: inout [UInt16], levels: Int) throws -> UInt32 {
        var symbol: UInt32 = 1
        for _ in 0..<levels {
            let bit = try decodeBit(prob: &probs[Int(symbol)])
            symbol = (symbol << 1) + bit
        }
        return symbol
    }
}
