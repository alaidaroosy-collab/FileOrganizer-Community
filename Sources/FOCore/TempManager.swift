import Foundation

/// Owns every temporary file the app creates (thumbnails, PDF assembly). Nothing is written next to the
/// media; everything lives in the user caches folder and is size-capped and self-cleaning.
public final class TempManager: @unchecked Sendable {
    public static let shared = TempManager()
    public let cacheDir: URL
    public let maxBytes: Int64 = 600 * 1024 * 1024
    private let fm = FileManager.default

    init() {
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        cacheDir = base.appendingPathComponent("FileOrganizer", isDirectory: true)
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    public var thumbsDir: URL { let d = cacheDir.appendingPathComponent("thumbs", isDirectory: true); try? fm.createDirectory(at: d, withIntermediateDirectories: true); return d }

    /// A private scratch folder for one job; removed by `finish`.
    public func makeJobDir(_ name: String) -> URL {
        let d = fm.temporaryDirectory.appendingPathComponent("FileOrganizer-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    public func finish(_ dir: URL) { try? fm.removeItem(at: dir) }

    /// Called at launch: drops stale job folders (older than a day) and trims the thumbnail cache (oldest first).
    public func housekeeping() {
        if let items = try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for u in items where u.lastPathComponent.hasPrefix("FileOrganizer-") {
                let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if Date().timeIntervalSince(d) > 86400 { try? fm.removeItem(at: u) }
            }
        }
        trim()
    }

    public func cacheSize() -> Int64 { sizeOf(thumbsDir) }

    public func clearAll() { try? fm.removeItem(at: thumbsDir) }

    func trim() {
        var files: [(URL, Date, Int64)] = []
        if let en = fm.enumerator(at: thumbsDir, includingPropertiesForKeys: [.contentAccessDateKey, .fileSizeKey]) {
            for case let u as URL in en {
                let v = try? u.resourceValues(forKeys: [.contentAccessDateKey, .fileSizeKey])
                files.append((u, v?.contentAccessDate ?? .distantPast, Int64(v?.fileSize ?? 0)))
            }
        }
        var total = files.reduce(0) { $0 + $1.2 }
        guard total > maxBytes else { return }
        for f in files.sorted(by: { $0.1 < $1.1 }) { try? fm.removeItem(at: f.0); total -= f.2; if total < maxBytes * 8 / 10 { break } }
    }

    private func sizeOf(_ d: URL) -> Int64 {
        var t: Int64 = 0
        if let en = fm.enumerator(at: d, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let u as URL in en { t += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        return t
    }
}
