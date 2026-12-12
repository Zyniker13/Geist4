import Foundation

/// A one-shot tar writer.
///
/// `TarWriter` encodes a `TarArchive` into the bytes of a tar archive in the
/// requested format (`.ustar`, `.pax`, or `.gnu`). It is the inverse of the
/// reader: reading what it writes gives back the same entries.
///
/// The writer matches Python's `tarfile` byte-for-byte for the special cases:
/// long names, long link names, non-ASCII names, large or negative numbers,
/// and fractional times. In pax format these are carried by `././@PaxHeader`
/// records; in gnu format long names and link names are carried by
/// `././@LongLink` records and large or negative numbers by base-256 fields.
public struct TarWriter: Sendable {
    /// The archive format to write.
    public var format: TarFormat

    public init(format: TarFormat) {
        self.format = format
    }

    /// Encode the archive into the bytes of a tar archive.
    ///
    /// - Throws: `TarError.malformed` when an entry cannot be represented in
    ///   the requested format (for example, a name too long for ustar).
    public func encode(_ archive: TarArchive) throws -> [UInt8] {
        var out = [UInt8]()
        for entry in archive.entries {
            out.append(contentsOf: try encodeEntry(entry))
        }
        // The archive ends with two zero blocks.
        out.append(contentsOf: [UInt8](repeating: 0, count: 1024))
        return out
    }

    // MARK: - Entry encoding

    /// Encode a single entry (extension headers, main header, content, padding).
    private func encodeEntry(_ entry: TarEntry) throws -> [UInt8] {
        var out = [UInt8]()
        try appendEntryHeader(entry, into: &out)
        appendContent(entry, into: &out)
        return out
    }

    /// Write the extension headers and main header for an entry (no content).
    ///
    /// Internal so `TarStreamWriter` reuses the exact same header bytes as the
    /// one-shot writer, guaranteeing the two produce identical output for the
    /// same entries.
    internal func appendEntryHeader(_ entry: TarEntry, into out: inout [UInt8]) throws {
        let nameBytes = Array(entry.name.utf8)
        let linkBytes = Array(entry.linkName.utf8)

        switch format {
        case .pax:
            try appendPaxEntry(entry, nameBytes: nameBytes, linkBytes: linkBytes, into: &out)
        case .gnu:
            try appendGnuEntry(entry, nameBytes: nameBytes, linkBytes: linkBytes, into: &out)
        default:
            // .ustar (and the bare .v7/.unknown that fall through here).
            try appendUstarEntry(entry, nameBytes: nameBytes, linkBytes: linkBytes, into: &out)
        }
    }

    // MARK: - ustar

    private func appendUstarEntry(
        _ entry: TarEntry,
        nameBytes: [UInt8],
        linkBytes: [UInt8],
        into out: inout [UInt8]
    ) throws {
        // ustar cannot carry long names, long links, or large or negative
        // numbers. Non-ASCII names are written raw into the 100-byte field
        // (matching tarfile), and fractional mtime is truncated to whole
        // seconds. Reject anything it cannot represent.
        guard nameBytes.count <= 100 else {
            throw TarError.malformed("name does not fit ustar: \(entry.name)")
        }
        guard linkBytes.count <= 100 else {
            throw TarError.malformed("link name does not fit ustar: \(entry.linkName)")
        }
        guard entry.uid >= 0, entry.uid < 1 << 23,
              entry.gid >= 0, entry.gid < 1 << 23 else {
            throw TarError.malformed("uid/gid does not fit ustar")
        }
        guard entry.size >= 0, entry.size < 1 << 35,
              entry.modTimeSec >= 0, entry.modTimeSec < 1 << 35 else {
            throw TarError.malformed("size/mtime does not fit ustar")
        }

        let header = makeHeader(
            name: entry.name,
            mode: entry.mode,
            uid: entry.uid,
            gid: entry.gid,
            size: entry.size,
            modTime: entry.modTimeSec,
            typeFlag: entry.typeFlag,
            linkName: entry.linkName,
            devMajor: entry.devMajor ?? 0,
            devMinor: entry.devMinor ?? 0,
            format: .ustar
        )
        out.append(contentsOf: try header.encode(format: .ustar))
    }

    // MARK: - pax

