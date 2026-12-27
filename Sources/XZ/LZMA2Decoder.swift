import Foundation

/// The LZMA2 chunk decoder (spec section 2.4.5 and the reference
/// `lzma/lzma2_decoder.c`).
///
/// An LZMA2 stream is a sequence of chunks. Each chunk starts with a control
/// byte that says what the chunk is:
///
/// - `0x00`: the end marker; the stream ends.
/// - `0x01` or `0x02`: an uncompressed chunk; the data follows verbatim.
/// - `0x80` and above: an LZMA chunk; the data is range-coded and decoded with
///   the LZMA decoder.
///
/// The control byte's high bits also say whether the chunk resets the
/// dictionary and whether it carries new LZMA properties (lc/lp/pb).
public struct LZMA2Decoder {
    /// The dictionary properties byte (lc/lp/pb) of the current LZMA state.
    public var dictionarySize: UInt64 = 0
    /// The lc/lp/pb options byte, or nil when not yet set.
    public var properties: UInt8? = nil
    /// Whether the next LZMA chunk must carry new properties.
    public var needProperties: Bool = true
    /// Whether the next chunk resets the dictionary.
    public var needDictionaryReset: Bool = true

    /// Create an LZMA2 decoder.
    public init() {}

    /// Decode a whole LZMA2 stream into `output`.
    ///
    /// - Parameters:
    ///   - input: the LZMA2 stream bytes.
    ///   - output: the decoded bytes, appended to.
    ///   - uncompressedSize: the expected uncompressed size for the whole
    ///     stream, or nil when unknown.
    /// - Throws: `XZError` when the stream is malformed.
    public static func decode(input: [UInt8], output: inout [UInt8],
                              uncompressedSize: UInt64?) throws {
        var decoder = LZMA2Decoder()
        try decoder.decodeStream(input: input, output: &output, uncompressedSize: uncompressedSize)
    }

