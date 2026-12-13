import Foundation

/// One row of the project schedule table (month → city → initiative).
public struct ScheduleEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var month: Int          // 1...12
    public var day: Int?           // optional day of month
    public var city: String
    public var initiative: String

    public init(month: Int, day: Int? = nil, city: String, initiative: String) {
        self.id = UUID(); self.month = month; self.day = day; self.city = city; self.initiative = initiative
    }
}

public enum PhotoLayout: String, Codable, Sendable {
    /// Keep sub-folders exactly as they were below the unit folder.
    case preserve
    /// Put every photo directly in the photo folder.
    case flat
}

public enum DeletionPolicy: String, Codable, Sendable {
    /// Move to the review folder. Nothing is ever deleted. (default)
    case quarantine
    /// Move to the macOS Trash.
    case trash
    /// Permanently delete (no undo). The way to free space when the disk is full or the Trash is unreliable (exFAT).
    case delete
}

/// Everything that makes one project behave differently from another. Stored as JSON so the same
/// file can travel with the media disk between devices.
public struct Profile: Codable, Sendable {
    public var name: String
    public var version: Int = 1

    /// The folder structure every unit is sorted into (built by the user, or one of the suggestions).
    public var structure: StructureTemplate = .standard
    /// Optional renaming of files.
    public var naming = NamingRule()

    // Convenience: joined path of each primary slot inside a unit.
    public var videoFolder: String { structure.path(for: .video)?.joined(separator: "/") ?? "فيديو" }
    public var photoFolder: String { structure.path(for: .photo)?.joined(separator: "/") ?? "صور" }
    public var audioFolder: String { structure.path(for: .audio)?.joined(separator: "/") ?? "صوت" }
    public var projectFolder: String { structure.path(for: .project)?.joined(separator: "/") ?? "مشروع" }
    public var renderFolder: String { structure.path(for: .render)?.joined(separator: "/") ?? "رندر" }
    public var reviewFolderName = "ملفات مكررة للمراجعة"
    public var montageFolderName = "90 - ملفات المونتاج والمخرجات"

    // Classification.
    public var videoExtensions: Set<String> = ["mp4", "mov", "m4v", "mxf", "mts", "m2ts", "avi", "mkv", "xml", "bim"]
    public var photoExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "tif", "tiff", "arw", "cr2", "cr3", "nef", "dng", "raf", "orf", "rw2", "xmp", "acr"]
    public var audioExtensions: Set<String> = ["wav", "mp3", "aac", "m4a", "aif", "aiff", "flac", "ogg", "snd"]
    public var projectExtensions: Set<String> = ["prproj", "aep", "psd", "ai", "indd", "fcpxml", "drp", "aegraphic", "mogrt", "pdf", "zip"]
    /// Extensions treated as sidecars: they follow the media file with the same stem.
    public var sidecarExtensions: Set<String> = ["xml", "xmp", "acr", "bim"]

    /// Regexes (matched against the file stem) that identify camera / footage clips. Video files
    /// that match none of them are treated as renders (exports) and go to the render folder.
    public var cameraClipPatterns: [String] = [
        "^C\\d{2,}.*$", "^DSC\\d+.*$", "^IMG_\\d+.*$", "^MVI_\\d+.*$", "^GX\\d+.*$", "^GH\\d+.*$", "^GOPR\\d+.*$", "^DJI_\\d+.*$",
        "^life\\d*[-_]\\d+.*$", "^life\\d+_Sub_.*$", "^zve\\d+.*$", "^CLIP_Sub_.*$", "^V\\d+_\\d+_\\d+.*$", "^MOH\\d+_.*$", "^aerial-.*$", "^\\d{8,}$",
    ]
    /// Words that force a video to be a render even if it matches a camera pattern.
    public var renderKeywords: [String] = ["final", "export", "render", "رندر", "المخرج", "نهائي"]

    // Cache / junk (only ever *proposed*, and moved to review — never silently deleted).
    public var cacheExtensions: Set<String> = ["pek", "cfa", "prmf", "prin", "ims", "pkf", "cpk", "tmp"]
    public var cacheFolderNames: Set<String> = ["THMBNL", "_YA_AI_CACHE", "Media Cache", "Media Cache Files", "Peak Files",
                                                "Adobe Premiere Pro Video Previews", "Adobe Premiere Pro Audio Previews", "Thumbnails"]
    public var cacheFolderSuffixes: [String] = [" Masks"]
    public var cacheFileNames: Set<String> = []
    /// System junk that is ignored entirely (never counted, never moved).
    public var junkFileNames: Set<String> = [".DS_Store", "Thumbs.db", "desktop.ini"]

    // Layout.
    public var unitDepth = 1                    // 0 = whole root is one unit, 1 = first-level folders are units (cities)
    /// Wrapper folder names that carry no meaning and are dropped from video/audio paths.
    public var wrapperFolderNames: Set<String> = ["فيديو", "video", "vid", "videos", "clip", "CLIP", "الفيديو"]
    public var preserveVideoSubfolders = true   // nested folders inside video folders are kept as-is
    public var photoLayout: PhotoLayout = .preserve
    public var keepNumbering = true             // never touch the camera number in the file name

    public var maxNameBytes = 240

    // Duplicates & photo curation.
    public var detectExactDuplicates = true
    public var maxPhotosPerUnit = 50
    public var similarPhotoDistance: Float = 0.40    // Vision feature-print distance: same shot 0.07-0.31, different shots 0.68+ (measured)
    public var deletionPolicy: DeletionPolicy = .quarantine
    public var requireVisualMatchForRawRemoval = true

    // Schedule (months / cities / initiatives) — optional, drives label + empty folder creation.
    public var schedule: [ScheduleEntry] = []
    public var monthNames = ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"]

    /// Folders the tool must never enter or touch.
    public var ignoredFolderNames: Set<String> = [".fileorganizer", ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems", ".DocumentRevisions-V100"]
    public var ignoredBundleExtensions: Set<String> = ["fcpbundle", "photoslibrary", "app", "imovielibrary", "lrcat", "lrlibrary"]

    public init(name: String = "مشروع جديد") { self.name = name }

    public static let `default` = Profile()

    public func folder(for category: FileCategory) -> String? {
        switch category {
        case .video: return videoFolder
        case .photo: return photoFolder
        case .audio: return audioFolder
        case .project: return projectFolder
        case .render: return renderFolder
        case .cache, .other: return nil
        }
    }

    public func monthFolderName(_ month: Int) -> String {
        String(format: "%02d - %@", month, monthNames[max(0, min(11, month - 1))])
    }
}

public extension Profile {
    /// Tolerant load: keys missing from an older file keep their default values, unknown keys are ignored.
    static func load(from url: URL) throws -> Profile {
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        var merged = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Profile.default)) as? [String: Any] ?? [:]
        for (k, v) in saved where merged[k] != nil { merged[k] = v }
        return try JSONDecoder().decode(Profile.self, from: JSONSerialization.data(withJSONObject: merged))
    }
    func save(to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try enc.encode(self).write(to: url, options: .atomic)
    }
}
