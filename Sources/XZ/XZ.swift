import Foundation

/// Errors thrown by the xz reader and writer.
///
/// A malformed file is always an error, never a crash or a hang. Each case
/// carries the byte offset where the fault was found and, where it helps, the
/// rule the file breaks.
public enum XZError: Error, Equatable, Sendable {
    /// The file does not start with the xz stream magic bytes.
    case badMagic(offset: Int64)
    /// The file is truncated: the input ended before the structure was
    /// complete.
    case truncated(offset: Int64)
    /// A CRC, SHA-256, or size field disagrees with the data.
    case integrityCheckFailed(offset: Int64, check: String)
    /// The file uses a filter this version does not support (for example the
    /// branch/call/jump filters or LZMA1). Names the filter.
    case unsupportedFilter(name: String, offset: Int64)
    /// A value is past a limit set by the caller (memory, output size, or
    /// output-to-input ratio).
    case limitExceeded(limit: String, offset: Int64)
    /// The file is malformed in a way that does not fit the cases above.
    /// Names the rule it breaks.
    case malformed(rule: String, offset: Int64)
}

/// Decodes and encodes `.xz` files and raw LZMA2 streams.
///
/// This is the placeholder entry point for M0. The real decoder and encoder
/// arrive in later milestones. Named `XZLibrary` because the module is also
/// `XZ`, and a type cannot share its module's name.
public struct XZLibrary: Sendable {
    public init() {}
}
