// ArchiveListing.swift
// The model every parser produces, and the choice of parser from the file's first bytes.

import Foundation

/// A wall-clock date and time, to the minute.
struct Timestamp {
    let year, month, day, hour, minute: Int

    init(dosDate: UInt16, dosTime: UInt16) {
        year = Int(dosDate >> 9) + 1980
        month = Int((dosDate >> 5) & 0x0F)
        day = Int(dosDate & 0x1F)
        hour = Int(dosTime >> 11)
        minute = Int((dosTime >> 5) & 0x3F)
    }

    /// Seconds since 1970 (UTC), shown in local time.
    init?(unix: Int64) {
        var t = time_t(unix), tm = tm()
        guard localtime_r(&t, &tm) != nil else { return nil }
        year = Int(tm.tm_year) + 1900
        month = Int(tm.tm_mon) + 1
        day = Int(tm.tm_mday)
        hour = Int(tm.tm_hour)
        minute = Int(tm.tm_min)
    }

    /// "MM-DD-YYYY", the format unzip -l prints on macOS.
    var dateString: String { String(format: "%02d-%02d-%04d", month, day, year) }
    /// "HH:MM"
    var timeString: String { String(format: "%02d:%02d", hour, minute) }
}

struct ArchiveEntry {
    var name: String  // folders end in "/"
    var size: UInt64
    var compressedSize: UInt64?
    var modified: Timestamp?
    var method: String?
    var isEncrypted = false

    var isDirectory: Bool { name.hasSuffix("/") }
}

struct ArchiveListing {
    /// Maximum number of entries parsed; protects the preview from pathological archives.
    static let entryLimit = 200_000

    var format: String
    var entries: [ArchiveEntry]
    var comment = ""
    /// Shown under the listing when it is incomplete or approximate.
    var note: String?

    // Sizes come from the file, so a damaged archive can overflow the sum; &+ wraps instead of crashing.
    var totalSize: UInt64 { entries.reduce(0) { $0 &+ $1.size } }

    init(format: String, entries: [ArchiveEntry], comment: String = "", note: String? = nil) {
        self.format = format
        self.entries = entries
        self.comment = comment
        self.note = note
    }

    init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let head = [UInt8](data.prefix(512))
        if head.starts(with: SevenZip.magic) {
            self = try SevenZip.listing(data)
        } else if let codec = Compression.allCases.first(where: { head.starts(with: $0.magic) }) {
            self = try codec.listing(data, fileName: url.lastPathComponent)
        } else if Tar.isHeader(head) || (url.pathExtension.lowercased() == "tar" && Tar.isEnd(head)) {
            self = try Tar.listing(DataSource(data), format: "tar")
        } else {
            self = try ZipDirectory.listing(data)
        }
    }
}

enum ArchiveError: Error, CustomStringConvertible {
    case notAnArchive
    case truncated(String)
    case multiDisk
    case encryptedNames
    case unsupported(String)

    var description: String {
        switch self {
        case .notAnArchive: return "No archive directory was found. The file is damaged or isn't a supported archive."
        case .truncated(let what): return "The archive is truncated or damaged (\(what))."
        case .multiDisk: return "Split (multi-disk) archives aren't supported."
        case .encryptedNames: return "The file names in this archive are encrypted, so they can't be listed."
        case .unsupported(let what): return "This archive can't be listed (\(what))."
        }
    }
}

/// Bounds-checked little-endian reads over a Data buffer.
struct Reader {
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
        guard offset >= 0, offset <= count - 2 else { return nil }
        return UInt16(data[base + offset]) | UInt16(data[base + offset + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32? {
        guard offset >= 0, offset <= count - 4 else { return nil }
        var value: UInt32 = 0
        for i in 0..<4 { value |= UInt32(data[base + offset + i]) << (8 * i) }
        return value
    }

    func u64(_ offset: Int) -> UInt64? {
        guard offset >= 0, offset <= count - 8 else { return nil }
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(data[base + offset + i]) << (8 * i) }
        return value
    }

    func bytes(_ offset: Int, _ length: Int) -> Data? {
        guard offset >= 0, length >= 0, offset <= count - length else { return nil }
        return data.subdata(in: (base + offset)..<(base + offset + length))
    }
}
