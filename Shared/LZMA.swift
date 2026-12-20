// LZMA.swift
// Decodes the raw LZMA and LZMA2 data that 7z archives use for their file index.
// Written from the public LZMA specification. Array accesses are bounds-checked, as the input is untrusted.

import Foundation

struct LZMA {
    private struct Damaged: Error {}

    private let input: [UInt8]
    private var next = 0
    private var output: [UInt8] = []
    private var dictionaryStart = 0

    private var range: UInt32 = 0, code: UInt32 = 0
    private var lc = 0, lp = 0, pb = 0
    private var state = 0
    private var reps = [0, 0, 0, 0]  // the last four match distances, less one

    // All the adaptive probabilities, in one array; these are the offsets of each group.
    private var probs: [UInt16] = []
    private static let isMatch = 0, isRep = 192, isRepG0 = 204, isRepG1 = 216, isRepG2 = 228, isRep0Long = 240
    private static let slot = 432, special = 688, align = 803, matchLength = 819, repLength = 1333, literal = 1847

    /// `properties` is the coder's property block: five bytes for LZMA. Returns nil if the data is damaged.
    static func decode(_ data: Data, properties: [UInt8], size: Int) -> [UInt8]? {
        guard properties.count >= 5 else { return nil }
        var d = LZMA(data)
        do {
            try d.setProperties(properties[0])
            d.resetState()
            try d.startRange()
            try d.run(to: size)
            return d.output
        } catch { return nil }
    }

    static func decode2(_ data: Data, size: Int) -> [UInt8]? {
        var d = LZMA(data)
        do {
            while d.output.count < size { guard try d.chunk(limit: size) else { return nil } }
            return d.output
        } catch { return nil }
    }

    private init(_ data: Data) { input = [UInt8](data) }

    // MARK: LZMA2 chunks

    /// Decodes one chunk; false at the end marker.
    private mutating func chunk(limit: Int) throws -> Bool {
        let control = try byte()
        if control == 0 { return false }
        if control < 0x80 {  // stored
            guard control <= 2 else { throw Damaged() }
            let size = try sixteenBits() + 1
            guard size <= input.count - next, size <= limit - output.count else { throw Damaged() }
            if control == 1 { dictionaryStart = output.count }
            output += input[next..<(next + size)]
            next += size
            return true
        }
        let size = Int(control & 0x1F) << 16 + (try sixteenBits()) + 1
        let packed = try sixteenBits() + 1
        let reset = (control >> 5) & 3  // 1: state; 2: and properties; 3: and dictionary
        if reset == 3 { dictionaryStart = output.count }
        if reset >= 2 { try setProperties(try byte()) }
        if reset >= 1 { resetState() }
        guard !probs.isEmpty, size <= limit - output.count else { throw Damaged() }
        let end = next + packed
        try startRange()
        try run(to: output.count + size)
        guard next == end else { throw Damaged() }
        return true
    }

    private mutating func sixteenBits() throws -> Int { Int(try byte()) << 8 | Int(try byte()) }

    // MARK: Range decoder

    private mutating func byte() throws -> UInt8 {
        guard next < input.count else { throw Damaged() }
        defer { next += 1 }
        return input[next]
    }

    private mutating func startRange() throws {
        guard try byte() == 0 else { throw Damaged() }
        range = .max
        code = 0
        for _ in 0..<4 { code = code << 8 | UInt32(try byte()) }
    }

    private mutating func normalize() throws {
        if range < 1 << 24 {
            range <<= 8
            code = code << 8 | UInt32(try byte())
        }
    }

    private mutating func bit(_ index: Int) throws -> Int {
        let p = UInt32(probs[index])
        let bound = (range >> 11) * p
        let result: Int
        if code < bound {
            range = bound
            probs[index] = UInt16(p + (2048 - p) >> 5)
            result = 0
        } else {
            range -= bound
            code -= bound
            probs[index] = UInt16(p - p >> 5)
            result = 1
        }
        try normalize()
        return result
    }

    private mutating func tree(_ base: Int, bits: Int) throws -> Int {
        var m = 1
        for _ in 0..<bits { m = m << 1 | (try bit(base + m)) }
        return m - 1 << bits
    }

