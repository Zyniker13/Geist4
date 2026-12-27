import Foundation

/// The LZMA decoder: literals and matches, as the .xz file format defines them
/// (spec section 2.4.5 and the reference `lzma/lzma_decoder.c`).
///
/// The decoder reads a sequence of symbols from a range-coded stream. Each
/// symbol is either a literal (one byte) or a match (a copy of earlier data at
/// some distance). The decoder keeps the recent history in a dictionary and
/// tracks a small state machine (the `state`) that predicts the next symbol.
///
/// This is a one-shot decoder: it decodes a whole LZMA stream into a buffer.
public struct LZMADecoder {
    // MARK: - Constants (from lzma_common.h)

    static let states = 12
    static let litStates = 7
    static let posStatesMax = 1 << 4  // LZMA_PB_MAX = 4
    static let matchLenMin = 2
    static let lenLowSymbols = 1 << 3   // 8
    static let lenMidSymbols = 1 << 3   // 8
    static let lenHighSymbols = 1 << 8  // 256
    static let distStates = 4
    static let distSlots = 1 << 6       // 64
    static let distModelStart = 4
    static let distModelEnd = 14
    static let fullDistances = 1 << (distModelEnd / 2)  // 64
    static let alignBits = 4
    static let alignSize = 1 << alignBits  // 16
    static let literalCoderSize = 0x300

    // MARK: - State

    /// The recent-event state (0...11).
    public var state: Int = 0
    /// The distances of the last four matches.
    public var rep0: UInt32 = 0xFFFFFFFF
    public var rep1: UInt32 = 0xFFFFFFFF
    public var rep2: UInt32 = 0xFFFFFFFF
    public var rep3: UInt32 = 0xFFFFFFFF

    // MARK: - Probability arrays

    /// Literal coders: `literalCoderSize << (lc + lp)` probabilities.
    public var literal: [UInt16]
    /// is_match[state][pos_state].
    public var isMatch: [[UInt16]]
    /// is_rep[state].
    public var isRep: [UInt16]
    /// is_rep0[state].
    public var isRep0: [UInt16]
    /// is_rep1[state].
    public var isRep1: [UInt16]
    /// is_rep2[state].
    public var isRep2: [UInt16]
    /// is_rep0_long[state][pos_state].
    public var isRep0Long: [[UInt16]]
    /// dist_slot[dist_state][slot].
    public var distSlot: [[UInt16]]
    /// pos_special for distances in [4, 127].
    public var posSpecial: [UInt16]
    /// pos_align for the low four bits of a distance >= 128.
    public var posAlign: [UInt16]
    /// Match length decoder probabilities.
    public var matchLenChoice: UInt16 = 0
    public var matchLenChoice2: UInt16 = 0
    public var matchLenLow: [[UInt16]]
    public var matchLenMid: [[UInt16]]
    public var matchLenHigh: [UInt16]
    /// Repeated match length decoder probabilities.
    public var repLenChoice: UInt16 = 0
    public var repLenChoice2: UInt16 = 0
    public var repLenLow: [[UInt16]]
    public var repLenMid: [[UInt16]]
    public var repLenHigh: [UInt16]

    // MARK: - Options

    public var lc: Int
    public var lp: Int
    public var pb: Int

