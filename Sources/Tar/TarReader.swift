import Foundation

/// Errors thrown by the tar reader.
///
/// A malformed archive is always an error, never a crash or a hang. Later
/// milestones add cases for the specific malformed-archive conditions.
public enum TarError: Error, Equatable, Sendable {
    /// The reader has not been implemented for this archive yet.
    case notImplemented
    /// The archive is malformed in a way the reader can detect.
    case malformed(String)
}

/// Reads tar archives.
///
/// This is the M0 skeleton: `read` accepts the whole archive as bytes and
/// returns its entries. It is not implemented yet, so every read throws
/// `TarError.notImplemented`. The M0 harness uses it to load every fixture and
/// Go archive and to record the starting pass count. Later milestones replace
/// the stub with a real reader and add the streaming API.
public struct TarReader: Sendable {
    public init() {}

    /// Read the whole archive and return its entries in order.
    ///
    /// - Parameter data: the archive bytes.
    /// - Returns: the entries, in archive order.
    /// - Throws: `TarError.notImplemented` until the reader is built (M1+).
    public func read(_ data: [UInt8]) throws -> [TarEntry] {
        throw TarError.notImplemented
    }
}
