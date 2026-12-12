import Foundation

/// A streaming tar reader.
///
/// `TarStreamReader` reads a tar archive from a `TarSource` in chunks of any
/// size and yields one `TarEntry` at a time. It holds at most one 512-byte
/// block plus the current content piece in memory, so it never holds a whole
/// entry at once. It produces exactly the same entries as the one-shot
/// `TarReader.read(_:)` for the same archive, and it enforces `TarLimits` so
/// a hostile archive is an error, never a crash or a hang.
public struct TarStreamReader: Sendable {
    var source: BufferedSource
    var format: TarFormat
    private var paxHdrs: [String: String]?
    private var gnuLongName: String
    private var gnuLongLink: String
    let limits: TarLimits
    private var entryCount: Int64
    private var totalSize: Int64
    // The most recent header block, retained so the old-GNU sparse path can
    // parse its sparse array without random access (the one-shot re-reads it
    // via `offset - 512`).
    var lastHeaderBlock: [UInt8]
    // Content state for the current entry, used by `readContentPiece`.
    // These are `internal` (not `private`) because `setupContentState` in
    // `TarStreamReaderContent.swift` writes them from a different file.
    var contentSize: Int64
    var contentRead: Int64
    var contentPaddingSkipped: Bool
    var isHeaderOnly: Bool
    var isSparse: Bool
    var sparseEntries: [SparseEntry]?
    var logicalSize: Int64?
    var pax10DataOffset: Int?
    var isPax10Sparse: Bool
    var currentName: String

    /// - Parameters:
    ///   - source: the archive bytes, delivered in chunks of any size.
    ///   - limits: the limits to enforce; defaults to unlimited.
    public init(source: some TarSource, limits: TarLimits = TarLimits()) {
        self.source = BufferedSource(source: source)
        self.format = [.ustar, .pax, .gnu]
        self.paxHdrs = nil
        self.gnuLongName = ""
        self.gnuLongLink = ""
        self.limits = limits
        self.entryCount = 0
        self.totalSize = 0
        self.lastHeaderBlock = []
        self.contentSize = 0
        self.contentRead = 0
        self.contentPaddingSkipped = false
        self.isHeaderOnly = false
        self.isSparse = false
        self.sparseEntries = nil
        self.logicalSize = nil
        self.pax10DataOffset = nil
        self.isPax10Sparse = false
        self.currentName = ""
    }

    /// The number of input bytes pulled from the source so far.
    public var inputBytesUsed: Int64 { source.bytesUsed }

    /// Read and return the next entry, or `nil` at the end of the archive.
    ///
    /// This is a line-for-line mirror of the one-shot `TarReader.next()`: the
    /// only difference is that blocks and content are pulled from the
    /// `BufferedSource` instead of read out of a `[UInt8]` slice.
    public mutating func next() throws -> TarEntry? {
        while true {
            // Read the next 512-byte header block.
            guard let block = try source.takeExactly(512) else {
                // The source ran out before a full block. Distinguish a clean
                // end of input (no bytes left) from a truncated tail (some
                // bytes left), exactly as the one-shot does.
                if try source.hasMore() {
                    throw TarError.malformed("truncated header block")
                }
                return nil
            }

            if isZeroBlock(block) {
                // A zero block. Read the next block to decide between the end
                // of the archive (a second zero block) and an error.
                guard let nextBlock = try source.takeExactly(512) else {
                    if try source.hasMore() {
                        throw TarError.malformed("truncated header block")
                    }
                    return nil
                }
                if isZeroBlock(nextBlock) {
                    return nil
                }
                throw TarError.malformed("zero block followed by non-zero data")
            }

            let header: TarHeader
            do {
                header = try TarHeader.decode(block)
            } catch {
                throw TarError.malformed("invalid tar header")
            }
            // Retain the header block for the old-GNU sparse path.
            lastHeaderBlock = block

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
                    // A global header is an entry. Reset the per-entry state
                    // so the next entry starts fresh, as Go's `Next()`
                    // re-initializes its locals each call.
                    paxHdrs = nil
                    gnuLongName = ""
                    gnuLongLink = ""
                    format = [.ustar, .pax, .gnu]
                    return entry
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

            // GNU sparse files (type 'S') are handled in the default branch
            // after mergePAX, so no special case here.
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

                // Determine the logical and physical content sizes without
                // reading the content. Mirrors the one-shot `buildContent` but
                // stops before the content read.
                let (logicalSize, _, sparseName) = try setupContentState(
                    header: header,
                    name: name,
                    typeFlag: typeFlag,
                    size: size,
                    paxRecords: paxHdrs
                )
                size = logicalSize
                name = sparseName
                currentName = name

                // Enforce the limits. Each throws a distinct message so a
                // hostile archive is an error, never a crash or a hang.
                try enforceLimits(name: name, size: size)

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
                    content: TarContent(inline: [])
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

    /// Read a special file (PAX record body, GNU long name/link) of `size`
    /// bytes from the source.
    ///
    /// Mirrors the one-shot `readSpecialFile(size:)`: the same guards and
    /// error messages, but the bytes are pulled from the `BufferedSource`.
    mutating func readSpecialFile(size: Int64) throws -> [UInt8] {
        guard size >= 0 else {
            throw TarError.malformed("negative file size")
        }
        guard size <= maxSpecialFileSize else {
            throw TarError.malformed("special file too large")
        }
        let nb = Int(size)
        let pad = blockPadding(Int64(nb))
        let total = nb + Int(pad)
        guard total >= 0 else {
            throw TarError.malformed("negative file size")
        }
        guard let body = try source.takeExactly(total) else {
            throw TarError.malformed("truncated special file")
        }
        return Array(body[0..<nb])
    }

    /// Enforce the configured limits for one entry.
    ///
    /// Each limit throws a distinct `TarError.malformed` message so a hostile
    /// archive is an error, never a crash or a hang.
    private mutating func enforceLimits(name: String, size: Int64) throws {
        entryCount += 1
        if entryCount > limits.maxEntryCount {
            throw TarError.malformed("entry count limit exceeded")
        }
        let nameLen = Int64(name.utf8.count)
        if nameLen > limits.maxNameLength {
            throw TarError.malformed("name length limit exceeded")
        }
        totalSize += size
        if totalSize > limits.maxTotalSize {
            throw TarError.malformed("total size limit exceeded")
        }
    }
}