    /// Create a decoder with the given lc/lp/pb options, resetting all
    /// probabilities.
    public init(lc: Int, lp: Int, pb: Int) {
        self.lc = lc
        self.lp = lp
        self.pb = pb
        // Reset probabilities to bitModelTotal / 2 = 1024 (50%), the value the
        // reference's bit_reset uses.
        let reset: UInt16 = 1024
        let coders = LZMADecoder.literalCoderSize << (lc + lp)
        literal = [UInt16](repeating: reset, count: coders)
        isMatch = Array(repeating: [UInt16](repeating: reset, count: LZMADecoder.posStatesMax), count: LZMADecoder.states)
        isRep = [UInt16](repeating: reset, count: LZMADecoder.states)
        isRep0 = [UInt16](repeating: reset, count: LZMADecoder.states)
        isRep1 = [UInt16](repeating: reset, count: LZMADecoder.states)
        isRep2 = [UInt16](repeating: reset, count: LZMADecoder.states)
        isRep0Long = Array(repeating: [UInt16](repeating: reset, count: LZMADecoder.posStatesMax), count: LZMADecoder.states)
        distSlot = Array(repeating: [UInt16](repeating: reset, count: LZMADecoder.distSlots), count: LZMADecoder.distStates)
        posSpecial = [UInt16](repeating: reset, count: LZMADecoder.fullDistances - LZMADecoder.distModelEnd)
        posAlign = [UInt16](repeating: reset, count: LZMADecoder.alignSize)
        matchLenLow = Array(repeating: [UInt16](repeating: reset, count: LZMADecoder.lenLowSymbols), count: LZMADecoder.posStatesMax)
        matchLenMid = Array(repeating: [UInt16](repeating: reset, count: LZMADecoder.lenMidSymbols), count: LZMADecoder.posStatesMax)
        matchLenHigh = [UInt16](repeating: reset, count: LZMADecoder.lenHighSymbols)
        repLenLow = Array(repeating: [UInt16](repeating: reset, count: LZMADecoder.lenLowSymbols), count: LZMADecoder.posStatesMax)
        repLenMid = Array(repeating: [UInt16](repeating: reset, count: LZMADecoder.lenMidSymbols), count: LZMADecoder.posStatesMax)
        repLenHigh = [UInt16](repeating: reset, count: LZMADecoder.lenHighSymbols)
        matchLenChoice = reset
        matchLenChoice2 = reset
        repLenChoice = reset
        repLenChoice2 = reset
    }

    // MARK: - State transitions

    /// The position state: the low `pb` bits of the output position.
    func posState(_ pos: Int) -> Int {
        pos & ((1 << pb) - 1)
    }

    /// Whether the previous state was a literal.
    func isLiteralState(_ s: Int) -> Bool {
        s < LZMADecoder.litStates
    }

    /// Update the state after a literal.
    ///
    /// The reference's `update_literal`: `state <= STATE_SHORTREP_LIT_LIT (3)`
    /// resets to 0; otherwise `state <= STATE_LIT_SHORTREP (9)` subtracts 3,
    /// else subtracts 6.
    mutating func updateLiteral() {
        state = (state <= 3 ? 0 : (state <= 9 ? state - 3 : state - 6))
    }

    /// Update the state after a literal when it is known the previous state
    /// was a literal.
    ///
    /// The reference's `update_literal_normal`: `state <= 3` resets to 0,
    /// otherwise subtracts 3.
    mutating func updateLiteralNormal() {
        state = (state <= 3 ? 0 : state - 3)
    }

    /// Update the state after a literal when it is known the previous state
    /// was not a literal.
    ///
    /// The reference's `update_literal_matched`: `state <= STATE_LIT_SHORTREP
    /// (9)` subtracts 3, otherwise subtracts 6.
    mutating func updateLiteralMatched() {
        state = (state <= 9 ? state - 3 : state - 6)
    }

    /// Update the state after a match.
    mutating func updateMatch() {
        state = (state < LZMADecoder.litStates ? 7 : 10)
    }

    /// Update the state after a long repeated match.
    mutating func updateLongRep() {
        state = (state < LZMADecoder.litStates ? 8 : 11)
    }

    /// Update the state after a short repeated match.
    mutating func updateShortRep() {
        state = (state < LZMADecoder.litStates ? 9 : 11)
    }

    /// The distance probability set index for a match length.
    func distState(_ len: Int) -> Int {
        len < LZMADecoder.distStates + LZMADecoder.matchLenMin
            ? len - LZMADecoder.matchLenMin
            : LZMADecoder.distStates - 1
    }

    // MARK: - Length decoding

    /// Decode a match length with the given length decoder probabilities.
    ///
    /// - Returns: the match length (at least `matchLenMin`).
    static func decodeLength(rc: inout RangeDecoder, posState: Int,
                             choice: inout UInt16, choice2: inout UInt16,
                             low: inout [[UInt16]], mid: inout [[UInt16]],
                             high: inout [UInt16]) throws -> Int {
        // Low: choice == 0, three bits.
        if try rc.decodeBit(prob: &choice) == 0 {
            var probs = low[posState]
            let symbol = try rc.decodeBitTree(probs: &probs, levels: 3)
            low[posState] = probs
            return LZMADecoder.matchLenMin + Int(symbol - 8)
        }
        // Mid: choice2 == 0, three bits.
        if try rc.decodeBit(prob: &choice2) == 0 {
            var probs = mid[posState]
            let symbol = try rc.decodeBitTree(probs: &probs, levels: 3)
            mid[posState] = probs
            return LZMADecoder.matchLenMin + LZMADecoder.lenLowSymbols + Int(symbol - 8)
        }
        // High: eight bits.
        var probs = high
        let symbol = try rc.decodeBitTree(probs: &probs, levels: 8)
        high = probs
        return LZMADecoder.matchLenMin + LZMADecoder.lenLowSymbols + LZMADecoder.lenMidSymbols + Int(symbol - 256)
    }

