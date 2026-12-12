import Foundation

/// A source of archive bytes, delivered in chunks of any size.
///
/// A `TarSource` hands the streaming reader the next chunk of the archive,
/// or `nil` when there is no more input. Chunks may be any size, including
/// one byte, which is how the parity test exercises the reader at every
/// chunk size from 1 to 64.
public protocol TarSource: Sendable {
    /// Return the next chunk of bytes, or `nil` at end of input.
    ///
    /// - Returns: the next chunk (any size), or `nil` when the source is
    ///   exhausted.
    /// - Throws: when the source cannot be read.
    mutating func read() throws -> [UInt8]?
}

/// A `TarSource` that hands out a `[UInt8]` in fixed-size chunks.
///
/// This is the source the parity test uses: it wraps the whole archive and
/// releases it `chunkSize` bytes at a time, so the streaming reader must
/// reassemble blocks and content across arbitrary chunk boundaries.
public struct ChunkedSource: TarSource, Sendable {
    private var data: [UInt8]
    private var offset: Int
    private let chunkSize: Int

    /// - Parameters:
    ///   - data: the archive bytes.
    ///   - chunkSize: the number of bytes per `read()` call (at least 1).
    public init(_ data: [UInt8], chunkSize: Int) {
        precondition(chunkSize >= 1, "chunkSize must be at least 1")
        self.data = data
        self.offset = 0
        self.chunkSize = chunkSize
    }

    public mutating func read() throws -> [UInt8]? {
        if offset >= data.count { return nil }
        let end = min(offset + chunkSize, data.count)
        defer { offset = end }
        return Array(data[offset..<end])
    }
}

/// Limits that stop hostile archives.
///
/// Each limit is `Int64` and defaults to `Int64.max` (unlimited). When a
/// limit is exceeded the reader throws `TarError.malformed` with a distinct
/// message, so a hostile archive is an error, never a crash or a hang.
public struct TarLimits: Sendable, Equatable {
    /// The maximum size of a single PAX record, in bytes.
    public var maxPAXRecordSize: Int64
    /// The maximum length of an entry name, in bytes.
    public var maxNameLength: Int64
    /// The maximum number of entries in an archive.
    public var maxEntryCount: Int64
    /// The maximum total size of all entry content, in bytes.
    public var maxTotalSize: Int64

    /// A limit set with every limit unlimited.
    public init(
        maxPAXRecordSize: Int64 = Int64.max,
        maxNameLength: Int64 = Int64.max,
        maxEntryCount: Int64 = Int64.max,
        maxTotalSize: Int64 = Int64.max
    ) {
        self.maxPAXRecordSize = maxPAXRecordSize
        self.maxNameLength = maxNameLength
        self.maxEntryCount = maxEntryCount
        self.maxTotalSize = maxTotalSize
    }
}

/// Reads bytes from a `TarSource` through a small buffer.
///
/// The buffer holds at most one pulled chunk plus the unconsumed tail of the
/// previous one. `takeExactly` pulls from the source only when the buffer is
/// short, so the streaming reader never holds a whole entry in memory.
struct BufferedSource: Sendable {
    private var source: any TarSource
    private var buffer: [UInt8] = []
    private var bufferOffset: Int = 0
    private(set) var bytesUsed: Int64 = 0
    private var eof: Bool = false

    init(source: any TarSource) {
        self.source = source
    }

    /// The number of bytes currently available in the buffer.
    var available: Int { buffer.count - bufferOffset }

    /// Pull one chunk from the source into the buffer.
    private mutating func fill() throws {
        guard let chunk = try source.read() else {
            eof = true
            return
        }
        bytesUsed += Int64(chunk.count)
        if bufferOffset > 0 {
            buffer = Array(buffer[bufferOffset...]) + chunk
            bufferOffset = 0
        } else {
            buffer += chunk
        }
    }

    /// Take exactly `n` bytes, pulling from the source as needed.
    ///
    /// On success the buffer advances past the returned bytes. On failure the
    /// buffer is left exactly as it was before the call (no partial
    /// consumption), so the caller can use `hasMore()` to tell a clean end of
    /// input (no bytes left) from a truncated tail (some bytes left).
    ///
    /// - Returns: the `n` bytes, or `nil` when the source is exhausted before
    ///   `n` bytes are available.
    /// - Throws: when the source cannot be read.
    mutating func takeExactly(_ n: Int) throws -> [UInt8]? {
        // Snapshot the buffer so a failed read leaves it untouched.
        let savedBuffer = buffer
        let savedOffset = bufferOffset
        var out = [UInt8]()
        out.reserveCapacity(n)
        while out.count < n {
            if available == 0 {
                if eof {
                    buffer = savedBuffer
                    bufferOffset = savedOffset
                    return nil
                }
                try fill()
                if available == 0 { continue }
            }
            let want = n - out.count
            let got = min(available, want)
            let end = bufferOffset + got
            out += Array(buffer[bufferOffset..<end])
            bufferOffset = end
        }
        return out
    }

    /// Take up to `n` bytes, without pulling from the source.
    ///
    /// - Returns: the bytes currently available (up to `n`), or `nil` when
    ///   none are available.
    mutating func takeUpTo(_ n: Int) -> [UInt8]? {
        if available == 0 { return nil }
        let got = min(available, n)
        let end = bufferOffset + got
        defer { bufferOffset = end }
        return Array(buffer[bufferOffset..<end])
    }

    /// Discard the buffered bytes.
    mutating func discard() {
        buffer = []
        bufferOffset = 0
    }

    /// Returns true if there are any more bytes available (in the buffer or
    /// from the source). Pulls from the source if the buffer is empty and the
    /// source is not exhausted.
    mutating func hasMore() throws -> Bool {
        if available > 0 { return true }
        if eof { return false }
        try fill()
        return available > 0
    }
}
