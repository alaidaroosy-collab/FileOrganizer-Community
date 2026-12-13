import Foundation
import Compression

public enum GzipError: Error, LocalizedError {
    case notGzip, corrupt(String), compressFailed
    public var errorDescription: String? {
        switch self {
        case .notGzip: return "ليس ملف gzip"
        case .corrupt(let s): return "ملف مضغوط تالف: \(s)"
        case .compressFailed: return "تعذّر الضغط"
        }
    }
}

/// Minimal gzip (RFC 1952) reader/writer on top of Apple's Compression framework (raw DEFLATE).
/// Premiere `.prproj` files are gzip-compressed XML.
public enum Gzip {
    public static func decompress(_ d: Data) throws -> Data {
        let b = [UInt8](d)
        guard b.count > 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { throw GzipError.notGzip }
        let flg = b[3]
        var pos = 10
        if flg & 4 != 0 { guard pos + 2 <= b.count else { throw GzipError.corrupt("رأس") }; pos += 2 + Int(b[pos]) + Int(b[pos + 1]) << 8 }
        if flg & 8 != 0 { while pos < b.count && b[pos] != 0 { pos += 1 }; pos += 1 }
        if flg & 16 != 0 { while pos < b.count && b[pos] != 0 { pos += 1 }; pos += 1 }
        if flg & 2 != 0 { pos += 2 }
        guard pos < b.count - 8 else { throw GzipError.corrupt("رأس") }
        let t = b.count - 8
        let expCRC = UInt32(b[t]) | UInt32(b[t + 1]) << 8 | UInt32(b[t + 2]) << 16 | UInt32(b[t + 3]) << 24
        let expLen = UInt32(b[t + 4]) | UInt32(b[t + 5]) << 8 | UInt32(b[t + 6]) << 16 | UInt32(b[t + 7]) << 24
        let out = try run(Array(b[pos..<t]), operation: COMPRESSION_STREAM_DECODE)
        if UInt32(truncatingIfNeeded: out.count) != expLen { throw GzipError.corrupt("الطول لا يطابق") }
        if CRC32.checksum(out) != expCRC { throw GzipError.corrupt("CRC لا يطابق") }
        return out
    }

    public static func compress(_ d: Data) throws -> Data {
        let deflated = try run([UInt8](d), operation: COMPRESSION_STREAM_ENCODE)
        var out = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0x03])   // no flags, no mtime, OS = Unix
        out.append(deflated)
        let crc = CRC32.checksum(d), len = UInt32(truncatingIfNeeded: d.count)
        for v in [crc, len] { out.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24 & 0xff)]) }
        return out
    }

    private static func run(_ src: [UInt8], operation: compression_stream_operation) throws -> Data {
        var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
                                        src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
        guard compression_stream_init(&stream, operation, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw GzipError.compressFailed }
        defer { compression_stream_destroy(&stream) }
        let cap = 1 << 20
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
        defer { dst.deallocate() }
        var out = Data()
        try src.withUnsafeBufferPointer { buf in
            stream.src_ptr = buf.baseAddress ?? UnsafePointer<UInt8>(bitPattern: 1)!
            stream.src_size = buf.count
            while true {
                stream.dst_ptr = dst; stream.dst_size = cap
                let st = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                out.append(dst, count: cap - stream.dst_size)
                if st == COMPRESSION_STATUS_END { break }
                if st == COMPRESSION_STATUS_ERROR { throw GzipError.corrupt("بيانات مضغوطة تالفة") }
                if st == COMPRESSION_STATUS_OK && stream.src_size == 0 && stream.dst_size == cap { throw GzipError.corrupt("نهاية غير متوقعة") }
            }
        }
        return out
    }
}

public enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public static func checksum(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        d.withUnsafeBytes { raw in for byte in raw.bindMemory(to: UInt8.self) { c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) } }
        return c ^ 0xFFFFFFFF
    }
}
