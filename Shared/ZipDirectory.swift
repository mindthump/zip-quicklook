// ZipDirectory.swift
// Reads a zip archive's central directory (no decompression) and returns its entries.
// Handles ZIP64, prepended data (self-extracting archives), UTF-8 and CP437 names,
// and the Info-ZIP Unicode Path and Unix timestamp extra fields.

import Foundation

private enum Sig {
    static let eocd: UInt32 = 0x0605_4B50
    static let zip64Locator: UInt32 = 0x0706_4B50
    static let zip64EOCD: UInt32 = 0x0606_4B50
    static let central: UInt32 = 0x0201_4B50
}

enum ZipDirectory {
    static func listing(_ data: Data) throws -> ArchiveListing {
        let r = Reader(data)

        // Find the end-of-central-directory record: 22 bytes plus a comment of up to 65,535.
        guard r.count >= 22 else { throw ArchiveError.notAnArchive }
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
        guard eocd >= 0 else { throw ArchiveError.notAnArchive }

        guard let diskNumber = r.u16(eocd + 4),
              let cdDisk = r.u16(eocd + 6),
              let count16 = r.u16(eocd + 10),
              let size32 = r.u32(eocd + 12),
              let offset32 = r.u32(eocd + 16),
              let commentLength = r.u16(eocd + 20)
        else { throw ArchiveError.truncated("end record") }

        let commentData = r.bytes(eocd + 22, Int(commentLength)) ?? Data()
        let comment = ZipDirectory.decodeName(commentData, utf8Flag: false)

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
            throw ArchiveError.multiDisk
        }

        // If data was prepended (e.g. a self-extracting stub), the stored offset is too small.
        // Locate the directory from where it ends instead, as unzip does.
        var start = Int(clamping: cdOffset)
        let inferred = cdEnd - Int(clamping: cdSize)
        if r.u32(start) != Sig.central, inferred >= 0, r.u32(inferred) == Sig.central {
            start = inferred
        }

        var entries: [ArchiveEntry] = []
        entries.reserveCapacity(Int(min(entryCount, UInt64(ArchiveListing.entryLimit))))
        var p = start
        while r.u32(p) == Sig.central, entries.count < ArchiveListing.entryLimit {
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
            else { throw ArchiveError.truncated("entry \(entries.count + 1)") }

            var compressed = UInt64(comp32)
            var uncompressed = UInt64(uncomp32)
            var name = ZipDirectory.decodeName(nameData, utf8Flag: flags & 0x0800 != 0)

            // Walk the extra fields for ZIP64 sizes, the Info-ZIP Unicode path and Unix timestamps.
            var utMtime: UInt32?, uxMtime: UInt32?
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
                case 0x5455:  // Extended timestamp: flags(1) mtime(4), UTC
                    if size >= 5, let f = r.u8(body), f & 1 != 0 { utMtime = r.u32(body + 1) }
                case 0x5855:  // Older Info-ZIP Unix field, written by Finder: atime(4) mtime(4), UTC
                    if size >= 8 { uxMtime = r.u32(body + 4) }
                default:
                    break
                }
                e = body + Int(size)
            }

            // Like unzip -l, prefer the UTC timestamp, shown in local time, to the zoneless DOS one.
            let unix = (utMtime ?? uxMtime).flatMap { Timestamp(unix: Int64(Int32(bitPattern: $0))) }

            entries.append(ArchiveEntry(name: name,
                                        size: uncompressed,
                                        compressedSize: compressed,
                                        modified: unix ?? Timestamp(dosDate: date, dosTime: time),
                                        method: methodName(method),
                                        isEncrypted: flags & 0x0001 != 0))
            p = extraEnd + Int(commentLen)
        }

        if entries.isEmpty && entryCount > 0 {
            throw ArchiveError.truncated("central directory not found")
        }
        let note = UInt64(entries.count) < entryCount
            ? "The archive says it holds \(entryCount) entries; only \(entries.count) could be read." : nil
        return ArchiveListing(format: "zip", entries: entries, comment: comment, note: note)
    }

    private static func methodName(_ method: UInt16) -> String {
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
