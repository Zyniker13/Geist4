import Foundation

/// The detected format of a tar header block.
///
/// Mirrors Go's `archive/tar.Format` bitmask. A block can carry more than one
/// bit: a PAX header block is both USTAR and PAX (`ustar | pax`), and the
/// reader narrows that to a single format when it merges PAX records (M2).
public struct TarFormat: OptionSet, Sendable, Equatable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// No format could be detected (bad checksum or unrecognized magic).
    public static let unknown = TarFormat([])
    /// V7 (original) tar: no magic field.
    public static let v7 = TarFormat(rawValue: 1)
    /// POSIX ustar.
    public static let ustar = TarFormat(rawValue: 2)
    /// POSIX pax (an extension of ustar).
    public static let pax = TarFormat(rawValue: 4)
    /// GNU tar.
    public static let gnu = TarFormat(rawValue: 8)
    /// STAR (a ustar variant with a `tar\0` trailer).
    public static let star = TarFormat(rawValue: 16)

    /// The format name, mirroring Go's `Format.String()`.
    ///
    /// A single bit is its bare name; multiple bits are joined with `" | "`
    /// inside parentheses; no bits is `"<unknown>"`.
    public var name: String {
        var names: [String] = []
        if contains(.v7) { names.append("V7") }
        if contains(.ustar) { names.append("USTAR") }
        if contains(.pax) { names.append("PAX") }
        if contains(.gnu) { names.append("GNU") }
        if contains(.star) { names.append("STAR") }
        if names.isEmpty { return "<unknown>" }
        if names.count == 1 { return names[0] }
        return "(" + names.joined(separator: " | ") + ")"
    }
}

/// A decoded 512-byte tar header block.
///
/// This is the output of `TarHeader.decode`. It carries the raw fields of one
/// header block and the detected format. It does not read content, does not
/// walk the archive, and does not merge PAX or GNU long-name records (that is
/// the M2 reader's job).
public struct TarHeader: Sendable, Equatable {
    /// The entry name. For ustar blocks this is the `prefix` and `name`
    /// fields joined with `/` when a prefix is present; otherwise the raw
    /// `name` field.
    public var name: String
    /// The raw `name` field (bytes 0–99), NUL-truncated.
    public var rawName: String
    /// The raw `prefix` field (bytes 345–499), NUL-truncated.
    public var prefix: String
    /// The link target (bytes 157–256), NUL-truncated.
    public var linkName: String
    /// The file mode (bytes 100–107).
    public var mode: Int64
    /// The owner user id (bytes 108–115).
    public var uid: Int64
    /// The owner group id (bytes 116–123).
    public var gid: Int64
    /// The file size in bytes (bytes 124–135).
    public var size: Int64
    /// The modification time in seconds since the epoch (bytes 136–147).
    public var modTime: Int64
    /// The type flag (byte 156).
    public var typeFlag: UInt8
    /// The owner user name (bytes 265–296).
    public var userName: String
    /// The owner group name (bytes 297–328).
    public var groupName: String
    /// The major device number (bytes 329–336).
    public var devMajor: Int64
    /// The minor device number (bytes 337–344).
    public var devMinor: Int64
    /// The detected format of this block.
    public var format: TarFormat

    /// Decode one 512-byte header block.
    ///
    /// - Parameter block: exactly 512 bytes.
    /// - Returns: the decoded header.
    /// - Throws: `TarError.malformed` if the block is not 512 bytes, its
    ///   checksum is invalid, or a numeric field does not parse.
    public static func decode(_ block: [UInt8]) throws -> TarHeader {
        guard block.count == 512 else {
            throw TarError.malformed("header block is \(block.count) bytes, want 512")
        }

        // Verify the checksum, mirroring Go's block.getFormat.
        let (unsigned, signed) = TarHeader.checksum(of: block)
        guard let stored = TarHeader.parseOctal(block[148..<156]) else {
            throw TarError.malformed("invalid checksum field")
        }
        guard stored == unsigned || stored == signed else {
            throw TarError.malformed("checksum mismatch")
        }

        // Parse the numeric fields.
        guard let mode = TarHeader.parseNumeric(block[100..<108]) else {
            throw TarError.malformed("invalid mode field")
        }
        guard let uid = TarHeader.parseNumeric(block[108..<116]) else {
            throw TarError.malformed("invalid uid field")
        }
        guard let gid = TarHeader.parseNumeric(block[116..<124]) else {
            throw TarError.malformed("invalid gid field")
        }
        guard let size = TarHeader.parseNumeric(block[124..<136]) else {
            throw TarError.malformed("invalid size field")
        }
        guard let modTime = TarHeader.parseNumeric(block[136..<148]) else {
            throw TarError.malformed("invalid modtime field")
        }

        // Parse the string fields.
        let rawName = TarHeader.parseString(block[0..<100])
        let linkName = TarHeader.parseString(block[157..<257])
        let userName = TarHeader.parseString(block[265..<297])
        let groupName = TarHeader.parseString(block[297..<329])
        guard let devMajor = TarHeader.parseNumeric(block[329..<337]) else {
            throw TarError.malformed("invalid devmajor field")
        }
        guard let devMinor = TarHeader.parseNumeric(block[337..<345]) else {
            throw TarError.malformed("invalid devminor field")
        }

        // Detect the format from the magic and version fields.
        var format = TarHeader.detectFormat(block: block)

        // Parse the format-specific fields, mirroring Go's readHeader switch.
        // `prefix` is the field joined onto the name: it is set for USTAR,
        // PAX, and STAR blocks, and for GNU blocks only in the pre-Go1.8
        // fallback (see golang.org/issues/12594 and /21005).
        var prefix = ""
        if format.contains(.ustar) || format.contains(.pax) {
            prefix = TarHeader.parseString(block[345..<500])
        } else if format.contains(.star) {
            prefix = TarHeader.parseString(block[345..<476])
        } else if format.contains(.gnu) {
            // GNU: parse atime and ctime. A field is parsed only when its
            // first byte is non-zero; if a parsed field fails, fall back to
            // the pre-Go1.8 behavior of treating the atime/ctime region as
            // the USTAR prefix field, and mark the format unknown.
            let atime = block[345..<357]
            let ctime = block[357..<369]
            let atimeOK = atime.first == 0 || TarHeader.parseNumeric(atime) != nil
            let ctimeOK = ctime.first == 0 || TarHeader.parseNumeric(ctime) != nil
            if !(atimeOK && ctimeOK) {
                let p = TarHeader.parseString(block[345..<500])
                if TarHeader.isASCII(p) {
                    prefix = p
                }
                format = .unknown
            }
        }

        // Join the prefix and name, mirroring Go's unconditional join.
        let name: String
        if !prefix.isEmpty {
            name = prefix + "/" + rawName
        } else {
            name = rawName
        }

        return TarHeader(
            name: name,
            rawName: rawName,
            prefix: prefix,
            linkName: linkName,
            mode: mode,
            uid: uid,
            gid: gid,
            size: size,
            modTime: modTime,
            typeFlag: block[156],
            userName: userName,
            groupName: groupName,
            devMajor: devMajor,
            devMinor: devMinor,
            format: format
        )
    }

