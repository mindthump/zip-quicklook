// ZipDirectory.swift
// Reads a zip archive's central directory (no decompression) and returns its entries.
// Handles ZIP64, prepended data (self-extracting archives), UTF-8 and CP437 names,
// and the Info-ZIP Unicode Path extra field.

import Foundation

struct ZipEntry {
    let name: String
    let uncompressedSize: UInt64
    let compressedSize: UInt64
    let method: UInt16
    let flags: UInt16
    let dosDate: UInt16
    let dosTime: UInt16

    var isDirectory: Bool { name.hasSuffix("/") }
    var isEncrypted: Bool { flags & 0x0001 != 0 }

    /// "MM-DD-YYYY", the format unzip -l prints on macOS.
    var dateString: String {
        let day = Int(dosDate & 0x1F)
        let month = Int((dosDate >> 5) & 0x0F)
        let year = Int(dosDate >> 9) + 1980
        return String(format: "%02d-%02d-%04d", month, day, year)
    }

    /// "HH:MM"
    var timeString: String {
        let hour = Int(dosTime >> 11)
        let minute = Int((dosTime >> 5) & 0x3F)
        return String(format: "%02d:%02d", hour, minute)
    }

    var methodName: String {
        switch method {
        case 0: return "Stored"
        case 8: return "Deflate"
        case 9: return "Deflate64"
        case 12: return "BZip2"
        case 14: return "LZMA"
        case 93: return "Zstd"
        case 95: return "XZ"
        case 99: return "AES"
        default: return "Method \(method)"
        }
    }
}

struct ZipDirectory {
    let entries: [ZipEntry]
    let comment: String
    /// Entry count claimed by the end-of-central-directory record.
    let declaredCount: UInt64

    var totalUncompressed: UInt64 { entries.reduce(0) { $0 + $1.uncompressedSize } }
    var totalCompressed: UInt64 { entries.reduce(0) { $0 + $1.compressedSize } }
}

enum ZipError: Error, CustomStringConvertible {
    case notAZip
    case truncated(String)
    case multiDisk

    var description: String {
        switch self {
        case .notAZip: return "No zip end-of-central-directory record was found."
        case .truncated(let what): return "The archive is truncated or damaged (\(what))."
        case .multiDisk: return "Split (multi-disk) archives aren't supported."
        }
    }
}

/// Bounds-checked little-endian reads over a Data buffer.
private struct Reader {
    let data: Data
    let base: Int

    init(_ data: Data) {
        self.data = data
        self.base = data.startIndex
    }

    var count: Int { data.count }

    func u8(_ offset: Int) -> UInt8? {
        guard offset >= 0, offset < count else { return nil }
        return data[base + offset]
    }

    func u16(_ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        return UInt16(data[base + offset]) | UInt16(data[base + offset + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        var value: UInt32 = 0
        for i in 0..<4 { value |= UInt32(data[base + offset + i]) << (8 * i) }
        return value
    }

    func u64(_ offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= count else { return nil }
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(data[base + offset + i]) << (8 * i) }
        return value
    }

    func bytes(_ offset: Int, _ length: Int) -> Data? {
        guard offset >= 0, length >= 0, offset + length <= count else { return nil }
        return data.subdata(in: (base + offset)..<(base + offset + length))
    }
}

private enum Sig {
    static let eocd: UInt32 = 0x0605_4B50
    static let zip64Locator: UInt32 = 0x0706_4B50
    static let zip64EOCD: UInt32 = 0x0606_4B50
    static let central: UInt32 = 0x0201_4B50
}

extension ZipDirectory {
    /// Maximum number of entries parsed; protects the preview from pathological archives.
    static let entryLimit = 200_000

    init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        try self.init(data: data)
    }

