// Compression.swift
// gzip, bzip2 and xz files: lists the tar inside, or the single compressed file.

import CBzip2
import Compression
import Foundation
import zlib

enum Compression: CaseIterable {
    case gzip, bzip2, xz

    var magic: [UInt8] {
        switch self {
        case .gzip: return [0x1F, 0x8B]
        case .bzip2: return Array("BZh".utf8)
        case .xz: return [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
        }
    }

    func makeDecoder() throws -> Decoder {
        switch self {
        case .gzip: return try GzipDecoder()
        case .bzip2: return try Bzip2Decoder()
        case .xz: return try XZDecoder()
        }
    }

    func listing(_ data: Data, fileName: String) throws -> ArchiveListing {
        let source = DecompressedSource(data, self)
        var note: String?
        var head: [UInt8] = []
        do { head = try source.read(512) } catch { note = "\(error)" }
        if Tar.isHeader(head) { return try Tar.listing(source, first: head, format: "tar (\(self))") }

        // Not a tar: one compressed file. Only gzip records its name and date.
        var entry = ArchiveEntry(name: (fileName as NSString).deletingPathExtension, size: 0,
                                 compressedSize: UInt64(data.count), method: "\(self)")
        if self == .gzip { readGzipHeader(data, into: &entry) }
        if note == nil {
            do {
                try source.skipToEnd()
            } catch DecompressionLimit.reached {
                note = "This file is too large to unpack for a preview; its real size is larger than shown."
            } catch {
                note = "\(error)"
            }
        }
        entry.size = source.produced
        // The last four bytes of a gzip file hold its size modulo 2^32.
        if self == .gzip, note != nil, source.hitLimit, let size = Reader(data).u32(data.count - 4) {
            entry.size = UInt64(size)
            note = "The size comes from the end of the gzip file and is wrong if the file is 4 GB or larger."
        }
        return ArchiveListing(format: "\(self)", entries: [entry], note: note)
    }

    private func readGzipHeader(_ data: Data, into entry: inout ArchiveEntry) {
        let r = Reader(data)
        guard let flags = r.u8(3), let mtime = r.u32(4) else { return }
        if mtime != 0 { entry.modified = Timestamp(unix: Int64(mtime)) }
        guard flags & 0x08 != 0 else { return }
        var start = 10
        if flags & 0x04 != 0 { start += 2 + Int(r.u16(10) ?? 0) }
        let name = data.dropFirst(start).prefix(1024).prefix { $0 != 0 }
        if !name.isEmpty { entry.name = String(data: name, encoding: .utf8) ?? String(data: name, encoding: .isoLatin1)! }
    }
}

enum DecompressionLimit: Error { case reached }

/// The decompressed contents of a file, produced as they are read.
final class DecompressedSource: ByteSource {
    /// A preview has to appear quickly, and a small file can unpack to an enormous one.
    private static let byteLimit: UInt64 = 2 << 30
    private static let timeLimit: TimeInterval = 5

    private let data: Data
    private let format: Compression
    private let deadline = Date(timeIntervalSinceNow: timeLimit)
    private var decoder: Decoder?
    private var consumed = 0
    private var buffer = [UInt8](repeating: 0, count: 1 << 18)
    private var available = 0..<0
    private(set) var produced: UInt64 = 0
    private(set) var hitLimit = false

    init(_ data: Data, _ format: Compression) {
        self.data = data
        self.format = format
    }

    func read(_ count: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        while out.count < count {
            if available.isEmpty, try !refill() { break }
            let part = available.prefix(count - out.count)
            out += buffer[part]
            available = part.upperBound..<available.upperBound
        }
        return out
    }

    func skip(_ count: UInt64) throws -> Bool {
        var left = count
        while left > 0 {
            if available.isEmpty, try !refill() { return false }
            let step = Int(min(left, UInt64(available.count)))
            available = (available.lowerBound + step)..<available.upperBound
            left -= UInt64(step)
        }
        return true
    }

    func skipToEnd() throws { while try refill() {} }

