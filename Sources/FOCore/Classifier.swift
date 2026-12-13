import Foundation

public struct Classification: Sendable {
    public var category: FileCategory
    /// True when the decision is a heuristic the user should double-check (e.g. render vs camera clip).
    public var needsReview: Bool
    public var note: String
}

/// Decides the category of a file. Pure function of (entry, profile, siblings) so it is easy to test.
public struct Classifier {
    let profile: Profile
    private let cameraRegexes: [NSRegularExpression]

    public init(profile: Profile) {
        self.profile = profile
        self.cameraRegexes = profile.cameraClipPatterns.compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    }

    public func isCameraClip(stem: String) -> Bool {
        let r = NSRange(stem.startIndex..., in: stem)
        return cameraRegexes.contains { $0.firstMatch(in: stem, options: [], range: r) != nil }
    }

    public func isCache(_ e: FileEntry) -> Bool {
        if profile.cacheFileNames.contains(e.name) { return true }
        if profile.cacheExtensions.contains(e.ext) { return true }
        for c in e.parentComponents {
            if profile.cacheFolderNames.contains(c) { return true }
            if profile.cacheFolderSuffixes.contains(where: { c.hasSuffix($0) }) { return true }
        }
        return false
    }

    public func classify(_ e: FileEntry) -> Classification {
        if isCache(e) { return .init(category: .cache, needsReview: false, note: "ملف كاش/مؤقت") }
        let ext = e.ext
        if profile.projectExtensions.contains(ext) { return .init(category: .project, needsReview: false, note: "") }
        if profile.audioExtensions.contains(ext) { return .init(category: .audio, needsReview: false, note: "") }
        if profile.photoExtensions.contains(ext) && !profile.videoExtensions.contains(ext) {
            return .init(category: .photo, needsReview: false, note: "")
        }
        if profile.videoExtensions.contains(ext) {
            // Sidecars (xml) follow the video with the same stem – classified by the planner.
            if profile.sidecarExtensions.contains(ext) { return .init(category: .video, needsReview: false, note: "ملف مرافق") }
            let stem = e.stem
            let lower = stem.lowercased()
            let forced = profile.renderKeywords.contains { lower.contains($0.lowercased()) }
            if forced { return .init(category: .render, needsReview: true, note: "الاسم يحوي كلمة مخرَج") }
            if isCameraClip(stem: stem) { return .init(category: .video, needsReview: false, note: "") }
            return .init(category: .render, needsReview: true, note: "الاسم لا يشبه لقطة كاميرا: يُفترض مُرندَراً")
        }
        return .init(category: .other, needsReview: true, note: "امتداد غير معروف: يبقى في مكانه")
    }
}
