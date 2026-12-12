// TarReaderContent.swift
//
// Low-level content and PAX-record reading for `TarReader`. These helpers
// back `next()` (in TarReader.swift) and `buildContent` (in
// TarReaderSparse.swift). They live in their own file so that `TarReader.swift`
// stays under the per-file line limit.

import Foundation

extension TarReader {
    /// Read the content of a regular file and pad it to a block boundary.
    ///
    /// Mirrors Go's `handleRegularFile` plus the content read: the content is
    /// `size` bytes, followed by `blockPadding(size)` zero bytes.
    mutating func readContent(size: Int64) throws -> [UInt8] {
        if size < 0 {
            throw TarError.malformed("negative file size")
        }
        let nb = Int(size)
        let pad = blockPadding(Int64(nb))
        let total = nb + Int(pad)
        guard offset + total <= data.count else {
            throw TarError.malformed("truncated file content")
        }
        let content = Array(data[offset..<offset + nb])
        offset += total
        return content
    }

    /// Read the body of a special file (a PAX `x`/`g` header or a GNU `L`/`K`
    /// record) and pad it to a block boundary.
    ///
    /// Mirrors Go's `readSpecialFile`: the body is at most `maxSpecialFileSize`
    /// bytes, followed by padding.
    mutating func readSpecialFile(size: Int64) throws -> [UInt8] {
        if size < 0 || size > Int64(maxSpecialFileSize) {
            throw TarError.malformed("special file too large")
        }
        let nb = Int(size)
        let pad = blockPadding(size)
        let total = nb + Int(pad)
        guard offset + total <= data.count else {
            throw TarError.malformed("truncated special file")
        }
        let body = Array(data[offset..<offset + nb])
        offset += total
        return body
    }

    /// Parse the PAX records from a PAX header block.
    ///
    /// Mirrors Go's `parsePAX`: it reads the special file body and parses each
    /// PAX record of the form `<len> <key>=<value>\n`, where `<len>` is the
    /// total byte length of the record including the length prefix, the space,
    /// and the trailing newline.
    mutating func parsePAX(block: [UInt8]) throws -> [String: String] {
        guard let size = TarHeader.parseNumeric(block[124..<136]) else {
            throw TarError.malformed("invalid PAX header size")
        }
        let body = try readSpecialFile(size: size)
        var records: [String: String] = [:]
        // For GNU PAX sparse format 0.0 support: transform repeated
        // GNU.sparse.offset / GNU.sparse.numbytes records into a single
        // GNU.sparse.map record, mirroring Go's parsePAX.
        var sparseMap: [String] = []
        var pos = 0
        while pos < body.count {
            // Parse the length prefix (decimal digits up to the first space).
            var lenStrEnd = pos
            while lenStrEnd < body.count && body[lenStrEnd] != 0x20 {
                guard body[lenStrEnd] >= 0x30 && body[lenStrEnd] <= 0x39 else {
                    throw TarError.malformed("invalid PAX record length")
                }
                lenStrEnd += 1
            }
            guard lenStrEnd < body.count else {
                throw TarError.malformed("invalid PAX record: no space")
            }
            let lenStr = String(bytes: body[pos..<lenStrEnd], encoding: .isoLatin1) ?? ""
            guard let totalLen = Int64(lenStr), totalLen >= 5 else {
                throw TarError.malformed("invalid PAX record length")
            }
            // The record is `totalLen` bytes starting at `pos`.
            let recordEnd = pos + Int(totalLen)
            guard recordEnd <= body.count else {
                throw TarError.malformed("PAX record extends past body")
            }
            // The record is `<len> <key>=<value>\n`.
            // `rest` starts after the space.
            let restStart = lenStrEnd + 1
            // The record body (key=value) is `totalLen - lenStr.count - 1` bytes
            // minus the trailing newline.
            let recLen = Int(totalLen) - lenStr.count - 1
            guard recLen >= 2 else {
                throw TarError.malformed("invalid PAX record: too short")
            }
            // The last byte of the record must be a newline.
            let nlIdx = recordEnd - 1
            guard body[nlIdx] == 0x0A else {
                throw TarError.malformed("invalid PAX record: missing newline")
            }
            // The key=value part is from restStart to nlIdx (exclusive).
            let kvEnd = nlIdx
            guard let eq = body[restStart..<kvEnd].firstIndex(of: 0x3D) else {
                throw TarError.malformed("invalid PAX record: no equals")
            }
            // The key and value are byte-preserving substrings; the oracle
            // decodes them as UTF-8 with U+FFFD replacement, so we do the same.
            let key = String(decoding: body[restStart..<eq], as: UTF8.self)
            let value = String(decoding: body[body.index(after: eq)..<kvEnd], as: UTF8.self)
            guard validPAXRecord(key: key, value: value) else {
                throw TarError.malformed("invalid PAX record")
            }
            // Handle GNU sparse 0.0 records: transform to a single map record.
            if key == "GNU.sparse.offset" || key == "GNU.sparse.numbytes" {
                // Validate sparse header order and value.
                let isOffset = key == "GNU.sparse.offset"
                let expectOffset = sparseMap.count % 2 == 0
                if (expectOffset && !isOffset) || (!expectOffset && isOffset) {
                    throw TarError.malformed("invalid PAX sparse record order")
                }
                if value.contains(",") {
                    throw TarError.malformed("invalid PAX sparse record value")
                }
                sparseMap.append(value)
            } else {
                records[key] = value
            }
            pos = recordEnd
        }
        if !sparseMap.isEmpty {
            records["GNU.sparse.map"] = sparseMap.joined(separator: ",")
        }
        return records
    }
}
