import Foundation

public struct ScanResult: Sendable {
    public var entries: [FileEntry]
    public var skippedSymlinks: Int
    public var skippedBundles: [String]
    public var unreadable: [String]
    public var junkIgnored: Int = 0
}

public enum Scanner {
    /// Walks `root` and returns every regular file. Never follows symlinks, never enters
    /// ignored folders or macOS package bundles, and reports anything it could not read.
    public static func scan(root: URL, profile: Profile, progress: ((Int) -> Void)? = nil) -> ScanResult {
        let fm = FileManager.default
        var entries: [FileEntry] = []
        var symlinks = 0
        var bundles: [String] = []
        var unreadable: [String] = []
        var junk = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        let rootPath = root.standardizedFileURL.path
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { url, _ in
            unreadable.append(url.path); return true
        }) else { return ScanResult(entries: [], skippedSymlinks: 0, skippedBundles: [], unreadable: [root.path]) }

        for case let url as URL in en {
            let name = url.lastPathComponent
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { unreadable.append(url.path); continue }
            if v.isSymbolicLink == true { symlinks += 1; en.skipDescendants(); continue }
            if v.isDirectory == true {
                if profile.ignoredFolderNames.contains(name) { en.skipDescendants(); continue }
                if profile.ignoredBundleExtensions.contains((name as NSString).pathExtension.lowercased()) {
                    bundles.append(rel(url, rootPath)); en.skipDescendants(); continue
                }
                continue
            }
            guard v.isRegularFile == true else { continue }
            if profile.junkFileNames.contains(name) || name.hasPrefix("._") { junk += 1; continue }
            let r = rel(url, rootPath)
            entries.append(FileEntry(relPath: r, size: Int64(v.fileSize ?? 0),
                                     created: v.creationDate ?? .distantPast,
                                     modified: v.contentModificationDate ?? .distantPast))
            if entries.count % 500 == 0 { progress?(entries.count) }
        }
        progress?(entries.count)
        entries.sort { $0.relPath < $1.relPath }
        return ScanResult(entries: entries, skippedSymlinks: symlinks, skippedBundles: bundles, unreadable: unreadable, junkIgnored: junk)
    }

    private static func rel(_ url: URL, _ rootPath: String) -> String {
        var p = url.standardizedFileURL.path
        if p.hasPrefix(rootPath) { p.removeFirst(rootPath.count) }
        while p.hasPrefix("/") { p.removeFirst() }
        return p
    }
}
