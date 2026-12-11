import Foundation

/// Errors thrown by the tar reader.
///
/// A malformed archive is always an error, never a crash or a hang.
public enum TarError: Error, Equatable, Sendable {
    /// The archive is malformed in a way the reader can detect.
    case malformed(String)
}

/// Reads tar archives.
///
/// The reader is a stateful block-walker that mirrors Go's `archive/tar`
/// `Reader.Next()` dispatch, `readHeader`, `handleRegularFile`, `readSpecialFile`,
/// `mergePAX`, and the format-narrowing logic. It reads ustar, v7, and GNU
/// archives (with GNU long-name `L` and long-link `K` records), then pax
/// extended (`x`) and global (`g`) headers with every standard keyword, hard
/// links, content padding, and the end of the archive.
public struct TarReader: Sendable {
    /// The archive bytes.
    private var data: [UInt8]
    /// The current byte offset into `data`.
    private var offset: Int
    /// The raw format being narrowed, mirroring Go's `next()` start
    /// (`FormatUSTAR | FormatPAX | FormatGNU`).
    private var format: TarFormat
    /// The PAX records from the most recent `x` header, applied to the next
    /// entry.
    private var paxHdrs: [String: String]?
    /// The GNU long name from the most recent `L` record.
    private var gnuLongName: String
    /// The GNU long link name from the most recent `K` record.
    private var gnuLongLink: String

    public init() {
        data = []
        offset = 0
        format = [.ustar, .pax, .gnu]
        paxHdrs = nil
        gnuLongName = ""
        gnuLongLink = ""
    }

    /// Read the whole archive and return its entries in order.
    ///
    /// - Parameter data: the archive bytes.
    /// - Returns: the entries, in archive order.
    /// - Throws: `TarError.malformed` when the archive is malformed.
    public func read(_ data: [UInt8]) throws -> [TarEntry] {
        var reader = TarReader()
        reader.data = data
        reader.offset = 0
        reader.format = [.ustar, .pax, .gnu]
        reader.gnuLongName = ""
        reader.gnuLongLink = ""
        var entries: [TarEntry] = []
        while let entry = try reader.next() {
            entries.append(entry)
        }
        return entries
    }

