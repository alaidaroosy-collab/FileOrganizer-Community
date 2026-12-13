import Foundation

public struct DuplicateGroup: Codable, Sendable, Identifiable {
    public var id: UUID = UUID()
    public var size: Int64
    public var sha256: String
    /// Relative paths, all byte-for-byte identical (full SHA-256 verified).
    public var paths: [String]
}

public enum DuplicateFinder {
    /// size → quick signature → full SHA-256. A group is reported only when the *full* hash matches,
    /// so "identical" always means identical bytes. Zero-byte files are ignored.
    public static func find(root: URL, entries: [FileEntry],
                            progress: ((String, Int, Int) -> Void)? = nil,
                            cancel: (() -> Bool)? = nil) -> [DuplicateGroup] {
        var bySize: [Int64: [FileEntry]] = [:]
        for e in entries where e.size > 0 { bySize[e.size, default: []].append(e) }
        let candidates = bySize.values.filter { $0.count > 1 }.flatMap { $0 }
        let total = candidates.count
        if total == 0 { return [] }

        let lock = NSLock()
        var quick: [String: [FileEntry]] = [:]
        var done = 0
        DispatchQueue.concurrentPerform(iterations: candidates.count) { i in
            if cancel?() == true { return }
            let e = candidates[i]
            let url = root.appendingPathComponent(e.relPath)
            if let sig = try? Hasher.quickSignature(of: url, size: e.size) {
                lock.lock(); quick[sig, default: []].append(e); done += 1; let d = done; lock.unlock()
                if d % 50 == 0 { progress?("مقارنة سريعة", d, total) }
            }
        }
        let stage2 = quick.values.filter { $0.count > 1 }.flatMap { $0 }
        var full: [String: [FileEntry]] = [:]
        var done2 = 0
        DispatchQueue.concurrentPerform(iterations: stage2.count) { i in
            if cancel?() == true { return }
            let e = stage2[i]
            let url = root.appendingPathComponent(e.relPath)
            if let h = try? Hasher.sha256(of: url, cancel: cancel) {
                lock.lock(); full["\(e.size)|\(h)", default: []].append(e); done2 += 1; let d = done2; lock.unlock()
                if d % 20 == 0 { progress?("تحقق كامل SHA-256", d, stage2.count) }
            }
        }
        return full.compactMap { key, es in
            guard es.count > 1 else { return nil }
            let parts = key.split(separator: "|")
            return DuplicateGroup(size: es[0].size, sha256: String(parts[1]), paths: es.map { $0.relPath }.sorted())
        }.sorted { $0.paths[0] < $1.paths[0] }
    }
}