    private mutating func reverseTree(_ base: Int, bits: Int) throws -> Int {
        var m = 1, value = 0
        for i in 0..<bits {
            let b = try bit(base + m)
            m = m << 1 | b
            value |= b << i
        }
        return value
    }

    // MARK: LZMA

    private mutating func setProperties(_ value: UInt8) throws {
        guard value < 225 else { throw Damaged() }
        lc = Int(value) % 9
        lp = Int(value) / 9 % 5
        pb = Int(value) / 45
    }

    private mutating func resetState() {
        state = 0
        reps = [0, 0, 0, 0]
        probs = [UInt16](repeating: 1024, count: Self.literal + 0x300 << (lc + lp))
    }

    private mutating func run(to end: Int) throws {
        while output.count < end {
            let position = output.count - dictionaryStart
            let posState = position & (1 << pb - 1)

            if try bit(Self.isMatch + state << 4 + posState) == 0 {
                try literal(position)
                continue
            }
            let length: Int
            if try bit(Self.isRep + state) == 0 {
                length = try matchLength(Self.matchLength, posState)
                let distance = try matchDistance(length)
                reps = [distance, reps[0], reps[1], reps[2]]
                state = state < 7 ? 7 : 10
            } else {
                if try bit(Self.isRepG0 + state) == 0 {
                    if try bit(Self.isRep0Long + state << 4 + posState) == 0 {
                        state = state < 7 ? 9 : 11
                        try copy(1, end: end)
                        continue
                    }
                } else if try bit(Self.isRepG1 + state) == 0 {
                    reps = [reps[1], reps[0], reps[2], reps[3]]
                } else if try bit(Self.isRepG2 + state) == 0 {
                    reps = [reps[2], reps[0], reps[1], reps[3]]
                } else {
                    reps = [reps[3], reps[0], reps[1], reps[2]]
                }
                length = try matchLength(Self.repLength, posState)
                state = state < 7 ? 8 : 11
            }
            try copy(length, end: end)
        }
    }

    private mutating func copy(_ length: Int, end: Int) throws {
        let distance = reps[0] + 1
        guard distance <= output.count - dictionaryStart, length <= end - output.count else { throw Damaged() }
        for _ in 0..<length { output.append(output[output.count - distance]) }
    }

    private mutating func literal(_ position: Int) throws {
        let previous = position > 0 ? Int(output[output.count - 1]) : 0
        let context = (position & (1 << lp - 1)) << lc + previous >> (8 - lc)
        let base = Self.literal + 0x300 * context
        var symbol = 1
        if state >= 7 {
            guard reps[0] < position else { throw Damaged() }
            var match = Int(output[output.count - reps[0] - 1])
            while symbol < 0x100 {
                let matchBit = match >> 7 & 1
                match <<= 1
                let b = try bit(base + (1 + matchBit) << 8 + symbol)
                symbol = symbol << 1 | b
                if matchBit != b { break }
            }
        }
        while symbol < 0x100 { symbol = symbol << 1 | (try bit(base + symbol)) }
        output.append(UInt8(symbol & 0xFF))
        state = state < 4 ? 0 : state < 10 ? state - 3 : state - 6
    }

    private mutating func matchLength(_ base: Int, _ posState: Int) throws -> Int {
        if try bit(base) == 0 { return 2 + (try tree(base + 2 + posState << 3, bits: 3)) }
        if try bit(base + 1) == 0 { return 10 + (try tree(base + 130 + posState << 3, bits: 3)) }
        return 18 + (try tree(base + 258, bits: 8))
    }

    private mutating func matchDistance(_ length: Int) throws -> Int {
        let slot = try tree(Self.slot + min(length - 2, 3) << 6, bits: 6)
        if slot < 4 { return slot }
        let direct = slot >> 1 - 1
        var distance = (2 | slot & 1) << direct
        if slot < 14 { return distance + (try reverseTree(Self.special + distance - slot, bits: direct)) }
        var high = 0
        for _ in 0..<(direct - 4) {
            range >>= 1
            let one = code >= range
            if one { code -= range }
            high = high << 1 | (one ? 1 : 0)
            try normalize()
        }
        distance += high << 4
        return distance + (try reverseTree(Self.align, bits: 4))
    }
}
