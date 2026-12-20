// SevenZip.swift
// Reads a 7z archive's header database (format described in the LZMA SDK's 7zFormat.txt).
// The files themselves are never decompressed, only the header.

import Foundation
import zlib

enum SevenZip {
    static let magic: [UInt8] = [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]
    private static let signatureSize = 32
    private static let headerLimit = 128 << 20

    private enum ID {
        static let end: UInt8 = 0x00, header: UInt8 = 0x01, archiveProperties: UInt8 = 0x02
        static let additionalStreams: UInt8 = 0x03, mainStreams: UInt8 = 0x04, files: UInt8 = 0x05
        static let packInfo: UInt8 = 0x06, unpackInfo: UInt8 = 0x07, subStreams: UInt8 = 0x08
        static let size: UInt8 = 0x09, crc: UInt8 = 0x0A, folder: UInt8 = 0x0B, unpackSize: UInt8 = 0x0C
        static let unpackStreamCount: UInt8 = 0x0D, emptyStream: UInt8 = 0x0E, emptyFile: UInt8 = 0x0F
        static let names: UInt8 = 0x11, modified: UInt8 = 0x14, encodedHeader: UInt8 = 0x17
    }

    private struct Coder {
        var id: UInt64
        var properties: [UInt8] = []

        static let aes: UInt64 = 0x06F1_0701

        var name: String {
            switch id {
            case 0x00: return "Copy"
            case 0x21: return "LZMA2"
            case 0x030101: return "LZMA"
            case 0x030401: return "PPMd"
            case 0x040108: return "Deflate"
            case 0x040109: return "Deflate64"
            case 0x040202: return "BZip2"
            case 0x04F7_1101: return "Zstd"
            case 0x03: return "Delta"
            case 0x04, 0x0303_0103: return "BCJ"
            case 0x0303_011B: return "BCJ2"
            case 0x0A: return "ARM64"
            case Self.aes: return "AES"
            default: return "Method " + String(id, radix: 16)
            }
        }
    }

    private struct Folder {
        var coders: [Coder] = []
        var outputCount = 0
        var mainOutput = 0
        var sizes: [UInt64] = []
        var hasCRC = false
        var streams: [UInt64]?  // sizes of the files packed together in this folder

        var unpackSize: UInt64 { sizes.indices.contains(mainOutput) ? sizes[mainOutput] : 0 }
        var isEncrypted: Bool { coders.contains { $0.id == Coder.aes } }
    }

    private struct Streams {
        var packPosition: UInt64 = 0
        var packSizes: [UInt64] = []
        var folders: [Folder] = []
    }

    static func listing(_ data: Data) throws -> ArchiveListing {
        let r = Reader(data)
        guard let offset = r.u64(12), let size = r.u64(20), let crc = r.u32(28) else {
            throw ArchiveError.truncated("signature header")
        }
        if size == 0 { return ArchiveListing(format: "7z", entries: []) }
        var header = try packed(r, at: offset, size: size)
        guard checksum(header) == crc else { throw ArchiveError.truncated("header checksum") }

        // The header is usually compressed, with a small plain one that says how.
        for _ in 0..<4 {
            var c = Cursor(header)
            switch try c.byte() {
            case ID.header: return try parseHeader(&c)
            case ID.encodedHeader: header = try unpackHeader(r, try parseStreams(&c))
            default: throw ArchiveError.truncated("header")
            }
        }
        throw ArchiveError.truncated("header")
    }

    private static func packed(_ r: Reader, at offset: UInt64, size: UInt64) throws -> Data {
        guard let offset = Int(exactly: offset), let size = Int(exactly: size), offset <= r.count,
              let bytes = r.bytes(offset + signatureSize, size) else { throw ArchiveError.truncated("header") }
        return bytes
    }

