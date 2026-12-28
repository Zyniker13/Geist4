import Foundation

/// One-shot decoding of `.xz` streams and raw LZMA2 streams (M2).
///
/// `XZLibrary.decode` parses the container, decodes every Block's LZMA2 data,
/// applies any delta filters, and verifies the stream's integrity check. It
/// returns the decoded bytes, or throws an `XZError`.
///
/// The filter chain of a Block must end with the LZMA2 filter (id 0x21),
/// optionally preceded by one or more delta filters (id 0x03). Any other
/// filter, or a chain with no LZMA2 filter, is unsupported. The integrity
/// check must be one of none, CRC32, CRC64, or SHA-256; any other check id is
/// unsupported.
public extension XZLibrary {
    /// The LZMA2 filter id (spec 2.4.6.3).
    static let lzma2FilterID: UInt64 = 0x21
    /// The delta filter id (spec 2.4.6.4).
    static let deltaFilterID: UInt64 = 0x03

    /// Decode an `.xz` stream (or a concatenation of streams) to its content.
    ///
    /// - Parameter input: the bytes of the `.xz` file or stream.
    /// - Returns: the decoded bytes of every stream, concatenated.
    /// - Throws: `XZError` when the input is malformed, or when it uses a
    ///   filter or check this version does not support.
    func decode(_ input: [UInt8]) throws -> [UInt8] {
        var output: [UInt8] = []
        var offset = 0
        while offset < input.count {
            let stream = try ContainerParser.parseStream(input, offset: offset)
            try decodeStream(stream, input: input, output: &output)
            offset = stream.end
        }
        return output
    }

    /// Decode one stream's Blocks into `output`, verifying its integrity check.
    private func decodeStream(_ stream: ContainerParser.Stream, input: [UInt8],
                              output: inout [UInt8]) throws {
        // Every Block must have an LZMA2 filter, optionally after delta
        // filters. Decode the LZMA2 data, apply the delta filters, then verify
        // the Block's integrity check (stored after the Block's compressed
        // data, computed over the Block's decoded data).
        var streamData: [UInt8] = []
        for (blockIndex, block) in stream.blocks.enumerated() {
            let bd = stream.blockData[blockIndex]
            guard bd.offset + bd.length <= input.count else {
                throw XZError.truncated(offset: Int64(bd.offset))
            }
            let lzma2Data = Array(input[bd.offset..<bd.offset + bd.length])

            // Validate the filter chain and collect the delta distances.
            let chain = try filterChain(block.filters)
            var decoded: [UInt8] = []
            try LZMA2Decoder.decode(input: lzma2Data, output: &decoded,
                                    uncompressedSize: block.uncompressedSize)
            // Apply the delta filters in reverse (last filter first).
            for dist in chain.deltaDistances.reversed() {
                decoded = try DeltaFilter.decode(decoded, distance: dist)
            }

            // Verify this Block's integrity check unless it is ignored. The
            // Compressed Data is padded to a multiple of four bytes, and the
            // check follows the padding (reference block_decoder SEQ_PADDING
            // then SEQ_CHECK).
            if !(block.ignoreCheck || stream.blocks.first?.ignoreCheck ?? false) {
                let padding = (4 - (bd.length % 4)) % 4
                let checkOffset = bd.offset + bd.length + padding
                let checkLen = stream.check.size
                guard checkOffset + checkLen <= input.count else {
                    throw XZError.truncated(offset: Int64(checkOffset))
                }
                let stored = Array(input[checkOffset..<checkOffset + checkLen])
                try verifyCheck(stream.check, data: decoded, stored: stored,
                                offset: Int64(checkOffset))
            }

            streamData.append(contentsOf: decoded)
        }
        output.append(contentsOf: streamData)
    }

    /// The filter chain of a Block: whether it ends with LZMA2 and the delta
    /// distances in order.
    private struct FilterChain {
        var deltaDistances: [Int]
    }

    /// Validate a Block's filter chain and extract the delta distances.
    private func filterChain(_ filters: [FilterFlags]) throws -> FilterChain {
        guard !filters.isEmpty else {
            throw XZError.unsupportedFilter(name: "empty filter chain", offset: 0)
        }
        // The chain must end with LZMA2.
        guard filters.last?.id == XZLibrary.lzma2FilterID else {
            let id = filters.last?.id ?? 0
            throw XZError.unsupportedFilter(name: "filter id 0x\(String(id, radix: 16)) (no LZMA2)", offset: 0)
        }
        // Every preceding filter must be delta.
        var deltaDistances: [Int] = []
        for f in filters.dropLast() {
            guard f.id == XZLibrary.deltaFilterID else {
                throw XZError.unsupportedFilter(name: "filter id 0x\(String(f.id, radix: 16))", offset: 0)
            }
            guard let distByte = f.properties.first else {
                throw XZError.malformed(rule: "delta filter without properties", offset: 0)
            }
            deltaDistances.append(Int(distByte) + 1)
        }
        return FilterChain(deltaDistances: deltaDistances)
    }

    /// Verify a Block's integrity check over its decoded data.
    ///
    /// The check is stored after the Block's compressed data and is computed
    /// over the Block's decoded (uncompressed) data (spec 2.1.1.8).
    private func verifyCheck(_ check: CheckType, data: [UInt8], stored: [UInt8],
                             offset: Int64) throws {
        switch check {
        case .none:
            return
        case .crc32:
            let computed = Checksum.crc32(data)
            let expected = UInt32(stored[0]) | (UInt32(stored[1]) << 8)
                | (UInt32(stored[2]) << 16) | (UInt32(stored[3]) << 24)
            if computed != expected {
                throw XZError.integrityCheckFailed(offset: offset, check: "CRC32")
            }
        case .crc64:
            var computed: UInt64 = 0
            for i in 0..<8 {
                computed |= UInt64(stored[i]) << (UInt64(i) * 8)
            }
            let expected = Checksum.crc64(data)
            if computed != expected {
                throw XZError.integrityCheckFailed(offset: offset, check: "CRC64")
            }
        case .sha256:
            let computed = Checksum.sha256(data)
            if computed != stored {
                throw XZError.integrityCheckFailed(offset: offset, check: "SHA-256")
            }
        }
    }
}

/// The delta filter (spec 2.4.6.4 and the reference `delta/delta_decoder.c`).
enum DeltaFilter {
    /// Decode a byte-delta-filtered buffer with the given distance.
    ///
    /// Each byte is the sum of the stored byte and the byte `distance`
    /// positions earlier (mod 256), where the earlier bytes are the decoded
    /// output so far.
    static func decode(_ input: [UInt8], distance: Int) throws -> [UInt8] {
        guard distance >= 1, distance <= 256 else {
            throw XZError.malformed(rule: "delta distance out of range", offset: 0)
        }
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        // The reference's delta decoder keeps a 256-byte history and a `pos`
        // that starts at 0 and DECREMENTS (wrapping) with each byte:
        //   buffer[i] += history[(distance + pos) & 0xFF]
        //   history[pos-- & 0xFF] = buffer[i]
        var history = [UInt8](repeating: 0, count: 256)
        var pos: UInt8 = 0
        for byte in input {
            let histIndex = Int(distance) &+ Int(pos)
            let decoded = byte &+ history[histIndex & 0xFF]
            output.append(decoded)
            history[Int(pos)] = decoded
            pos = pos &- 1
        }
        return output
    }
}