    private func appendPaxEntry(
        _ entry: TarEntry,
        nameBytes: [UInt8],
        linkBytes: [UInt8],
        into out: inout [UInt8]
    ) throws {
        // Collect the pax records for the fields that do not fit the base
        // header. The main header keeps a sanitized, truncated copy.
        var records: [(String, String)] = []

        // Name: a pax `path` record when it is long, non-ASCII, or has a NUL.
        if nameBytes.count > 100 || !isASCIIBytes(nameBytes) {
            records.append(("path", entry.name))
        }
        // Link name: a pax `linkpath` record when long, non-ASCII, or NUL.
        if !entry.linkName.isEmpty && (linkBytes.count > 100 || !isASCIIBytes(linkBytes)) {
            records.append(("linkpath", entry.linkName))
        }
        // Numbers: a pax record when the value does not fit the octal field.
        if entry.uid < 0 || entry.uid >= 1 << 23 {
            records.append(("uid", String(entry.uid)))
        }
        if entry.gid < 0 || entry.gid >= 1 << 23 {
            records.append(("gid", String(entry.gid)))
        }
        if entry.size < 0 || entry.size >= 1 << 35 {
            records.append(("size", String(entry.size)))
        }
        if entry.modTimeSec < 0 || entry.modTimeSec >= 1 << 35 || entry.modTimeNan != nil {
            records.append(("mtime", paxTime(entry.modTimeSec, entry.modTimeNan)))
        }

        if !records.isEmpty {
            out.append(contentsOf: try encodePaxHeader(records: records))
        }

        // The main header carries the sanitized, truncated fields.
        var header = makeHeader(
            name: sanitizedPax(nameBytes),
            mode: entry.mode,
            uid: entry.uid,
            gid: entry.gid,
            size: entry.size,
            modTime: entry.modTimeSec,
            typeFlag: entry.typeFlag,
            linkName: sanitizedPax(linkBytes),
            devMajor: entry.devMajor ?? 0,
            devMinor: entry.devMinor ?? 0,
            format: .pax
        )
        // Fields carried by pax records are zeroed in the main header.
        if records.contains(where: { $0.0 == "uid" }) { header.uid = 0 }
        if records.contains(where: { $0.0 == "gid" }) { header.gid = 0 }
        if records.contains(where: { $0.0 == "size" }) { header.size = 0 }
        if records.contains(where: { $0.0 == "mtime" }) { header.modTime = 0 }
        out.append(contentsOf: try header.encode(format: .pax))
    }

    // MARK: - gnu

    private func appendGnuEntry(
        _ entry: TarEntry,
        nameBytes: [UInt8],
        linkBytes: [UInt8],
        into out: inout [UInt8]
    ) throws {
        // GNU long-name record (type L) when the name is longer than 100 bytes.
        if nameBytes.count > 100 {
            out.append(contentsOf: try encodeGnuLongLink(name: nameBytes, type: 0x4c))
        }
        // GNU long-link record (type K) when the link name is longer than 100.
        if linkBytes.count > 100 {
            out.append(contentsOf: try encodeGnuLongLink(name: linkBytes, type: 0x4b))
        }

        // gnu writes non-ASCII names raw into the name field (no extension).
        // Large or negative numbers use base-256, which `encode` handles.
        let name = String(decoding: nameBytes.prefix(100), as: UTF8.self)
        let link = String(decoding: linkBytes.prefix(100), as: UTF8.self)
        let header = makeHeader(
            name: name,
            mode: entry.mode,
            uid: entry.uid,
            gid: entry.gid,
            size: entry.size,
            modTime: entry.modTimeSec,
            typeFlag: entry.typeFlag,
            linkName: link,
            devMajor: entry.devMajor ?? 0,
            devMinor: entry.devMinor ?? 0,
            format: .gnu
        )
        out.append(contentsOf: try header.encode(format: .gnu))
    }

    // MARK: - Extension headers

