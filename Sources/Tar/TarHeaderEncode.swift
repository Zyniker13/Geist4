import Foundation

// MARK: - TarHeader encoding

extension TarHeader {
    /// Encode this header into a 512-byte block in the given format.
    ///
    /// This is the inverse of `decode`: the `rawName`, `prefix`, and other
    /// fields are written verbatim, and the magic/version bytes are set for
    /// the target format. The writer is responsible for resolving the name
    /// into `rawName` and `prefix` (splitting for ustar, full name for pax
    /// and gnu) before calling this.
    ///
    /// - Parameter format: the target format (`.ustar`, `.pax`, or `.gnu`).
    /// - Returns: a 512-byte block with a valid checksum.
    /// - Throws: `TarError.malformed` if a numeric field cannot be
    ///   represented in the target format, or a string field is too long.
    public func encode(format: TarFormat) throws -> [UInt8] {
        var block = [UInt8](repeating: 0, count: 512)

        // Name field (0-99).
        try Self.writeStringField(rawName, at: 0, length: 100, into: &block)
        // Mode (100-107).
        try Self.writeNumericField(mode, at: 100, length: 8, format: format, into: &block)
        // UID (108-115).
        try Self.writeNumericField(uid, at: 108, length: 8, format: format, into: &block)
        // GID (116-123).
        try Self.writeNumericField(gid, at: 116, length: 8, format: format, into: &block)
        // Size (124-135).
        try Self.writeNumericField(size, at: 124, length: 12, format: format, into: &block)
        // Modification time (136-147).
        try Self.writeNumericField(modTime, at: 136, length: 12, format: format, into: &block)
        // Type flag (156).
        block[156] = typeFlag
        // Link name (157-256).
        try Self.writeStringField(linkName, at: 157, length: 100, into: &block)
        // Magic and version (257-264).
        switch format {
        case let f where f.contains(.ustar) || f.contains(.pax):
            // "ustar\0" + "00" (the "00" version is the POSIX default).
            Self.writeBytes(Array("ustar\0".utf8), at: 257, into: &block)
            Self.writeBytes(Array("00".utf8), at: 263, into: &block)
        case let f where f.contains(.gnu):
            // "ustar " + " \0" (the GNU magic).
            Self.writeBytes(Array("ustar ".utf8), at: 257, into: &block)
            Self.writeBytes(Array(" \0".utf8), at: 263, into: &block)
        default:
            throw TarError.malformed("cannot encode header in format \(format)")
        }
        // User name (265-296).
        try Self.writeStringField(userName, at: 265, length: 32, into: &block)
        // Group name (297-328).
        try Self.writeStringField(groupName, at: 297, length: 32, into: &block)
        // Device major (329-336).
        try Self.writeNumericField(devMajor, at: 329, length: 8, format: format, into: &block)
        // Device minor (337-344).
        try Self.writeNumericField(devMinor, at: 337, length: 8, format: format, into: &block)
        // Prefix (345-499), only for ustar and pax.
        if format.contains(.ustar) || format.contains(.pax) {
            try Self.writeStringField(prefix, at: 345, length: 155, into: &block)
        }

        // Checksum (148-155): sum the block with the checksum field as
        // spaces, then write the sum as an octal field.
        let (unsigned, _) = Self.checksum(of: block)
        try Self.writeNumericField(unsigned, at: 148, length: 8, format: .v7, into: &block)
        return block
    }

    /// Write a string field: the UTF-8 bytes of the string, NUL-padded to
    /// `length`. Throws if the string is too long or contains a NUL.
    internal static func writeStringField(_ s: String, at offset: Int, length: Int,
                                          into block: inout [UInt8]) throws {
        let bytes = Array(s.utf8)
        guard bytes.count <= length else {
            throw TarError.malformed("string field too long: \(bytes.count) > \(length)")
        }
        guard !s.contains("\0") else {
            throw TarError.malformed("string field contains NUL")
        }
        for (i, b) in bytes.enumerated() {
            block[offset + i] = b
        }
        // The rest is already zero (NUL padding).
    }

    /// Write a numeric field in the format's encoding.
    ///
    /// For `.v7`, `.ustar`, and `.pax` the field is octal (space-padded).
    /// For `.gnu` the field is octal when it fits, otherwise base-256.
    internal static func writeNumericField(_ value: Int64, at offset: Int, length: Int,
                                           format: TarFormat,
                                           into block: inout [UInt8]) throws {
        if format.contains(.gnu) {
            // GNU: octal if it is non-negative and fits, else base-256.
            guard value >= 0 else {
                try writeBase256(value, at: offset, length: length, into: &block)
                return
            }
            let octal = String(value, radix: 8)
            if octal.count < length {
                for (i, b) in octal.utf8.enumerated() {
                    block[offset + i] = b
                }
                block[offset + octal.count] = 0x20
                return
            }
            try writeBase256(value, at: offset, length: length, into: &block)
            return
        }
        // POSIX: octal, space-padded, NUL-terminated.
        guard value >= 0 else {
            throw TarError.malformed("negative numeric field: \(value)")
        }
        let octal = String(value, radix: 8)
        guard octal.count < length else {
            throw TarError.malformed("numeric field too large for octal: \(value)")
        }
        for (i, b) in octal.utf8.enumerated() {
            block[offset + i] = b
        }
        block[offset + octal.count] = 0x20
        // The rest is already zero.
    }

    /// Write a run of bytes at an offset.
    internal static func writeBytes(_ bytes: [UInt8], at offset: Int,
                                    into block: inout [UInt8]) {
        for (i, b) in bytes.enumerated() {
            block[offset + i] = b
        }
    }

    /// Write a numeric field in base-256 (GNU binary) encoding.
    ///
    /// Mirrors the inverse of `parseNumeric`: the high bit of the first byte
    /// is set, and the remaining bytes are the big-endian two's-complement
    /// value. Negative values are sign-extended to fill the field width,
    /// matching Go's arithmetic right shift on `int64`.
    internal static func writeBase256(_ value: Int64, at offset: Int, length: Int,
                                      into block: inout [UInt8]) throws {
        for i in 0..<length {
            let shift = 8 * (length - 1 - i)
            if shift >= 64 {
                block[offset + i] = value < 0 ? 0xFF : 0x00
            } else {
                block[offset + i] = UInt8(truncatingIfNeeded: value >> shift)
            }
        }
        // Set the high bit of the first byte to mark base-256.
        block[offset] |= 0x80
    }
}
