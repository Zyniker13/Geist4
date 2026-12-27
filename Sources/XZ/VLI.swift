import Foundation

/// Variable-length integers (VLIs), as the .xz file format defines them
/// (spec section 2.1.1.5).
///
/// A VLI is a little-endian sequence of bytes whose high bit says whether
/// another byte follows: the low seven bits of each byte carry the value, the
/// most significant byte of the last byte has its high bit clear. A VLI is at
/// most nine bytes and its value is at most `vliMax` (`UInt64.max / 2`). The
/// encoding must be the most compact form: a multi-byte VLI may not have a
/// leading zero byte, and a one-byte VLI may not be zero-padded.
///
/// `XZError` carries the byte offset of a fault.
public enum VLI {
    /// The largest value a VLI can hold (`UInt64.max / 2`), spec 2.1.1.5.
    public static let max: UInt64 = UInt64.max / 2

    /// The most bytes a VLI can occupy, spec 2.1.1.5.
    public static let maxBytes = 9

    /// Decode a VLI from `data` starting at `offset`.
    ///
    /// - Returns: the decoded value and the offset just past it.
    /// - Throws: `XZError` when the input is truncated, the VLI is longer
    ///   than nine bytes, a multi-byte VLI has a leading zero byte, or the
    ///   value exceeds `max`.
    public static func decode(_ data: [UInt8], offset: Int) throws -> (value: UInt64, next: Int) {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        var pos = offset
        var bytes = 0
        while true {
            guard pos < data.count else {
                throw XZError.truncated(offset: Int64(pos))
            }
            let byte = data[pos]
            pos += 1
            bytes += 1
            if bytes > maxBytes {
                throw XZError.malformed(rule: "VLI longer than nine bytes", offset: Int64(offset))
            }
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 {
                // Last byte. The encoding must be the most compact form: a
                // multi-byte VLI whose most significant seven-bit group is
                // zero is not compact (spec 2.1.1.5).
                if bytes > 1 && (byte & 0x7F) == 0 {
                    throw XZError.malformed(rule: "VLI is not the most compact form", offset: Int64(offset))
                }
                if value > max {
                    throw XZError.malformed(rule: "VLI value overflows", offset: Int64(offset))
                }
                return (value, pos)
            }
            shift += 7
        }
    }

    /// Encode `value` as a VLI.
    ///
    /// - Throws: `XZError` when the value exceeds `max`.
    public static func encode(_ value: UInt64) throws -> [UInt8] {
        if value > max {
            throw XZError.malformed(rule: "VLI value overflows", offset: 0)
        }
        var out: [UInt8] = []
        var v = value
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }
}