    init(data: Data) throws {
        let r = Reader(data)

        // Find the end-of-central-directory record: 22 bytes plus a comment of up to 65,535.
        guard r.count >= 22 else { throw ZipError.notAZip }
        var eocd = -1
        let lowest = max(0, r.count - 22 - 0xFFFF)
        var pos = r.count - 22
        while pos >= lowest {
            if r.u32(pos) == Sig.eocd,
               let commentLength = r.u16(pos + 20),
               pos + 22 + Int(commentLength) <= r.count {
                eocd = pos
                break
            }
            pos -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }

        guard let diskNumber = r.u16(eocd + 4),
              let cdDisk = r.u16(eocd + 6),
              let count16 = r.u16(eocd + 10),
              let size32 = r.u32(eocd + 12),
              let offset32 = r.u32(eocd + 16),
              let commentLength = r.u16(eocd + 20)
        else { throw ZipError.truncated("end record") }

        let commentData = r.bytes(eocd + 22, Int(commentLength)) ?? Data()
        self.comment = ZipDirectory.decodeName(commentData, utf8Flag: false)

        var entryCount = UInt64(count16)
        var cdSize = UInt64(size32)
        var cdOffset = UInt64(offset32)
        var cdEnd = eocd  // where the central directory is expected to end

        // ZIP64: the locator sits immediately before the classic EOCD record.
        if eocd >= 20, r.u32(eocd - 20) == Sig.zip64Locator,
           let z64Offset = r.u64(eocd - 20 + 8) {
            var z64 = Int(clamping: z64Offset)
            if r.u32(z64) != Sig.zip64EOCD {
                // Prepended data shifts everything; the zip64 record should be just before the locator.
                z64 = eocd - 20 - 56
            }
            if r.u32(z64) == Sig.zip64EOCD,
               let n = r.u64(z64 + 32), let s = r.u64(z64 + 40), let o = r.u64(z64 + 48) {
                entryCount = n
                cdSize = s
                cdOffset = o
                cdEnd = z64
            }
        } else if diskNumber != 0 || cdDisk != 0 {
            throw ZipError.multiDisk
        }
        self.declaredCount = entryCount

        // If data was prepended (e.g. a self-extracting stub), the stored offset is too small.
        // Locate the directory from where it ends instead, as unzip does.
        var start = Int(clamping: cdOffset)
        let inferred = cdEnd - Int(clamping: cdSize)
        if r.u32(start) != Sig.central, inferred >= 0, r.u32(inferred) == Sig.central {
            start = inferred
        }

        var entries: [ZipEntry] = []
        entries.reserveCapacity(Int(min(entryCount, UInt64(ZipDirectory.entryLimit))))
        var p = start
        while r.u32(p) == Sig.central, entries.count < ZipDirectory.entryLimit {
            guard let flags = r.u16(p + 8),
                  let method = r.u16(p + 10),
                  let time = r.u16(p + 12),
                  let date = r.u16(p + 14),
                  let comp32 = r.u32(p + 20),
                  let uncomp32 = r.u32(p + 24),
                  let nameLength = r.u16(p + 28),
                  let extraLength = r.u16(p + 30),
                  let commentLen = r.u16(p + 32),
                  let nameData = r.bytes(p + 46, Int(nameLength))
            else { throw ZipError.truncated("entry \(entries.count + 1)") }

            var compressed = UInt64(comp32)
            var uncompressed = UInt64(uncomp32)
            var name = ZipDirectory.decodeName(nameData, utf8Flag: flags & 0x0800 != 0)

            // Walk the extra fields for ZIP64 sizes and the Info-ZIP Unicode path.
            var e = p + 46 + Int(nameLength)
            let extraEnd = e + Int(extraLength)
            while e + 4 <= extraEnd {
                guard let id = r.u16(e), let size = r.u16(e + 2) else { break }
                let body = e + 4
                if body + Int(size) > extraEnd { break }
                switch id {
                case 0x0001:  // ZIP64 extended information
                    var q = body
                    if uncomp32 == 0xFFFF_FFFF, q + 8 <= body + Int(size), let v = r.u64(q) {
                        uncompressed = v; q += 8
                    }
                    if comp32 == 0xFFFF_FFFF, q + 8 <= body + Int(size), let v = r.u64(q) {
                        compressed = v
                    }
                case 0x7075:  // Info-ZIP Unicode Path: version(1) crc32(4) utf8-name
                    if size > 5, r.u8(body) == 1,
                       let utf8 = r.bytes(body + 5, Int(size) - 5),
                       let s = String(data: utf8, encoding: .utf8) {
                        name = s
                    }
                default:
                    break
                }
                e = body + Int(size)
            }

            entries.append(ZipEntry(name: name,
                                    uncompressedSize: uncompressed,
                                    compressedSize: compressed,
                                    method: method,
                                    flags: flags,
                                    dosDate: date,
                                    dosTime: time))
            p = extraEnd + Int(commentLen)
        }

        if entries.isEmpty && entryCount > 0 {
            throw ZipError.truncated("central directory not found")
        }
        self.entries = entries
    }

    /// Names are UTF-8 when flagged; otherwise try UTF-8 (macOS Archive Utility omits the flag),
    /// then fall back to the original IBM PC code page 437.
    static func decodeName(_ data: Data, utf8Flag: Bool) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        #if canImport(Darwin)
        let cp437 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
        if let s = String(data: data, encoding: cp437) { return s }
        #endif
        return String(decoding: data, as: UTF8.self)
    }
}
