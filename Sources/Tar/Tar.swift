import Foundation

/// The root type of a tar archive.
public struct TarArchive: Sendable {
    /// The entries in the archive, in order.
    public var entries: [TarEntry]

    public init(entries: [TarEntry] = []) {
        self.entries = entries
    }
}

/// A single entry (file, directory, link, or device) in a tar archive.
///
/// The reader (M2) populates every field from the archive header and PAX
/// records. The `content` field holds the file body for regular files; it is
/// empty for header-only types (directories, links, devices).
public struct TarEntry: Sendable {
    /// The entry name, after applying the prefix, GNU long-name, and PAX
    /// `path` overrides.
    public var name: String
    /// The link target for symlinks and hard links, after applying the GNU
    /// long-link and PAX `linkpath` overrides. Empty for non-link entries.
    public var linkName: String
    /// The file mode (permission bits and file type).
    public var mode: Int64
    /// The numeric user ID.
    public var uid: Int64
    /// The numeric group ID.
    public var gid: Int64
    /// The modification time in seconds since the Unix epoch.
    public var modTimeSec: Int64
    /// The modification time sub-second component in nanoseconds, or `nil`
    /// when the archive does not record one.
    public var modTimeNan: Int64?
    /// The type flag byte from the header.
    public var typeFlag: UInt8
    /// The file size in bytes. For header-only types this is the value in the
    /// header (usually 0).
    public var size: Int64
    /// The major device number, or `nil` for non-device entries.
    public var devMajor: Int64?
    /// The minor device number, or `nil` for non-device entries.
    public var devMinor: Int64?
    /// The detected archive format for this entry.
    public var format: TarFormat
    /// The PAX records that apply to this entry, or `nil` when none are
    /// present.
    public var paxRecords: [String: String]?
    /// The file content, or empty for header-only types.
    public var content: [UInt8]

    public init(
        name: String,
        linkName: String = "",
        mode: Int64 = 0,
        uid: Int64 = 0,
        gid: Int64 = 0,
        modTimeSec: Int64 = 0,
        modTimeNan: Int64? = nil,
        typeFlag: UInt8 = 0x30,
        size: Int64 = 0,
        devMajor: Int64? = nil,
        devMinor: Int64? = nil,
        format: TarFormat = .unknown,
        paxRecords: [String: String]? = nil,
        content: [UInt8] = []
    ) {
        self.name = name
        self.linkName = linkName
        self.mode = mode
        self.uid = uid
        self.gid = gid
        self.modTimeSec = modTimeSec
        self.modTimeNan = modTimeNan
        self.typeFlag = typeFlag
        self.size = size
        self.devMajor = devMajor
        self.devMinor = devMinor
        self.format = format
        self.paxRecords = paxRecords
        self.content = content
    }
}
