import Foundation
import CryptoKit

public enum Hasher {
    /// Full SHA-256 of a file, streamed in 4 MB chunks (constant memory, safe for 100 GB files).
    public static func sha256(of url: URL, cancel: (() -> Bool)? = nil) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var sha = SHA256()
        while true {
            if cancel?() == true { throw CancellationError() }
            let data = try h.read(upToCount: 4 * 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            sha.update(data: data)
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Cheap pre-filter: size + first/middle/last 1 MB. Only used to decide *which* files deserve a
    /// full hash — a duplicate is never declared from this value alone.
    public static func quickSignature(of url: URL, size: Int64) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var sha = SHA256()
        sha.update(data: Data("\(size)".utf8))
        let chunk = 1024 * 1024
        var offsets: [UInt64] = [0]
        if size > Int64(chunk * 3) { offsets.append(UInt64(size / 2)); offsets.append(UInt64(size) - UInt64(chunk)) }
        for off in offsets {
            try h.seek(toOffset: off)
            sha.update(data: try h.read(upToCount: chunk) ?? Data())
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