    /// Decode the stream, mutating the decoder state.
    mutating func decodeStream(input: [UInt8], output: inout [UInt8],
                               uncompressedSize: UInt64?) throws {
        var pos = 0
        var produced: UInt64 = 0
        // The LZMA decoder and its range decoder live across chunks that share
        // properties, so they are created lazily and kept.
        var lzma: LZMADecoder? = nil

        while pos < input.count {
            let control = input[pos]
            pos += 1

            // End marker.
            if control == 0x00 {
                return
            }

            // Dictionary reset and properties handling.
            if control >= 0xE0 || control == 0x01 {
                needProperties = true
                needDictionaryReset = true
            } else if needDictionaryReset {
                throw XZError.malformed(rule: "LZMA2 chunk needs a dictionary reset", offset: Int64(pos - 1))
            }

            if needDictionaryReset {
                // A dictionary reset starts a fresh LZMA decoder. If the chunk
                // also carries new properties they are read below; otherwise
                // the decoder is recreated with the current properties.
                needDictionaryReset = false
                if let props = properties {
                    let decoded = try LZMAProps.decode(props)
                    lzma = LZMADecoder(lc: decoded.lc, lp: decoded.lp, pb: decoded.pb)
                } else {
                    lzma = nil
                }
            }

            if control >= 0x80 {
                // LZMA chunk.
                var uncompressedSizeChunk = UInt64(control & 0x1F) << 16
                guard pos < input.count else { throw XZError.truncated(offset: Int64(pos)) }
                uncompressedSizeChunk += UInt64(input[pos]) << 8
                pos += 1
                guard pos < input.count else { throw XZError.truncated(offset: Int64(pos)) }
                uncompressedSizeChunk += UInt64(input[pos]) + 1
                pos += 1

                // Compressed size (two bytes, plus one).
                guard pos + 1 < input.count else { throw XZError.truncated(offset: Int64(pos)) }
                var compressedSize = UInt64(input[pos]) << 8
                pos += 1
                compressedSize += UInt64(input[pos]) + 1
                pos += 1

                // New properties?
                if control >= 0xC0 {
                    guard pos < input.count else { throw XZError.truncated(offset: Int64(pos)) }
                    let propsByte = input[pos]
                    pos += 1
                    needProperties = false
                    properties = propsByte
                    // A new properties byte resets the LZMA decoder.
                    let decoded = try LZMAProps.decode(propsByte)
                    lzma = LZMADecoder(lc: decoded.lc, lp: decoded.lp, pb: decoded.pb)
                } else if needProperties {
                    throw XZError.malformed(rule: "LZMA2 chunk needs properties", offset: Int64(pos))
                } else if control >= 0xA0 {
                    // State reset with the old properties (control 0xA0-0xBF):
                    // the reference calls lzma.reset() with the current
                    // options, which resets the probabilities and repeat
                    // distances but keeps lc/lp/pb. Recreate the decoder with
                    // the current properties to reset its state.
                    if let props = properties {
                        let decoded = try LZMAProps.decode(props)
                        lzma = LZMADecoder(lc: decoded.lc, lp: decoded.lp, pb: decoded.pb)
                    }
                }

                guard lzma != nil else {
                    throw XZError.malformed(rule: "LZMA2 chunk without properties", offset: Int64(pos))
                }
                // The range decoder reads this chunk's range-coded data, which
                // starts at pos and runs for compressedSize bytes.
                let chunkEnd = min(pos + Int(compressedSize), input.count)
                guard chunkEnd >= pos + Int(compressedSize) else {
                    throw XZError.truncated(offset: Int64(pos))
                }
                let chunkData = Array(input[pos..<chunkEnd])
                pos = chunkEnd
                var chunkRC = try RangeDecoder(input: chunkData)
                // Decode into the shared dictionary (output) so that matches
                // can reference data from earlier chunks in the same
                // dictionary-reset group. The LZMA decoder's probability state
                // and repeat distances persist across chunks.
                try lzma!.decode(rc: &chunkRC, output: &output, uncompressedSize: uncompressedSizeChunk)
                produced += uncompressedSizeChunk
            } else {
                // Uncompressed chunk (control 0x01 or 0x02). The control byte
                // is followed by two bytes holding (uncompressed size - 1),
                // then the verbatim data. There is no separate compressed-size
                // field: the data is copied as-is (reference
                // `lzma2_header_uncompressed`).
                if control > 0x02 {
                    throw XZError.malformed(rule: "invalid LZMA2 control byte", offset: Int64(pos - 1))
                }
                guard pos + 1 < input.count else { throw XZError.truncated(offset: Int64(pos)) }
                let size = (UInt64(input[pos]) << 8) + UInt64(input[pos + 1]) + 1
                pos += 2
                guard size <= UInt64(input.count - pos) else {
                    throw XZError.truncated(offset: Int64(pos))
                }
                output.append(contentsOf: input[pos..<pos + Int(size)])
                pos += Int(size)
                produced += size
            }
        }
    }
}

/// The lc/lp/pb properties of an LZMA stream, decoded from the properties byte.
struct LZMAProps {
    var lc: Int
    var lp: Int
    var pb: Int

    /// The maximum of lc + lp, from the reference (LZMA_LCLP_MAX).
    static let lclpMax = 4

    /// Decode the properties byte (the reference `lzma_lzma_lclppb_decode`).
    ///
    /// The byte packs pb (the high bits), then lp, then lc:
    /// `pb = byte / 45`, `lp = (byte % 45) / 9`, `lc = byte % 9`. A byte over
    /// `(4 * 5 + 4) * 9 + 8`, or one with `lc + lp > 4`, is invalid.
    static func decode(_ byte: UInt8) throws -> LZMAProps {
        if byte > (4 * 5 + 4) * 9 + 8 {
            throw XZError.malformed(rule: "LZMA properties byte out of range", offset: 0)
        }
        let pb = Int(byte) / (9 * 5)
        let rest = Int(byte) - pb * 9 * 5
        let lp = rest / 9
        let lc = rest - lp * 9
        if lc + lp > LZMAProps.lclpMax {
            throw XZError.malformed(rule: "LZMA lc + lp over the maximum", offset: 0)
        }
        return LZMAProps(lc: lc, lp: lp, pb: pb)
    }
}
