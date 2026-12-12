import Foundation

/// The root type of a tar archive.
public struct TarArchive: Sendable {
    /// The entries in the archive, in order.
    public var entries: [TarEntry]

    public init(entries: [TarEntry] = []) {
        self.entries = entries
    }
}

/// The content of a tar entry.
///
/// For non-sparse entries and small sparse entries, the full logical content
/// is held inline. For large sparse entries (whose logical size is too large
/// to materialize), the content is described by its logical size, data
/// regions, and physical data fragments.
public struct TarContent: Sendable {
    /// The full logical content, for inline entries.
    public var inline: [UInt8]?
    /// The logical size, for sparse entries.
    public var logicalSize: Int64?
    /// The data regions (non-zero fragments), for sparse entries.
    public var dataRegions: [SparseEntry]?
    /// The physical data fragments, for sparse entries.
    public var physicalData: [UInt8]?

    /// Create an inline content from a byte slice.
    public init(inline: [UInt8]) {
        self.inline = inline
    }

    /// Create a sparse content description.
    public init(sparse: (logicalSize: Int64, dataRegions: [SparseEntry], physicalData: [UInt8])) {
        self.logicalSize = sparse.logicalSize
        self.dataRegions = sparse.dataRegions
        self.physicalData = sparse.physicalData
    }

    /// The logical size in bytes.
    public var size: Int64 {
        if let inline {
            return Int64(inline.count)
        }
        return logicalSize ?? 0
    }

    /// Whether this content is a sparse description.
    public var isSparse: Bool {
        logicalSize != nil
    }

    /// Materialize the full logical content.
    ///
    /// - Precondition: the logical size is small enough to fit in memory.
    /// - Returns: the full logical content with holes expanded to zero bytes.
    public func materialize() -> [UInt8] {
        if let inline {
            return inline
        }
        guard let logicalSize, let dataRegions, let physicalData else {
            return []
        }
        return expandSparseContent(
            physicalData: physicalData,
            holes: invertSparseEntries(dataRegions, size: logicalSize),
            logicalSize: logicalSize
        )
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
    public var content: TarContent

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
        content: TarContent = TarContent(inline: [])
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