    private static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { UInt32(crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)) }
    }

    private static func unpackHeader(_ r: Reader, _ streams: Streams) throws -> Data {
        guard let folder = streams.folders.first, let packSize = streams.packSizes.first else {
            throw ArchiveError.truncated("header")
        }
        if folder.isEncrypted { throw ArchiveError.encryptedNames }
        guard folder.coders.count == 1 else { throw ArchiveError.unsupported("its header uses an unknown compression method") }
        guard folder.unpackSize <= headerLimit else { throw ArchiveError.unsupported("its header is too large") }
        let data = try packed(r, at: streams.packPosition, size: packSize)
        let size = Int(folder.unpackSize), coder = folder.coders[0]
        let result: [UInt8]?
        switch coder.id {
        case 0x00: result = [UInt8](data)
        case 0x21: result = LZMA.decode2(data, size: size)
        case 0x030101: result = LZMA.decode(data, properties: coder.properties, size: size)
        default: throw ArchiveError.unsupported("its header uses \(coder.name) compression")
        }
        guard let result, result.count == size else { throw ArchiveError.truncated("compressed header") }
        return Data(result)
    }

    // MARK: Header structures

    private static func parseHeader(_ c: inout Cursor) throws -> ArchiveListing {
        var streams = Streams()
        while true {
            switch try c.byte() {
            case ID.end: return ArchiveListing(format: "7z", entries: [])
            case ID.archiveProperties:
                while try c.byte() != ID.end { _ = try c.bytes(try c.count()) }
            case ID.additionalStreams: _ = try parseStreams(&c)
            case ID.mainStreams: streams = try parseStreams(&c)
            case ID.files: return try parseFiles(&c, streams)
            default: throw ArchiveError.truncated("header")
            }
        }
    }

    private static func parseStreams(_ c: inout Cursor) throws -> Streams {
        var s = Streams()
        while true {
            switch try c.byte() {
            case ID.end:
                return s
            case ID.packInfo:
                s.packPosition = try c.number()
                let count = try c.count()
                while true {
                    let id = try c.byte()
                    if id == ID.end { break }
                    switch id {
                    case ID.size: s.packSizes = try (0..<count).map { _ in try c.number() }
                    case ID.crc: _ = try c.checksums(count)
                    default: throw ArchiveError.truncated("header")
                    }
                }
            case ID.unpackInfo:
                try parseFolders(&c, into: &s)
            case ID.subStreams:
                try parseSubStreams(&c, &s.folders)
            default:
                throw ArchiveError.truncated("header")
            }
        }
    }

    private static func parseFolders(_ c: inout Cursor, into s: inout Streams) throws {
        guard try c.byte() == ID.folder else { throw ArchiveError.truncated("header") }
        let count = try c.count()
        guard try c.byte() == 0 else { throw ArchiveError.unsupported("its header is stored externally") }
        s.folders = try (0..<count).map { _ in try parseFolder(&c) }
        guard try c.byte() == ID.unpackSize else { throw ArchiveError.truncated("header") }
        for i in s.folders.indices {
            s.folders[i].sizes = try (0..<s.folders[i].outputCount).map { _ in try c.number() }
        }
        var id = try c.byte()
        if id == ID.crc {
            for (i, defined) in try c.checksums(count).enumerated() { s.folders[i].hasCRC = defined }
            id = try c.byte()
        }
        guard id == ID.end else { throw ArchiveError.truncated("header") }
    }

    private static func parseFolder(_ c: inout Cursor) throws -> Folder {
        var folder = Folder()
        var inputs = 0
        for _ in 0..<(try c.count()) {
            let flags = try c.byte()
            var coder = Coder(id: try c.bytes(min(Int(flags & 0x0F), 8)).reduce(0) { $0 << 8 | UInt64($1) })
            if flags & 0x10 != 0 {
                inputs += try c.count()
                folder.outputCount += try c.count()
            } else {
                inputs += 1
                folder.outputCount += 1
            }
            if flags & 0x20 != 0 { coder.properties = [UInt8](try c.bytes(try c.count())) }
            folder.coders.append(coder)
        }
        // Each bond feeds one coder's output to another; the one left over is the folder's own output.
        let bonds = folder.outputCount - 1
        guard bonds >= 0, inputs >= bonds else { throw ArchiveError.truncated("header") }
        var bonded = Set<UInt64>()
        for _ in 0..<bonds {
            _ = try c.number()
            bonded.insert(try c.number())
        }
        folder.mainOutput = (0..<folder.outputCount).first { !bonded.contains(UInt64($0)) } ?? 0
        if inputs - bonds > 1 { for _ in 0..<(inputs - bonds) { _ = try c.number() } }
        return folder
    }

    private static func parseSubStreams(_ c: inout Cursor, _ folders: inout [Folder]) throws {
        var counts = folders.map { _ in 1 }
        var id = try c.byte()
        if id == ID.unpackStreamCount {
            for i in counts.indices { counts[i] = try c.count() }
            id = try c.byte()
        }
        // Only the sizes of all but the last file are stored; the last is what remains.
        for i in folders.indices {
            var sizes: [UInt64] = []
            var left = folders[i].unpackSize
            if counts[i] > 1, id == ID.size {
                for _ in 1..<counts[i] {
                    let size = try c.number()
                    guard size <= left else { throw ArchiveError.truncated("file sizes") }
                    left -= size
                    sizes.append(size)
                }
            }
            if counts[i] > 0 { sizes.append(left) }
            folders[i].streams = sizes
        }
        if id == ID.size { id = try c.byte() }
        while id != ID.end {
            guard id == ID.crc else { throw ArchiveError.truncated("header") }
            let known = zip(folders, counts).reduce(0) { $0 + ($1.1 == 1 && $1.0.hasCRC ? 0 : $1.1) }
            _ = try c.checksums(known)
            id = try c.byte()
        }
    }

    private static func parseFiles(_ c: inout Cursor, _ streams: Streams) throws -> ArchiveListing {
        let count = try c.count()
        var names: [String] = []
        var dates = [Timestamp?](repeating: nil, count: count)
        var emptyStream = [Bool](repeating: false, count: count)
        var emptyFile: [Bool] = []

        while true {
            let id = try c.byte()
            if id == ID.end { break }
            var p = Cursor(try c.bytes(try c.count()))
            switch id {
            case ID.emptyStream:
                emptyStream = try p.bits(count)
            case ID.emptyFile:
                emptyFile = try p.bits(emptyStream.filter { $0 }.count)
            case ID.names:
                guard try p.byte() == 0 else { throw ArchiveError.unsupported("its header is stored externally") }
                names = try p.names(count)
            case ID.modified:
                let defined = try p.definedBits(count)
                guard try p.byte() == 0 else { throw ArchiveError.unsupported("its header is stored externally") }
                for i in 0..<count where defined[i] {
                    // Windows FILETIME: tenths of a microsecond since 1601.
                    dates[i] = Timestamp(unix: Int64(try p.u64() / 10_000_000) - 11_644_473_600)
                }
            default:
                break  // creation and access times, attributes, padding
            }
        }
        guard names.count == count else { throw ArchiveError.truncated("file names") }

        // Files with contents take the folders' streams in order.
        var contents = streams.folders.lazy.flatMap { folder in
            (folder.streams ?? [folder.unpackSize]).lazy.map { (folder: folder, size: $0) }
        }.makeIterator()
        var entries: [ArchiveEntry] = []
        var empties = 0
        for i in 0..<min(count, ArchiveListing.entryLimit) {
            var entry = ArchiveEntry(name: names[i], size: 0, modified: dates[i])
            if emptyStream[i] {
                let isFile = emptyFile.indices.contains(empties) && emptyFile[empties]
                if !isFile && !entry.name.hasSuffix("/") { entry.name += "/" }
                empties += 1
            } else {
                guard let stream = contents.next() else { throw ArchiveError.truncated("file sizes") }
                entry.size = stream.size
                entry.method = stream.folder.coders.map(\.name).joined(separator: " + ")
                entry.isEncrypted = stream.folder.isEncrypted
            }
            entries.append(entry)
        }
        let note = count > entries.count ? "Only the first \(entries.count) of \(count) entries were read." : nil
        return ArchiveListing(format: "7z", entries: entries, note: note)
    }

    // MARK: Primitive reads

    private struct Cursor {
        private let reader: Reader
        private var position = 0

        init(_ data: Data) { reader = Reader(data) }

        mutating func byte() throws -> UInt8 {
            guard let value = reader.u8(position) else { throw ArchiveError.truncated("header") }
            position += 1
            return value
        }

        mutating func u64() throws -> UInt64 {
            guard let value = reader.u64(position) else { throw ArchiveError.truncated("header") }
            position += 8
            return value
        }

        mutating func bytes(_ count: Int) throws -> Data {
            guard let value = reader.bytes(position, count) else { throw ArchiveError.truncated("header") }
            position += count
            return value
        }

        /// A variable-length number: the leading 1 bits of the first byte say how many bytes follow.
        mutating func number() throws -> UInt64 {
            let first = try byte()
            var mask: UInt8 = 0x80
            var value: UInt64 = 0
            for i in 0..<8 {
                if first & mask == 0 { return value | UInt64(first & (mask - 1)) << (8 * i) }
                value |= UInt64(try byte()) << (8 * i)
                mask >>= 1
            }
            return value
        }

        /// A number of things that each take up space in the header, so it can't exceed the header's size.
        mutating func count() throws -> Int {
            let value = try number()
            guard value <= UInt64(reader.count) else { throw ArchiveError.truncated("header") }
            return Int(value)
        }

        mutating func bits(_ count: Int) throws -> [Bool] {
            let packed = [UInt8](try bytes((count + 7) / 8))
            return (0..<count).map { packed[$0 / 8] & (0x80 >> ($0 % 8)) != 0 }
        }

        /// A bit per item, or a single byte meaning "all of them".
        mutating func definedBits(_ count: Int) throws -> [Bool] {
            guard count <= reader.count * 8 else { throw ArchiveError.truncated("header") }
            return try byte() != 0 ? [Bool](repeating: true, count: count) : try bits(count)
        }

        /// Skips CRCs and returns which items have one.
        mutating func checksums(_ count: Int) throws -> [Bool] {
            let defined = try definedBits(count)
            _ = try bytes(4 * defined.filter { $0 }.count)
            return defined
        }

        /// NUL-terminated UTF-16 strings.
        mutating func names(_ count: Int) throws -> [String] {
            var result: [String] = []
            var units: [UInt16] = []
            while result.count < count {
                guard let unit = reader.u16(position) else { throw ArchiveError.truncated("file names") }
                position += 2
                if unit == 0 {
                    result.append(String(decoding: units, as: UTF16.self))
                    units.removeAll(keepingCapacity: true)
                } else {
                    units.append(unit)
                }
            }
            return result
        }
    }
}
