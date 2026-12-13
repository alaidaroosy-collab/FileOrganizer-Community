import Foundation
import UniformTypeIdentifiers

/// The six fixed sections of Downloads, in display order.
public enum AutoSection: String, CaseIterable, Codable, Sendable {
    case audio, image, video, documents, zip, general

    public var folderName: String {
        switch self {
        case .audio: return "01 - الصوت"
        case .image: return "02 - الصورة"
        case .video: return "03 - الفيديو"
        case .documents: return "04 - مستندات"
        case .zip: return "05 - ملفات ZIP"
        case .general: return "06 - عام"
        }
    }
    /// Names used by the previous sorter / by hand; matched so existing content is reused, not duplicated.
    public var legacyNames: [String] {
        switch self {
        case .audio: return ["الصوت"]
        case .image: return ["الصورة"]
        case .video: return ["الفيديو"]
        case .documents: return ["مستندات"]
        case .zip: return []
        case .general: return ["عام"]
        }
    }
}

public enum AutoClassifier {
    /// Named explicitly by the user: these win over every other rule.
    static let generalFirst: Set<String> = ["dmg", "gz", "gzip", "html", "htm", "gsx", "jsx", "xml"]
    static let audio: Set<String> = ["mp3", "wav", "aac", "m4a", "flac", "ogg", "oga", "opus", "aiff", "aif", "aifc", "wma", "caf", "amr", "mid", "midi", "mp2", "ac3", "dts", "alac", "ape", "wv", "m4b", "au", "m4r", "weba"]
    static let image: Set<String> = ["jpg", "jpeg", "jpe", "png", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "svg", "ico", "icns", "avif", "jxl", "psd", "exr", "tga", "dds",
                                     "raw", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "dng", "orf", "rw2", "raf", "srw", "pef", "rwl", "3fr", "erf", "kdc", "mrw", "x3f"]
    static let video: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "webm", "flv", "wmv", "mpg", "mpeg", "mpe", "mts", "m2ts", "mxf", "3gp", "3g2", "vob", "ogv", "r3d", "braw", "f4v", "asf", "rm", "rmvb", "divx", "qt"]
    static let documents: Set<String> = ["pdf", "doc", "docx", "docm", "dot", "dotx", "xls", "xlsx", "xlsm", "xlsb", "xlt", "xltx", "csv", "tsv", "ppt", "pptx", "pptm", "pps", "ppsx", "pot", "potx",
                                         "odt", "ods", "odp", "txt", "rtf", "rtfd", "md", "markdown", "pages", "numbers", "key", "epub", "mobi", "azw3", "tex", "wps", "pub", "xps", "oxps", "log"]

    public static func section(forExtension ext: String) -> AutoSection {
        let e = ext.lowercased()
        if generalFirst.contains(e) { return .general }
        if e == "zip" { return .zip }
        if audio.contains(e) { return .audio }
        if image.contains(e) { return .image }
        if video.contains(e) { return .video }
        if documents.contains(e) { return .documents }
        // unknown extension: ask the system what kind of file it is
        if !e.isEmpty, let t = UTType(filenameExtension: e) {
            if t.conforms(to: .audio) { return .audio }
            if t.conforms(to: .image) { return .image }
            if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        }
        return .general
    }

    /// Browser / downloader temporary files: never touched until they become real files.
    public static let partialExtensions: Set<String> = ["crdownload", "download", "part", "partial", "opdownload", "tmp", "aria2", "!qb", "filepart", "downloading"]
    public static func isPartial(_ name: String) -> Bool { partialExtensions.contains((name as NSString).pathExtension.lowercased()) }
}

public enum DocumentsDestination: String, Codable, Sendable { case documentsSection, generalSection }

/// Everything the user can tune. Durations default to what was asked for.
public struct AutoConfig: Codable, Sendable, Equatable {
    public var enabled = true
    public var paused = false
    public var screenshotsFolderName = "لقطات الشاشة"
    public var screenshotHours = 24.0
    public var desktopHours = 48.0
    public var desktopNoticeEveryHours = 4.0
    public var trashRetentionDays = 4.0
    public var trashNoticeEveryHours = 6.0
    public var settleSeconds = 10.0                       // a file must be unchanged this long before it is moved
    /// Nil until the user answers the confirmation question: Documents files are only listed, never moved.
    public var documentsDestination: DocumentsDestination?
    /// Explicit approval to delete, permanently, only what this automation moved to the Trash.
    public var permanentDeleteApproved = false
    /// Approval to flatten the per-extension sub-folders the old sorter created.
    public var migrationApproved = false
    public init() {}
}
