import Foundation

/// The root type of a tar archive entry.
///
/// This is the minimal skeleton for M0; the full API is built out in later
/// milestones.
public struct TarArchive: Sendable {
    /// The entries in the archive, in order.
    public var entries: [TarEntry]

    public init(entries: [TarEntry] = []) {
        self.entries = entries
    }
}

/// A single entry (file, directory, link, or device) in a tar archive.
public struct TarEntry: Sendable {
    public var name: String
    public var size: Int
    public var content: [UInt8]

    public init(name: String, size: Int, content: [UInt8]) {
        self.name = name
        self.size = size
        self.content = content
    }
}