    /// Read the next entry, or `nil` at the end of the archive.
    ///
    /// Mirrors Go's `Reader.next()`: it walks one or more header blocks until
    /// it finds a normal file, applying PAX and GNU long-name records to that
    /// file.
    private mutating func next() throws -> TarEntry? {
        while true {
            // Read the next header block.
            guard offset + 512 <= data.count else {
                // Fewer than 512 bytes remain: a truncated header is an error,
                // except at the very end where a missing zero block is accepted.
                if offset == data.count {
                    return nil
                }
                throw TarError.malformed("truncated header block")
            }
            let block = Array(data[offset..<offset + 512])
            offset += 512

            // Two blocks of zero bytes mark the end of the archive.
            if isZeroBlock(block) {
                // A second zero block, or the end of input, ends the archive.
                if offset >= data.count {
                    return nil
                }
                let nextBlock = Array(data[offset..<offset + 512])
                offset += 512
                if isZeroBlock(nextBlock) {
                    return nil
                }
                // A zero block followed by non-zero data is an error.
                throw TarError.malformed("zero block followed by non-zero data")
            }

            // Verify the header matches a known format.
            let header: TarHeader
            do {
                header = try TarHeader.decode(block)
            } catch {
                throw TarError.malformed("invalid tar header")
            }

            // Narrow the format to this header's format.
            format = format.intersection(header.format)

            // Check for PAX/GNU special headers and files.
            switch header.typeFlag {
            case 0x78, 0x67: // 'x' extended, 'g' global
                format = format.intersection(.pax)
                let pax = try parsePAX(block: block)
                if header.typeFlag == 0x67 {
                    // A global header is returned as an entry. Go's `Next()`
                    // returns a stripped `Header` carrying only the name,
                    // typeflag, PAX records, and format; every other field is
                    // the zero value. We still run `mergePAX` so a malformed
                    // record is an error, but we discard its field values.
                    _ = try mergePAX(
                        name: header.name,
                        linkName: header.linkName,
                        mode: header.mode,
                        uid: header.uid,
                        gid: header.gid,
                        modTimeSec: header.modTime,
                        modTimeNan: nil,
                        typeFlag: header.typeFlag,
                        size: header.size,
                        devMajor: header.devMajor,
                        devMinor: header.devMinor,
                        format: format,
                        paxRecords: pax
                    )
                    // Go's `mergePAX` sets the name from the `path` record
                    // only when it is non-empty; otherwise the header's own
                    // name stands.
                    let gname: String
                    if let p = pax["path"], !p.isEmpty {
                        gname = p
                    } else {
                        gname = header.name
                    }
                    let entry = TarEntry(
                        name: gname,
                        typeFlag: header.typeFlag,
                        format: format,
                        paxRecords: pax
                    )
                    // A global header is an entry. Go's `Next()` parses the
                    // global records into a call-local map, merges them into
                    // the stripped header, and discards them: they never reach
                    // a later entry. Reset the per-entry state so the next
                    // entry starts fresh, as Go's `Next()` re-initializes its
                    // locals each call.
                    paxHdrs = nil
                    gnuLongName = ""
                    gnuLongLink = ""
                    format = [.ustar, .pax, .gnu]
                    return entry
                }
                // An extended header carrying GNU.sparse.* keys marks the next
                // file as sparse (M3).
                for k in pax.keys where k.hasPrefix("GNU.sparse.") {
                    throw TarError.malformed("sparse files are not supported yet")
                }
                paxHdrs = pax
                continue // A meta header affecting the next header.

            case 0x4C, 0x4B: // 'L' long name, 'K' long link
                format = format.intersection(.gnu)
                let body = try readSpecialFile(size: header.size)
                let s = TarHeader.parseString(body[...])
                if header.typeFlag == 0x4C {
                    gnuLongName = s
                } else {
                    gnuLongLink = s
                }
                continue // A meta header affecting the next header.

            case 0x53: // 'S' GNU sparse file — M3.
                throw TarError.malformed("sparse files are not supported yet")

            default:
                // A normal file.
                var name = header.name
                var linkName = header.linkName
                var mode = header.mode
                var uid = header.uid
                var gid = header.gid
                var modTimeSec = header.modTime
                var modTimeNan: Int64?
                var size = header.size
                var typeFlag = header.typeFlag

                // Merge the PAX extended records into the fields. Global
                // records are discarded by Go after the `g` header, so only
                // the extended header's map applies here, and it is also what
                // the `paxRecords` field records.
                if let rec = paxHdrs {
                    let m = try mergePAX(
                        name: name,
                        linkName: linkName,
                        mode: mode,
                        uid: uid,
                        gid: gid,
                        modTimeSec: modTimeSec,
                        modTimeNan: modTimeNan,
                        typeFlag: typeFlag,
                        size: size,
                        devMajor: header.devMajor,
                        devMinor: header.devMinor,
                        format: format,
                        paxRecords: rec
                    )
                    name = m.name
                    linkName = m.linkName
                    mode = m.mode
                    uid = m.uid
                    gid = m.gid
                    modTimeSec = m.modTimeSec
                    modTimeNan = m.modTimeNan
                    size = m.size
                }

                // Apply the GNU long name and long link.
                if !gnuLongName.isEmpty {
                    name = gnuLongName
                }
                if !gnuLongLink.isEmpty {
                    linkName = gnuLongLink
                }

                // A legacy directory uses a trailing slash with typeflag '\0'.
                if typeFlag == 0x00 {
                    if name.hasSuffix("/") {
                        typeFlag = 0x35 // '5' directory
                    } else {
                        typeFlag = 0x30 // '0' regular
                    }
                }

                // Set the final guess at the format.
                if format.contains(.ustar) && format.contains(.pax) {
                    format = format.intersection(.ustar)
                }

                // Read the content for regular files.
                let content: [UInt8]
                if isHeaderOnlyType(typeFlag) {
                    content = []
                } else {
                    content = try readContent(size: size)
                }

                let entry = TarEntry(
                    name: name,
                    linkName: linkName,
                    mode: mode,
                    uid: uid,
                    gid: gid,
                    modTimeSec: modTimeSec,
                    modTimeNan: modTimeNan,
                    typeFlag: typeFlag,
                    size: size,
                    devMajor: header.devMajor,
                    devMinor: header.devMinor,
                    format: format,
                    paxRecords: paxHdrs,
                    content: content
                )

                // Reset the per-entry meta state.
                paxHdrs = nil
                gnuLongName = ""
                gnuLongLink = ""
                format = [.ustar, .pax, .gnu]

                return entry
            }
        }
    }