    /// Compute the checksum of a header block, both signed and unsigned.
    ///
    /// Mirrors Go's `block.computeChecksum`: the checksum field itself
    /// (bytes 148–155) is treated as all spaces.
    static func checksum(of block: [UInt8]) -> (unsigned: Int64, signed: Int64) {
        var unsigned: Int64 = 0
        var signed: Int64 = 0
        for (i, c) in block.enumerated() {
            let v: UInt8 = (148...155).contains(i) ? 0x20 : c
            unsigned += Int64(v)
            signed += Int64(Int8(bitPattern: v))
        }
        return (unsigned, signed)
    }

    /// Detect the format from the magic and version fields.
    ///
    /// Mirrors Go's `block.getFormat` (after the checksum has been verified).
    static func detectFormat(block: [UInt8]) -> TarFormat {
        let magic = String(bytes: block[257..<263], encoding: .isoLatin1) ?? ""
        let version = String(bytes: block[263..<265], encoding: .isoLatin1) ?? ""
        let trailer = String(bytes: block[508..<512], encoding: .isoLatin1) ?? ""
        switch (magic, version, trailer) {
        case ("ustar\0", "00", "tar\0"):
            return .star
        case ("ustar\0", _, _):
            return [.ustar, .pax]
        case ("ustar ", " \0", _):
            return .gnu
        default:
            return .v7
        }
    }

    /// Parse a string field: the bytes up to the first NUL, or the whole
    /// field if there is no NUL. Mirrors Go's `parser.parseString`, which
    /// returns the raw bytes; the oracle then decodes them as UTF-8 with
    /// U+FFFD replacement for invalid sequences, so we do the same.
    static func parseString(_ b: ArraySlice<UInt8>) -> String {
        let end = b.firstIndex(of: 0) ?? b.endIndex
        return String(decoding: b[b.startIndex..<end], as: UTF8.self)
    }

    /// Whether a string is pure ASCII with no NUL bytes, mirroring Go's
    /// `isASCII`. Used by the GNU prefix fallback to decide whether the
    /// atime/ctime region looks like a USTAR prefix field.
    static func isASCII(_ s: String) -> Bool {
        for u in s.unicodeScalars {
            if u.value >= 0x80 || u.value == 0x00 {
                return false
            }
        }
        return true
    }

    /// Parse an octal field: trim spaces and NULs, then parse as base 8.
    ///
    /// Mirrors Go's `parser.parseOctal`. Returns `nil` if the field is not a
    /// valid octal number.
    static func parseOctal(_ b: ArraySlice<UInt8>) -> Int64? {
        // Trim leading and trailing spaces and NULs.
        var lo = b.startIndex
        var hi = b.endIndex
        while lo < hi, b[lo] == 0x20 || b[lo] == 0x00 { lo += 1 }
        while hi > lo, b[hi - 1] == 0x20 || b[hi - 1] == 0x00 { hi -= 1 }
        if lo >= hi { return 0 }
        let s = String(bytes: b[lo..<hi], encoding: .isoLatin1) ?? ""
        guard let x = UInt64(s, radix: 8) else { return nil }
        return Int64(x)
    }

    /// Parse a numeric field: base-256 if the high bit of the first byte is
    /// set, otherwise octal. Mirrors Go's `parser.parseNumeric`.
    ///
    /// Returns `nil` on overflow or an invalid octal field.
    static func parseNumeric(_ b: ArraySlice<UInt8>) -> Int64? {
        guard let first = b.first else { return 0 }
        if first & 0x80 != 0 {
            // Base-256 (binary) encoding.
            let inv: UInt8 = (first & 0x40 != 0) ? 0xff : 0x00
            var x: UInt64 = 0
            for (i, c) in b.enumerated() {
                var cc = c ^ inv
                if i == 0 { cc &= 0x7f }
                // Overflow check before the shift, mirroring Go: if the high
                // byte of x is already non-zero, shifting in another byte
                // would push it out.
                if (x >> 56) > 0 { return nil }
                x = (x << 8) | UInt64(cc)
            }
            if (x >> 63) > 0 { return nil }
            if inv == 0xff {
                return Int64(bitPattern: ~UInt64(x))
            }
            return Int64(bitPattern: x)
        }
        return parseOctal(b)
    }

}
