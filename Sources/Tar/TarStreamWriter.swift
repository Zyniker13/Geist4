import Foundation

// MARK: - Streaming writer
//
// `TarStreamWriter` writes a tar archive one entry at a time, taking each
// entry's content in pieces so a large file is never held whole in memory.
// It is the streaming counterpart to the one-shot `TarWriter.encode`.
//
// It reuses `TarWriter.appendEntryHeader` for the header bytes, so for the
// same entries the streaming writer produces byte-identical output to the
// one-shot writer. The caller feeds the content via `writeContentPiece`; the
// entry's `content` field is not read (the header fields and `size` are).

/// A tar writer that takes entry content in pieces.
///
/// Usage:
/// ```swift
/// var w = TarStreamWriter(format: .pax)
/// try w.beginEntry(entry)          // writes the header
/// try w.writeContentPiece(chunk1)  // feed content in pieces
/// try w.writeContentPiece(chunk2)
/// try w.endEntry()                 // pads to a 512-byte boundary
/// let bytes = try w.finish()       // appends the two zero blocks
/// ```
///
/// For header-only entries (directories, symlinks, devices) `size` is 0 and
/// no content is fed. For a regular file, feed exactly `size` bytes.
public struct TarStreamWriter: Sendable {
    public var format: TarFormat

    private var writer: TarWriter
    private var out: [UInt8]
    private var entryActive: Bool
    private var contentExpected: Int64
    private var contentWritten: Int64
    private var finished: Bool

    /// Create a streaming writer for the given format.
    public init(format: TarFormat) {
        self.format = format
        self.writer = TarWriter(format: format)
        self.out = []
        self.entryActive = false
        self.contentExpected = 0
        self.contentWritten = 0
        self.finished = false
    }

    /// Begin an entry: write its extension headers and main header.
    ///
    /// The entry's `size` is the logical content size and must equal the total
    /// number of bytes later fed to `writeContentPiece`. For header-only types
    /// `size` is 0 and no content is fed.
    ///
    /// - Throws: `TarError.malformed` when the entry cannot be represented in
    ///   the format, or when an entry is already active.
    public mutating func beginEntry(_ entry: TarEntry) throws {
        guard !entryActive else { throw TarError.malformed("entry already active") }
        guard !finished else { throw TarError.malformed("archive already finished") }
        try writer.appendEntryHeader(entry, into: &out)
        entryActive = true
        contentWritten = 0
        contentExpected = isHeaderOnlyType(entry.typeFlag) ? 0 : entry.size
        if contentExpected < 0 {
            throw TarError.malformed("negative content size")
        }
    }

    /// Write a piece of the active entry's content.
    ///
    /// - Throws: `TarError.malformed` when no entry is active or the pieces
    ///   exceed the entry's declared size.
    public mutating func writeContentPiece(_ piece: [UInt8]) throws {
        guard entryActive else { throw TarError.malformed("no active entry") }
        guard !finished else { throw TarError.malformed("archive already finished") }
        if contentWritten + Int64(piece.count) > contentExpected {
            throw TarError.malformed("too much content for entry")
        }
        out.append(contentsOf: piece)
        contentWritten += Int64(piece.count)
    }

    /// End the active entry: verify the content size and write the padding.
    ///
    /// - Throws: `TarError.malformed` when no entry is active or the content
    ///   size does not match the declared size.
    public mutating func endEntry() throws {
        guard entryActive else { throw TarError.malformed("no active entry") }
        guard !finished else { throw TarError.malformed("archive already finished") }
        if contentWritten != contentExpected {
            throw TarError.malformed(
                "entry content size mismatch: wrote \(contentWritten), expected \(contentExpected)"
            )
        }
        // Pad the content to a 512-byte boundary. Header-only entries have no
        // content and no padding, matching the one-shot writer.
        if contentExpected > 0 {
            out.append(contentsOf: [UInt8](repeating: 0, count: Int(blockPadding(contentWritten))))
        }
        entryActive = false
    }

    /// Write a complete entry whose content is already available inline.
    ///
    /// A convenience that calls `beginEntry`, feeds the entry's materialized
    /// content in one piece, and calls `endEntry`. For large content, prefer
    /// `beginEntry` + `writeContentPiece` + `endEntry` to avoid holding the
    /// whole content at once.
    public mutating func writeEntry(_ entry: TarEntry) throws {
        try beginEntry(entry)
        if !isHeaderOnlyType(entry.typeFlag) {
            try writeContentPiece(entry.content.materialize())
        }
        try endEntry()
    }

    /// Finish the archive: write the two zero blocks and return the bytes.
    ///
    /// - Throws: `TarError.malformed` when an entry is still active.
    public mutating func finish() throws -> [UInt8] {
        guard !entryActive else { throw TarError.malformed("entry not ended") }
        guard !finished else { throw TarError.malformed("archive already finished") }
        // The archive ends with two zero blocks.
        out.append(contentsOf: [UInt8](repeating: 0, count: 1024))
        finished = true
        return out
    }
}