    /// Read the content of a regular file and pad it to a block boundary.
    ///
    /// Mirrors Go's `handleRegularFile` plus the content read: the content is
    /// `size` bytes, followed by `blockPadding(size)` zero bytes.
    private mutating func readContent(size: Int64) throws -> [UInt8] {
        if size < 0 {
            throw TarError.malformed("negative file size")
        }
        let nb = Int(size)
        let pad = blockPadding(Int64(nb))
        let total = nb + Int(pad)
        guard offset + total <= data.count else {
            throw TarError.malformed("truncated file content")
        }
        let content = Array(data[offset..<offset + nb])
        offset += total
        return content
    }

    /// Read the body of a special file (a PAX `x`/`g` header or a GNU `L`/`K`
    /// record) and pad it to a block boundary.
    ///
    /// Mirrors Go's `readSpecialFile`: the body is at most `maxSpecialFileSize`
    /// bytes, followed by padding.
    private mutating func readSpecialFile(size: Int64) throws -> [UInt8] {
        if size < 0 || size > Int64(maxSpecialFileSize) {
            throw TarError.malformed("special file too large")
        }
        let nb = Int(size)
        let pad = blockPadding(size)
        let total = nb + Int(pad)
        guard offset + total <= data.count else {
            throw TarError.malformed("truncated special file")
        }
        let body = Array(data[offset..<offset + nb])
        offset += total
        return body
    }

    /// Parse the PAX records from a PAX header block.
    ///
    /// Mirrors Go's `parsePAX`: it reads the special file body and parses each
    /// PAX record of the form `<len> <key>=<value>\n`, where `<len>` is the
    /// total byte length of the record including the length prefix, the space,
    /// and the trailing newline.
    private mutating func parsePAX(block: [UInt8]) throws -> [String: String] {
        guard let size = TarHeader.parseNumeric(block[124..<136]) else {
            throw TarError.malformed("invalid PAX header size")
        }
        let body = try readSpecialFile(size: size)
        var records: [String: String] = [:]
        var pos = 0
        while pos < body.count {
            // Parse the length prefix (decimal digits up to the first space).
            var lenStrEnd = pos
            while lenStrEnd < body.count && body[lenStrEnd] != 0x20 {
                guard body[lenStrEnd] >= 0x30 && body[lenStrEnd] <= 0x39 else {
                    throw TarError.malformed("invalid PAX record length")
                }
                lenStrEnd += 1
            }
            guard lenStrEnd < body.count else {
                throw TarError.malformed("invalid PAX record: no space")
            }
            let lenStr = String(bytes: body[pos..<lenStrEnd], encoding: .isoLatin1) ?? ""
            guard let totalLen = Int64(lenStr), totalLen >= 5 else {
                throw TarError.malformed("invalid PAX record length")
            }
            // The record is `totalLen` bytes starting at `pos`.
            let recordEnd = pos + Int(totalLen)
            guard recordEnd <= body.count else {
                throw TarError.malformed("PAX record extends past body")
            }
            // The record is `<len> <key>=<value>\n`.
            // `rest` starts after the space.
            let restStart = lenStrEnd + 1
            // The record body (key=value) is `totalLen - lenStr.count - 1` bytes
            // minus the trailing newline.
            let recLen = Int(totalLen) - lenStr.count - 1
            guard recLen >= 2 else {
                throw TarError.malformed("invalid PAX record: too short")
            }
            // The last byte of the record must be a newline.
            let nlIdx = recordEnd - 1
            guard body[nlIdx] == 0x0A else {
                throw TarError.malformed("invalid PAX record: missing newline")
            }
            // The key=value part is from restStart to nlIdx (exclusive).
            let kvEnd = nlIdx
            guard let eq = body[restStart..<kvEnd].firstIndex(of: 0x3D) else {
                throw TarError.malformed("invalid PAX record: no equals")
            }
            // The key and value are byte-preserving substrings; the oracle
            // decodes them as UTF-8 with U+FFFD replacement, so we do the same.
            let key = String(decoding: body[restStart..<eq], as: UTF8.self)
            let value = String(decoding: body[body.index(after: eq)..<kvEnd], as: UTF8.self)
            guard validPAXRecord(key: key, value: value) else {
                throw TarError.malformed("invalid PAX record")
            }
            records[key] = value
            pos = recordEnd
        }
        return records
    }
}