    /// Encode a pax `././@PaxHeader` extension header (type `x`).
    private func encodePaxHeader(records: [(String, String)]) throws -> [UInt8] {
        var body = [UInt8]()
        for (key, value) in records {
            let record = "\(key)=\(value)\n"
            let recordBytes = Array(record.utf8)
            // The record length counts the whole record: the decimal length
            // prefix, the space, and the record body (including its newline).
            // Solve total = digits(total) + 1 + body by fix-point iteration.
            let s = recordBytes.count
            var total = s + 1
            var steps = 0
            while true {
                let digits = String(total).utf8.count
                let next = digits + 1 + s
                if next == total {
                    break
                }
                total = next
                steps += 1
                if steps > 16 {
                    throw TarError.malformed("pax record length did not converge")
                }
            }
            body.append(contentsOf: Array(String(total).utf8))
            body.append(0x20)
            body.append(contentsOf: recordBytes)
        }
        let header = makeHeader(
            name: "././@PaxHeader",
            mode: 0,
            uid: 0,
            gid: 0,
            size: Int64(body.count),
            modTime: 0,
            typeFlag: 0x78,
            linkName: "",
            devMajor: 0,
            devMinor: 0,
            format: .pax
        )
        var out = try header.encode(format: .pax)
        out.append(contentsOf: body)
        out.append(contentsOf: [UInt8](repeating: 0, count: Int(blockPadding(Int64(body.count)))))
        return out
    }

    /// Encode a GNU `././@LongLink` record (type `L` for names, `K` for links).
    /// The body is the raw value bytes followed by one NUL byte.
    private func encodeGnuLongLink(name: [UInt8], type: UInt8) throws -> [UInt8] {
        var body = name
        body.append(0)
        let header = makeHeader(
            name: "././@LongLink",
            mode: 0,
            uid: 0,
            gid: 0,
            size: Int64(body.count),
            modTime: 0,
            typeFlag: type,
            linkName: "",
            devMajor: 0,
            devMinor: 0,
            format: .gnu
        )
        var out = try header.encode(format: .gnu)
        out.append(contentsOf: body)
        out.append(contentsOf: [UInt8](repeating: 0, count: Int(blockPadding(Int64(body.count)))))
        return out
    }

    // MARK: - Content

    /// Append the entry's content body and pad it to a 512-byte boundary.
    private func appendContent(_ entry: TarEntry, into out: inout [UInt8]) {
        if isHeaderOnlyType(entry.typeFlag) {
            return
        }
        let content = entry.content.materialize()
        out.append(contentsOf: content)
        out.append(contentsOf: [UInt8](repeating: 0, count: Int(blockPadding(Int64(content.count)))))
    }

    // MARK: - Helpers

    /// Build a `TarHeader` for encoding. `rawName` and `prefix` drive the
    /// name field; `name` mirrors `rawName` for the struct's convenience.
    private func makeHeader(
        name: String,
        mode: Int64,
        uid: Int64,
        gid: Int64,
        size: Int64,
        modTime: Int64,
        typeFlag: UInt8,
        linkName: String,
        devMajor: Int64,
        devMinor: Int64,
        format: TarFormat
    ) -> TarHeader {
        TarHeader(
            name: name,
            rawName: name,
            prefix: "",
            linkName: linkName,
            mode: mode,
            uid: uid,
            gid: gid,
            size: size,
            modTime: modTime,
            typeFlag: typeFlag,
            userName: "",
            groupName: "",
            devMajor: devMajor,
            devMinor: devMinor,
            format: format
        )
    }

    /// Whether a byte string is pure ASCII with no NUL bytes.
    private func isASCIIBytes(_ bytes: [UInt8]) -> Bool {
        for b in bytes where b >= 0x80 || b == 0x00 {
            return false
        }
        return true
    }

    /// Format a pax `mtime` value as `sec` or `sec.fraction`.
    private func paxTime(_ sec: Int64, _ nan: Int64?) -> String {
        guard let nan, nan != 0 else {
            return String(sec)
        }
        var frac = String(nan)
        while frac.count < 9 {
            frac = "0" + frac
        }
        frac = String(frac.prefix(9))
        // Strip trailing zeros for a canonical form.
        while frac.hasSuffix("0") {
            frac.removeLast()
        }
        return "\(sec).\(frac)"
    }

    /// The sanitized main-header name for a pax entry: the first 100 bytes,
    /// with non-ASCII bytes replaced by `?`.
    private func sanitizedPax(_ bytes: [UInt8]) -> String {
        var chars = [Character]()
        for b in bytes.prefix(100) {
            chars.append(b < 0x80 ? Character(UnicodeScalar(b)) : "?")
        }
        return String(chars)
    }
}