    // MARK: - Distance decoding

    /// Decode a match distance.
    ///
    /// The distance is decoded in parts: a slot (six bits), then either a small
    /// distance directly, a medium distance with a few extra bits from
    /// `posSpecial`, or a large distance with direct bits and a four-bit
    /// alignment from `posAlign`.
    ///
    /// - Returns: the distance, or `UInt32.max` for the end-of-payload marker.
    static func decodeDistance(rc: inout RangeDecoder, len: Int,
                               distSlot: inout [[UInt16]],
                               posSpecial: inout [UInt16],
                               posAlign: inout [UInt16]) throws -> UInt32 {
        let ds = distStateIndex(len)
        var probs = distSlot[ds]
        var symbol = Int(try rc.decodeBitTree(probs: &probs, levels: 6))
        distSlot[ds] = probs
        symbol -= LZMADecoder.distSlots
        guard symbol <= 63 else {
            throw XZError.malformed(rule: "distance slot out of range", offset: 0)
        }
        if symbol < LZMADecoder.distModelStart {
            // Small distance: the slot is the distance.
            return UInt32(symbol)
        }
        // Medium or large distance.
        let limit = (symbol >> 1) - 1
        var distance = UInt32(2 + (symbol & 1))
        if symbol < LZMADecoder.distModelEnd {
            // Medium distance: a few extra bits from posSpecial.
            distance <<= limit
            distance = try decodePosSpecial(rc: &rc, sp: &posSpecial, rep0: distance, symbol: UInt32(symbol), limit: limit)
        } else {
            // Large distance: direct bits then a four-bit alignment.
            let directLimit = limit - LZMADecoder.alignBits
            distance = try decodeDirect(rc: &rc, value: distance, count: directLimit)
            distance <<= LZMADecoder.alignBits
            // Four alignment bits from posAlign.
            var alignSymbol: UInt32 = 0
            var alignOffset: UInt32 = 1
            while alignOffset < LZMADecoder.alignSize {
                let bit = try rc.decodeBit(prob: &posAlign[Int(alignOffset + alignSymbol)])
                if bit == 1 { alignSymbol += alignOffset }
                alignOffset <<= 1
            }
            distance += alignSymbol
        }
        return distance
    }

    /// The distance probability set index for a match length.
    static func distStateIndex(_ len: Int) -> Int {
        len < LZMADecoder.distStates + LZMADecoder.matchLenMin
            ? len - LZMADecoder.matchLenMin
            : LZMADecoder.distStates - 1
    }

    /// Decode the extra bits of a medium distance using the posSpecial tree.
    ///
    /// The reference walks a binary tree rooted at
    /// `pos_special[rep0 - symbol - 1]`, where `rep0` and `symbol` are the
    /// slot-decoded values. Each of the `limit` bits is decoded at the current
    /// tree node (`base + treeSymbol`, with `treeSymbol` shifting left each
    /// step); when the bit is 1, `1 << offset` is added to the distance.
    static func decodePosSpecial(rc: inout RangeDecoder, sp: inout [UInt16],
                                 rep0: UInt32, symbol: UInt32, limit: Int) throws -> UInt32 {
        var distance = rep0
        // The tree base: pos_special[rep0 - symbol - 1]. The reference does
        // this with pointer arithmetic that may start before the array; the
        // first node read is at base + 1, so an index of base + 1 with base
        // possibly negative is handled by clamping the base into the array.
        let base = Int(rep0) - Int(symbol) - 1
        var treeSymbol = 1
        var offset = 0
        while offset < limit {
            let index = base + treeSymbol
            // The tree nodes live in pos_special; an index below 0 would mean
            // the input is corrupt (the reference relies on the array layout,
            // but a negative index is never a valid probability).
            guard index >= 0, index < sp.count else {
                throw XZError.malformed(rule: "posSpecial index out of range", offset: 0)
            }
            let bit = try rc.decodeBit(prob: &sp[index])
            if bit == 1 {
                distance += UInt32(1) << offset
                treeSymbol = (treeSymbol << 1) + 1
            } else {
                treeSymbol = treeSymbol << 1
            }
            offset += 1
        }
        return distance
    }