    /// Decompresses the next stretch into the buffer; false at the end of the file.
    private func refill() throws -> Bool {
        if produced >= Self.byteLimit || Date() > deadline {
            hitLimit = true
            throw DecompressionLimit.reached
        }
        while true {
            if decoder == nil {
                // Files can be several compressed streams end to end; anything else that follows is padding.
                let rest = data.dropFirst(consumed)
                let next = format == .xz ? rest.drop { $0 == 0 } : rest
                guard next.starts(with: format.magic) else { return false }
                consumed = next.startIndex - data.startIndex
                decoder = try format.makeDecoder()
            }
            let inputCount = min(data.count - consumed, 1 << 20)
            let isLast = consumed + inputCount == data.count
            let step = try data.withUnsafeBytes { input in
                try buffer.withUnsafeMutableBufferPointer { output in
                    try decoder!.decode(UnsafeRawBufferPointer(rebasing: input[consumed..<(consumed + inputCount)]),
                                        into: output, isLast: isLast)
                }
            }
            consumed += step.used
            produced += UInt64(step.made)
            available = 0..<step.made
            if step.ended { decoder = nil }
            if step.made > 0 { return true }
            if !step.ended && step.used == 0 { throw ArchiveError.truncated("compressed data") }
        }
    }
}

struct DecoderStep {
    let used: Int
    let made: Int
    let ended: Bool
}

protocol Decoder: AnyObject {
    func decode(_ input: UnsafeRawBufferPointer, into output: UnsafeMutableBufferPointer<UInt8>, isLast: Bool) throws -> DecoderStep
}

private final class GzipDecoder: Decoder {
    // On the heap because zlib keeps a pointer back to it.
    private let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)

    init() throws {
        stream.initialize(to: z_stream())
        // 15 is the largest window; +16 expects a gzip header.
        guard inflateInit2_(stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw ArchiveError.unsupported("gzip couldn't start")
        }
    }

    deinit {
        inflateEnd(stream)
        stream.deallocate()
    }

    func decode(_ input: UnsafeRawBufferPointer, into output: UnsafeMutableBufferPointer<UInt8>, isLast: Bool) throws -> DecoderStep {
        stream.pointee.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
        stream.pointee.avail_in = UInt32(input.count)
        stream.pointee.next_out = output.baseAddress
        stream.pointee.avail_out = UInt32(output.count)
        let status = inflate(stream, Z_NO_FLUSH)
        guard [Z_OK, Z_STREAM_END, Z_BUF_ERROR].contains(status) else { throw ArchiveError.truncated("compressed data") }
        return DecoderStep(used: input.count - Int(stream.pointee.avail_in),
                           made: output.count - Int(stream.pointee.avail_out), ended: status == Z_STREAM_END)
    }
}

private final class Bzip2Decoder: Decoder {
    // On the heap because libbz2 keeps a pointer back to it.
    private let stream = UnsafeMutablePointer<bz_stream>.allocate(capacity: 1)

    init() throws {
        stream.initialize(to: bz_stream())
        guard BZ2_bzDecompressInit(stream, 0, 0) == BZ_OK else { throw ArchiveError.unsupported("bzip2 couldn't start") }
    }

    deinit {
        BZ2_bzDecompressEnd(stream)
        stream.deallocate()
    }

    func decode(_ input: UnsafeRawBufferPointer, into output: UnsafeMutableBufferPointer<UInt8>, isLast: Bool) throws -> DecoderStep {
        stream.pointee.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: CChar.self).baseAddress)
        stream.pointee.avail_in = UInt32(input.count)
        return try output.withMemoryRebound(to: CChar.self) { out in
            stream.pointee.next_out = out.baseAddress
            stream.pointee.avail_out = UInt32(out.count)
            let status = BZ2_bzDecompress(stream)
            guard status == BZ_OK || status == BZ_STREAM_END else { throw ArchiveError.truncated("compressed data") }
            return DecoderStep(used: input.count - Int(stream.pointee.avail_in),
                               made: out.count - Int(stream.pointee.avail_out), ended: status == BZ_STREAM_END)
        }
    }
}

private final class XZDecoder: Decoder {
    private let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)

    init() throws {
        // Apple's COMPRESSION_LZMA reads the xz container.
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK else {
            throw ArchiveError.unsupported("xz couldn't start")
        }
    }

    deinit {
        compression_stream_destroy(stream)
        stream.deallocate()
    }

    func decode(_ input: UnsafeRawBufferPointer, into output: UnsafeMutableBufferPointer<UInt8>, isLast: Bool) throws -> DecoderStep {
        guard let next = input.bindMemory(to: UInt8.self).baseAddress, let out = output.baseAddress else {
            throw ArchiveError.truncated("compressed data")
        }
        stream.pointee.src_ptr = next
        stream.pointee.src_size = input.count
        stream.pointee.dst_ptr = out
        stream.pointee.dst_size = output.count
        let status = compression_stream_process(stream, isLast ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
        guard status != COMPRESSION_STATUS_ERROR else { throw ArchiveError.truncated("compressed data") }
        return DecoderStep(used: input.count - stream.pointee.src_size,
                           made: output.count - stream.pointee.dst_size, ended: status == COMPRESSION_STATUS_END)
    }
}
