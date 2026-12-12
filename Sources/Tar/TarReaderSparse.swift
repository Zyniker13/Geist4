import Foundation

/// Sparse-file handling for `TarReader`.
///
/// `buildContent` is the content path for a normal file: it detects sparse
/// files (old-GNU type `S` and PAX `GNU.sparse.*` 0.0/0.1/1.0), reads the
/// physical data, parses the sparse map, and returns a `TarContent` that
/// either holds the inline bytes or describes the logical size and data
/// regions. It lives in its own file to keep `TarReader` under the line
/// limit.
extension TarReader {
    /// Build the content for a normal file, handling sparse files.
    ///
    /// Mirrors Go's `handleSparseFile` plus the content read. For a sparse
    /// file it reads the physical data, parses the sparse map, and returns a
    /// `TarContent` describing the logical size and data regions. For a
    /// regular file it reads the content inline.
    ///
    /// - Returns: the content, the (possibly logical) size, and the name
    ///   (which a PAX sparse map may override).
    mutating func buildContent(
        header: TarHeader,
        name: String,
        typeFlag: UInt8,
        size: Int64,
        paxRecords: [String: String]?
    ) throws -> (content: TarContent, size: Int64, name: String) {
        var sparseEntries: [SparseEntry]? = nil
        var logicalSize: Int64? = nil
        var physicalSize = size
        var isPax10Sparse = false
        var pax10DataOffset: Int? = nil
        var name = name

        if typeFlag == 0x53 {
            // Old-GNU sparse: type 'S'.
            let hdrBlockStart = offset - 512
            let hdrBlock = Array(data[hdrBlockStart..<hdrBlockStart + 512])
            let sparse = try parseOldGNUSparseMap(
                headerBlock: hdrBlock,
                data: data,
                offset: offset
            )
            logicalSize = sparse.realSize
            physicalSize = header.size
            // Advance the offset past the continuation blocks.
            offset += sparse.blocksRead * 512
            guard !isHeaderOnlyType(typeFlag) && validateSparseEntries(sparse.entries, size: sparse.realSize) else {
                throw TarError.malformed("invalid sparse entries")
            }
            sparseEntries = sparse.entries
        } else if let rec = paxRecords,
                  rec.keys.contains(where: { $0.hasPrefix("GNU.sparse.") }) {
            // PAX sparse.
            let major = rec["GNU.sparse.major"] ?? ""
            let minor = rec["GNU.sparse.minor"] ?? ""
            var is1x0 = false
            var isSparse = false
            if major == "0" && (minor == "0" || minor == "1") {
                is1x0 = false
                isSparse = true
            } else if major == "1" && minor == "0" {
                is1x0 = true
                isSparse = true
            } else if major != "" || minor != "" {
                // Unknown version: not sparse.
                isSparse = false
            } else if let map = rec["GNU.sparse.map"], !map.isEmpty {
                is1x0 = false
                isSparse = true
            }
            if isSparse {
                format = format.intersection(.pax)
                if let sparseName = rec["GNU.sparse.name"], !sparseName.isEmpty {
                    name = sparseName
                }
                var sizeStr = rec["GNU.sparse.size"] ?? ""
                if sizeStr.isEmpty {
                    sizeStr = rec["GNU.sparse.realsize"] ?? ""
                }
                if !sizeStr.isEmpty {
                    guard let newLogicalSize = Int64(sizeStr) else {
                        throw TarError.malformed("invalid PAX sparse size")
                    }
                    logicalSize = newLogicalSize
                }
                if is1x0 {
                    // PAX 1.0: the sparse map is at the start of the
                    // physical content. We'll parse it after reading.
                    isPax10Sparse = true
                } else {
                    // PAX 0.0/0.1: the sparse map is in the PAX records.
                    let entries = try parsePAXSparseMap01(records: rec)
                    sparseEntries = entries
                }
                guard !isHeaderOnlyType(typeFlag) && validateSparseEntries(sparseEntries ?? [], size: logicalSize ?? 0) else {
                    throw TarError.malformed("invalid sparse entries")
                }
            }
        }

        // Read the content for regular files.
        let content: [UInt8]
        if isHeaderOnlyType(typeFlag) {
            content = []
        } else if sparseEntries != nil || isPax10Sparse {
            // Sparse file: read the physical data.
            content = try readContent(size: physicalSize)
        } else {
            content = try readContent(size: size)
        }

        // For PAX 1.0, parse the sparse map from the content.
        if isPax10Sparse && sparseEntries == nil {
            let parsed = try parsePAXSparseMap10(data: content)
            sparseEntries = parsed.entries
            pax10DataOffset = parsed.dataOffset
            guard !isHeaderOnlyType(typeFlag) && validateSparseEntries(parsed.entries, size: logicalSize ?? 0) else {
                throw TarError.malformed("invalid sparse entries")
            }
        }

        // Build the TarContent.
        let tarContent: TarContent
        if let entries = sparseEntries, let lSize = logicalSize {
            // For PAX 1.0, the data fragments start after the sparse map.
            let dataStart: Int
            if let off = pax10DataOffset {
                dataStart = off
            } else {
                dataStart = 0
            }
            let physicalData: [UInt8]
            if dataStart < content.count {
                physicalData = Array(content[dataStart...])
            } else {
                physicalData = []
            }
            tarContent = TarContent(
                sparse: (
                    logicalSize: lSize,
                    dataRegions: entries,
                    physicalData: physicalData
                )
            )
            return (tarContent, lSize, name)
        } else {
            return (TarContent(inline: content), size, name)
        }
    }
}