    /// Decode `count` direct (uncompressed) bits into `value`.
    ///
    /// Matches the reference `rc_direct`: set the bit tentatively to 1, then
    /// clear it when the code underflows after subtracting the half range.
    static func decodeDirect(rc: inout RangeDecoder, value: UInt32, count: Int) throws -> UInt32 {
        var dest = value
        for _ in 0..<count {
            dest = (dest << 1) &+ 1
            try rc.normalize()
            rc.range >>= 1
            rc.code = rc.code &- rc.range
            // rc_bound = 0 - (code >> 31): all-ones when the subtraction
            // borrowed (top bit set), else 0.
            let rcBound: UInt32 = 0 &- (rc.code >> 31)
            dest = dest &+ rcBound
            rc.code = rc.code &+ (rc.range & rcBound)
        }
        return dest
    }

    // MARK: - Main decode loop

    /// Decode an LZMA stream into `output`, appending to it.
    ///
    /// The decoder reads symbols from `rc` and writes literals and matches into
    /// `output` (the dictionary). It stops when the expected uncompressed size
    /// is reached or the end-of-payload marker is decoded.
    ///
    /// - Parameters:
    ///   - rc: the range decoder over the LZMA stream.
    ///   - output: the dictionary to append to; its count is the current
    ///     position.
    ///   - uncompressedSize: the expected uncompressed size, or nil when the
    ///     end-of-payload marker is expected.
    /// - Throws: `XZError` when the stream is malformed.
    public mutating func decode(rc: inout RangeDecoder, output: inout [UInt8],
                                uncompressedSize: UInt64?) throws {
        var produced: UInt64 = 0
        while true {
            // Stop when the expected size is reached (and no EOPM is allowed).
            if let expected = uncompressedSize, produced >= expected {
                return
            }
            let pos = output.count
            let ps = posState(pos)

            // is_match[state][ps]: 0 means literal, 1 means match.
            let isMatchBit = try rc.decodeBit(prob: &isMatch[state][ps])

            if isMatchBit == 0 {
                // Decode a literal.
                let prevByte: UInt8 = pos > 0 ? output[pos - 1] : 0
                let subcoder = literalSubcoder(pos: pos, prevByte: prevByte)
                // A literal decoded after a match uses the match byte to
                // predict its bits; a literal after a literal does not.
                let useMatchByte = !isLiteralState(state)
                if useMatchByte {
                    updateLiteralMatched()
                } else {
                    updateLiteralNormal()
                }
                var symbol: UInt32 = 1
                if !useMatchByte {
                    // Literal without match byte: eight bits from subcoder.
                    while symbol < 256 {
                        let node = Int(symbol)
                        let bit = try rc.decodeBit(prob: &literal[subcoder + node])
                        symbol = (symbol << 1) + bit
                    }
                } else {
                    // Literal with match byte: the match byte predicts bits.
                    var matchByte = UInt32(dictGet(output, rep0)) << 1
                    var offset: UInt32 = 0x100
                    while symbol < 256 {
                        let matchBit = matchByte & offset
                        let subcoderIndex = Int(offset + matchBit + symbol)
                        let bit = try rc.decodeBit(prob: &literal[subcoder + subcoderIndex])
                        if bit == 0 {
                            offset &= ~matchBit
                        } else {
                            offset &= matchBit
                        }
                        symbol = (symbol << 1) + bit
                        matchByte <<= 1
                    }
                }
                output.append(UInt8(symbol & 0xFF))
                produced += 1
                continue
            }

            // Decode a match.
            let isRepBit = try rc.decodeBit(prob: &isRep[state])
            var length: Int
            if isRepBit == 0 {
                // Simple match: a new distance.
                updateMatch()
                rep3 = rep2; rep2 = rep1; rep1 = rep0
                length = try LZMADecoder.decodeLength(rc: &rc, posState: ps,
                                          choice: &matchLenChoice, choice2: &matchLenChoice2,
                                          low: &matchLenLow, mid: &matchLenMid, high: &matchLenHigh)
                let distance = try LZMADecoder.decodeDistance(rc: &rc, len: length,
                                          distSlot: &distSlot, posSpecial: &posSpecial, posAlign: &posAlign)
                if distance == UInt32.max {
                    // End-of-payload marker.
                    return
                }
                rep0 = distance
                try LZMADecoder.copyMatch(&output, distance: Int(distance), length: length)
                produced += UInt64(length)
            } else {
                // Repeated match: one of rep0..rep3.
                let repSelect = try decodeRepSelect(rc: &rc, posState: ps)
                switch repSelect {
                case .shortRep0:
                    // Short repeat: copy one byte from rep0.
                    updateShortRep()
                    let byte = dictGet(output, rep0)
                    output.append(byte)
                    produced += 1
                    continue
                case .rep0:
                    updateLongRep()
                case .rep1:
                    let d = rep1; rep1 = rep0; rep0 = d
                    updateLongRep()
                case .rep2:
                    let d = rep2; rep2 = rep1; rep1 = rep0; rep0 = d
                    updateLongRep()
                case .rep3:
                    let d = rep3; rep3 = rep2; rep2 = rep1; rep1 = rep0; rep0 = d
                    updateLongRep()
                }
                length = try LZMADecoder.decodeLength(rc: &rc, posState: ps,
                                          choice: &repLenChoice, choice2: &repLenChoice2,
                                          low: &repLenLow, mid: &repLenMid, high: &repLenHigh)
                try LZMADecoder.copyMatch(&output, distance: Int(rep0), length: length)
                produced += UInt64(length)
            }
        }
    }

