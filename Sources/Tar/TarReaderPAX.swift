/// The maximum size of a special file (a PAX or GNU long-name record body).
/// Mirrors Go's `maxSpecialFileSize = 1 << 20`.
let maxSpecialFileSize = 1 << 20

/// Compute the number of zero bytes needed to pad `offset` to a 512-byte
/// block boundary. Mirrors Go's `blockPadding`.
func blockPadding(_ offset: Int64) -> Int64 {
    return -offset & (512 - 1)
}

/// Whether a block is all zero bytes.
func isZeroBlock(_ block: [UInt8]) -> Bool {
    for b in block where b != 0 {
        return false
    }
    return true
}

/// Whether a type flag is a header-only type (no content body).
/// Mirrors Go's `isHeaderOnlyType`: hard link, symlink, char dev, block dev,
/// directory, and fifo.
func isHeaderOnlyType(_ flag: UInt8) -> Bool {
    switch flag {
    case 0x31, 0x32, 0x33, 0x34, 0x35, 0x36: // '1'–'6'
        return true
    default:
        return false
    }
}

/// A merged PAX header, carrying the fields that `mergePAX` updates.
struct MergedPAX {
    var name: String
    var linkName: String
    var mode: Int64
    var uid: Int64
    var gid: Int64
    var modTimeSec: Int64
    var modTimeNan: Int64?
    var size: Int64
}

/// Merge PAX records into the header fields, mirroring Go's `mergePAX`.
///
/// The standard keywords are `path`, `linkpath`, `size`, `uid`, `gid`,
/// `uname`, `gname`, `mtime`, `atime`, and `ctime` (with fractions). An empty
/// value keeps the original field. A malformed numeric or time value is an
/// error.
func mergePAX(
    name: String,
    linkName: String,
    mode: Int64,
    uid: Int64,
    gid: Int64,
    modTimeSec: Int64,
    modTimeNan: Int64?,
    typeFlag: UInt8,
    size: Int64,
    devMajor: Int64,
    devMinor: Int64,
    format: TarFormat,
    paxRecords: [String: String]
) throws -> MergedPAX {
    var m = MergedPAX(
        name: name,
        linkName: linkName,
        mode: mode,
        uid: uid,
        gid: gid,
        modTimeSec: modTimeSec,
        modTimeNan: modTimeNan,
        size: size
    )
    for (k, v) in paxRecords {
        if v.isEmpty {
            continue // Keep the original value.
        }
        switch k {
        case "path":
            m.name = v
        case "linkpath":
            m.linkName = v
        case "uid":
            guard let x = Int64(v) else {
                throw TarError.malformed("invalid PAX uid")
            }
            m.uid = x
        case "gid":
            guard let x = Int64(v) else {
                throw TarError.malformed("invalid PAX gid")
            }
            m.gid = x
        case "size":
            guard let x = Int64(v) else {
                throw TarError.malformed("invalid PAX size")
            }
            m.size = x
        case "mtime", "atime", "ctime":
            guard let (sec, nan) = parsePAXTime(v) else {
                throw TarError.malformed("invalid PAX \(k)")
            }
            if k == "mtime" {
                m.modTimeSec = sec
                m.modTimeNan = nan
            }
        default:
            break // uname, gname, charset, comment, SCHILY.xattr.* are kept in
            // the records map only.
        }
    }
    return m
}

/// Whether a PAX record key/value pair is valid. Mirrors Go's
/// `validPAXRecord`: the key must be non-empty and must not contain `=`; for
/// the standard name keywords the value must not contain a NUL byte, and for
/// all other keys the key itself must not contain a NUL byte.
func validPAXRecord(key: String, value: String) -> Bool {
    if key.isEmpty || key.contains("=") {
        return false
    }
    switch key {
    case "path", "linkpath", "uname", "gname":
        return !value.contains("\0")
    default:
        return !key.contains("\0")
    }
}

/// Parse a PAX time value of the form `sec` or `sec.fraction`.
///
/// Mirrors Go's `parsePAXTime`: the integer part is the seconds since the
/// epoch, and the fraction is the sub-second component, padded or truncated
/// to nanoseconds.
func parsePAXTime(_ v: String) -> (sec: Int64, nan: Int64)? {
    let parts = v.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
    guard let sec = Int64(parts[0]) else {
        return nil
    }
    if parts.count < 2 {
        return (sec, 0)
    }
    // The fraction is the sub-second component. Pad or truncate to 9 digits.
    var frac = String(parts[1])
    if frac.count > 9 {
        frac = String(frac.prefix(9))
    }
    while frac.count < 9 {
        frac.append("0")
    }
    guard let nan = Int64(frac) else {
        return nil
    }
    return (sec, nan)
}
