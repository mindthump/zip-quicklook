// Tar.swift
// Lists ustar, GNU and pax tar archives from any sequential source of bytes.

import Foundation

protocol ByteSource: AnyObject {
    /// The next `count` bytes, or fewer at the end of the data.
    func read(_ count: Int) throws -> [UInt8]
    /// Moves past `count` bytes; false if the data ends first.
    func skip(_ count: UInt64) throws -> Bool
}

final class DataSource: ByteSource {
    private let data: Data
    private var position: Int

    init(_ data: Data) {
        self.data = data
        position = data.startIndex
    }

    func read(_ count: Int) -> [UInt8] {
        let end = position + min(count, data.endIndex - position)
        defer { position = end }
        return [UInt8](data[position..<end])
    }

    func skip(_ count: UInt64) -> Bool {
        let left = data.endIndex - position
        position += Int(min(count, UInt64(left)))
        return count <= UInt64(left)
    }
}

enum Tar {
    /// Long names and pax headers are held in memory, so refuse absurd ones.
    private static let metadataLimit: UInt64 = 1 << 20

    static func isEnd(_ block: [UInt8]) -> Bool { block.count == 512 && block.allSatisfy { $0 == 0 } }

    /// True if the header checksum is right. Very old tars summed signed bytes.
    static func isHeader(_ b: [UInt8]) -> Bool {
        guard b.count == 512, let stored = number(b[148..<156]) else { return false }
        var unsigned = 8 * 32, signed = 8 * 32
        for (i, byte) in b.enumerated() where !(148..<156).contains(i) {
            unsigned += Int(byte)
            signed += Int(Int8(bitPattern: byte))
        }
        return stored == unsigned || stored == signed
    }

    /// `first` is the first block, if the caller has already read it to identify the format.
    static func listing(_ source: ByteSource, first: [UInt8]? = nil, format: String) throws -> ArchiveListing {
        var listing = ArchiveListing(format: format, entries: [])
        do {
            try readEntries(source, first: first, into: &listing.entries)
            if listing.entries.count == ArchiveListing.entryLimit {
                listing.note = "Only the first \(ArchiveListing.entryLimit) entries were read."
            }
        } catch DecompressionLimit.reached {
            listing.note = "This archive is too large to read in full, so only its first entries are listed."
        } catch {
            if listing.entries.isEmpty { throw error }
            listing.note = "\(error) Later entries may be missing."
        }
        return listing
    }

    private static func readEntries(_ source: ByteSource, first: [UInt8]?, into entries: inout [ArchiveEntry]) throws {
        var pending = first
        var longName: String?
        var global: [String: String] = [:], local: [String: String] = [:]

        while entries.count < ArchiveListing.entryLimit {
            let b = try pending ?? source.read(512)
            pending = nil
            if b.isEmpty || isEnd(b) { return }
            guard isHeader(b), let stored = number(b[124..<136]), stored >= 0 else {
                throw ArchiveError.truncated("entry \(entries.count + 1)")
            }
            let type = b[156]
            var size = UInt64(stored)

            if "LKxg".utf8.contains(type) {
                guard size <= metadataLimit else { throw ArchiveError.truncated("entry \(entries.count + 1)") }
                let body = try source.read(Int(size))
                guard body.count == Int(size), try source.skip(padding(size)) else {
                    throw ArchiveError.truncated("entry \(entries.count + 1)")
                }
                switch type {
                case UInt8(ascii: "L"): longName = string(body[...])
                case UInt8(ascii: "x"): local = paxRecords(body)
                case UInt8(ascii: "g"): global.merge(paxRecords(body)) { $1 }
                default: break  // K: a long link target, which isn't shown
                }
                continue
            }

            let pax = global.merging(local) { $1 }
            if let s = pax["size"].flatMap(UInt64.init) { size = s }

            var name = string(b[0..<100])
            // Only POSIX headers have a name prefix; GNU tar keeps other fields there.
            if b[257..<263].elementsEqual("ustar\0".utf8), b[345] != 0 { name = string(b[345..<500]) + "/" + name }
            name = pax["GNU.sparse.name"] ?? pax["path"] ?? longName ?? name
            if type == UInt8(ascii: "5"), !name.hasSuffix("/") { name += "/" }

            // Links, devices, folders and FIFOs have no data, whatever their size field says.
            // A hard link has some only in pax archives.
            if (UInt8(ascii: "2")...UInt8(ascii: "6")).contains(type) || (type == UInt8(ascii: "1") && local.isEmpty) { size = 0 }

            var shownSize = size
            if let real = (pax["GNU.sparse.realsize"] ?? pax["GNU.sparse.size"]).flatMap(UInt64.init) { shownSize = real }
            var moreSparse = false
            if type == UInt8(ascii: "S") {
                if let real = number(b[483..<495]), real >= 0 { shownSize = UInt64(real) }
                moreSparse = b[482] != 0
            }

            let mtime = pax["mtime"].flatMap(Double.init).flatMap { Int64(exactly: $0.rounded(.down)) }
                ?? number(b[136..<148]).map(Int64.init)
            entries.append(ArchiveEntry(name: name, size: shownSize, modified: mtime.flatMap { Timestamp(unix: $0) }))
            longName = nil
            local = [:]

            while moreSparse {  // extra blocks of the old GNU sparse map
                let map = try source.read(512)
                guard map.count == 512 else { throw ArchiveError.truncated("entry \(entries.count)") }
                moreSparse = map[504] != 0
            }
            guard try source.skip(size), try source.skip(padding(size)) else {
                throw ArchiveError.truncated("entry \(entries.count)")
            }
        }
    }

    private static func padding(_ size: UInt64) -> UInt64 { (512 - size % 512) % 512 }

    /// An octal field, or GNU's big-endian binary form when the top bit is set.
    private static func number(_ field: ArraySlice<UInt8>) -> Int? {
        guard let first = field.first else { return nil }
        if first & 0x80 != 0 {
            var value = first & 0x40 != 0 ? -1 : 0
            for (i, byte) in field.enumerated() {
                let digit = i == 0 ? Int(byte & 0x3F) : Int(byte)
                let shifted = value.multipliedReportingOverflow(by: i == 0 ? 64 : 256)
                guard !shifted.overflow else { return nil }
                value = shifted.partialValue | digit
            }
            return value
        }
        let digits = field.drop { $0 == 0x20 }.prefix { $0 != 0 && $0 != 0x20 }
        return digits.isEmpty ? 0 : Int(String(decoding: digits, as: UTF8.self), radix: 8)
    }

    private static func string(_ field: ArraySlice<UInt8>) -> String {
        String(decoding: field.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Records are "length key=value\n", where length counts the whole record.
    private static func paxRecords(_ body: [UInt8]) -> [String: String] {
        var records: [String: String] = [:]
        var rest = body[...]
        while let space = rest.firstIndex(of: 0x20),
              let length = Int(String(decoding: rest[..<space], as: UTF8.self)),
              length > space - rest.startIndex + 1, length <= rest.count {
            let record = rest[(space + 1)..<(rest.startIndex + length - 1)]
            if let equals = record.firstIndex(of: UInt8(ascii: "=")) {
                records[String(decoding: record[..<equals], as: UTF8.self)] =
                    String(decoding: record[(equals + 1)...], as: UTF8.self)
            }
            rest = rest.dropFirst(length)
        }
        return records
    }
}