    /// Which repeated match to use, including the short repeat.
    enum RepSelect {
        case shortRep0, rep0, rep1, rep2, rep3
    }

    /// Decode which repeated match to use (is_rep0, is_rep1, is_rep2).
    mutating func decodeRepSelect(rc: inout RangeDecoder, posState: Int) throws -> RepSelect {
        // is_rep0[state]: 0 means a repeat of rep0 (short or long).
        let isRep0Bit = try rc.decodeBit(prob: &isRep0[state])
        if isRep0Bit == 0 {
            // is_rep0_long[state][pos_state]: 0 means a short repeat (one byte).
            let isRep0Long = try rc.decodeBit(prob: &isRep0Long[state][posState])
            if isRep0Long == 0 {
                return .shortRep0
            }
            return .rep0
        }
        // is_rep1[state]: 0 means rep1.
        let isRep1Bit = try rc.decodeBit(prob: &isRep1[state])
        if isRep1Bit == 0 {
            return .rep1
        }
        // is_rep2[state]: 0 means rep2, 1 means rep3.
        let isRep2Bit = try rc.decodeBit(prob: &isRep2[state])
        return isRep2Bit == 0 ? .rep2 : .rep3
    }

    /// The literal subcoder index for the current position and previous byte.
    func literalSubcoder(pos: Int, prevByte: UInt8) -> Int {
        let literalMask = (0x100 << lp) - (0x100 >> lc)
        let context = ((((pos << 8) + Int(prevByte)) & literalMask) << lc)
        return 3 * context
    }

    /// Read a byte from the dictionary at `distance` back from the end.
    ///
    /// The reference's `dict_get(dict, distance)` returns
    /// `buf[pos - distance - 1]`, so a distance of D reads the byte D + 1
    /// positions back (distance 0 is the most recent byte).
    func dictGet(_ output: [UInt8], _ distance: UInt32) -> UInt8 {
        let index = output.count - Int(distance) - 1
        guard index >= 0, index < output.count else {
            return 0
        }
        return output[index]
    }

    /// Copy `length` bytes from `distance` back, appending to `output`.
    ///
    /// The reference's `dict_repeat` copies from `buf[pos - distance - 1]`,
    /// so the first copied byte is at `output.count - distance - 1`.
    static func copyMatch(_ output: inout [UInt8], distance: Int, length: Int) throws {
        guard distance >= 0, distance < output.count else {
            throw XZError.malformed(rule: "match distance out of range", offset: Int64(output.count))
        }
        for _ in 0..<length {
            let byte = output[output.count - distance - 1]
            output.append(byte)
        }
    }
}
