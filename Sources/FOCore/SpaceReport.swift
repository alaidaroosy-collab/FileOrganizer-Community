import Foundation

/// How much room an operation really gave back — measured on the disk, not guessed.
public struct SpaceReport: Codable, Sendable {
    public var volumeName: String
    public var freeBefore: Int64
    public var freeAfter: Int64
    /// Permanently deleted: space is free at once.
    public var deletedBytes: Int64
    /// In the Trash: freed only when the Trash is emptied.
    public var trashedBytes: Int64
    /// Moved to the review folder: same disk, so nothing is freed until you delete them there.
    public var reviewBytes: Int64
    /// Extra room that copies took.
    public var copiedBytes: Int64

    public var measuredGain: Int64 { freeAfter - freeBefore }
    public var pendingBytes: Int64 { trashedBytes + reviewBytes }

    public init(volumeName: String = "", freeBefore: Int64 = 0, freeAfter: Int64 = 0, deletedBytes: Int64 = 0, trashedBytes: Int64 = 0, reviewBytes: Int64 = 0, copiedBytes: Int64 = 0) {
        self.volumeName = volumeName; self.freeBefore = freeBefore; self.freeAfter = freeAfter
        self.deletedBytes = deletedBytes; self.trashedBytes = trashedBytes; self.reviewBytes = reviewBytes; self.copiedBytes = copiedBytes
    }

    /// Real free space of the disk that holds `url` (not the "purgeable-aware" number Finder promises).
    public static func free(at url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        if let n = v?.volumeAvailableCapacity { return Int64(n) }
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }
    public static func volumeName(of url: URL) -> String { (try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "" }

    public static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
}
