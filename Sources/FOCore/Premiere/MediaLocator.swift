import Foundation

/// Finds the current location of media a project can no longer reach, using the file name and the
/// modification time Premiere recorded (`CCFileModTime`). A name alone is never enough.
public struct MediaLocator {
    public struct Candidate { public var url: URL; public var modified: Date; public var size: Int64 }
    public enum Match { case found(URL), ambiguous([URL]), nameOnly([URL]), notFound }

    var byName: [String: [Candidate]] = [:]

    public init(searchRoots: [URL], ignoredFolders: Set<String> = [".fileorganizer", ".Trashes", ".Spotlight-V100", ".fseventsd"]) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey, .isDirectoryKey]
        for root in searchRoots {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants]) else { continue }
            for case let u as URL in en {
                if ignoredFolders.contains(u.lastPathComponent) { en.skipDescendants(); continue }
                guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
                let c = Candidate(url: u, modified: v.contentModificationDate ?? .distantPast, size: Int64(v.fileSize ?? 0))
                for k in MediaLocator.keys(for: u.lastPathComponent) { byName[k, default: []].append(c) }
            }
        }
    }

    /// "C0816.MP4" is also found as "حائل - يوم الأسرة - C0816.MP4" (the renamed form).
    static func keys(for name: String) -> Set<String> {
        var k: Set<String> = [name.lowerNFC]
        if let r = name.range(of: " - ", options: .backwards) { k.insert(String(name[r.upperBound...]).lowerNFC) }
        return k
    }

    public func locate(originalPath: String, modTime: Date?) -> Match {
        let name = (originalPath as NSString).lastPathComponent.lowerNFC
        let cands = (byName[name] ?? []).filter { MediaLocator.keys(for: $0.url.lastPathComponent).contains(name) }
        guard !cands.isEmpty else { return .notFound }
        guard let t = modTime else { return .nameOnly(cands.map { $0.url }) }
        let exact = cands.filter { abs($0.modified.timeIntervalSince(t)) < 2 }
        let unique = Dictionary(grouping: exact, by: { $0.url.standardizedFileURL.path }).values.compactMap { $0.first }
        switch unique.count {
        case 0: return .nameOnly(cands.map { $0.url })
        case 1: return .found(unique[0].url)
        default:
            // identical copies in several places: prefer one that is not in the review folder, shortest path
            let sorted = unique.sorted { ($0.url.path.contains("مراجعة") ? 1 : 0, $0.url.path.count) < ($1.url.path.contains("مراجعة") ? 1 : 0, $1.url.path.count) }
            return .ambiguous(sorted.map { $0.url })
        }
    }
}
