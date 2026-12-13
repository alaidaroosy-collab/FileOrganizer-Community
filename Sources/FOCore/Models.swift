import Foundation

/// Category a file belongs to after classification.
public enum FileCategory: String, Codable, CaseIterable, Sendable {
    case video, photo, audio, project, render, cache, other

    public var arabicName: String {
        switch self {
        case .video: return "فيديو"
        case .photo: return "صور"
        case .audio: return "صوت"
        case .project: return "مشروع"
        case .render: return "رندر"
        case .cache: return "كاش"
        case .other: return "غير مصنّف"
        }
    }
}

/// One scanned file. `relPath` is relative to the scan root and always NFC-normalised.
public struct FileEntry: Codable, Hashable, Sendable {
    public var relPath: String
    public var size: Int64
    public var created: Date
    public var modified: Date

    public var name: String { (relPath as NSString).lastPathComponent }
    public var ext: String { (name as NSString).pathExtension.lowercased() }
    public var stem: String { (name as NSString).deletingPathExtension }
    public var components: [String] { relPath.split(separator: "/").map(String.init) }
    public var parentComponents: [String] { Array(components.dropLast()) }

    public init(relPath: String, size: Int64, created: Date, modified: Date) {
        self.relPath = relPath.nfc
        self.size = size
        self.created = created
        self.modified = modified
    }
}

public enum OperationKind: String, Codable, Sendable {
    /// Move/rename a file inside the same volume (never copies, never overwrites).
    case move
    /// Move to the review (quarantine) folder instead of deleting.
    case quarantine
    /// Move to the macOS Trash (only if the user explicitly allows it).
    case trash
    /// Permanently delete. Cannot be undone; only used when the user chose it explicitly and typed the confirmation.
    case delete
}

/// Why an operation exists — shown to the user and written to the report.
public enum OperationReason: String, Codable, Sendable {
    case sortIntoCategory
    case rename
    case cacheFile
    case exactDuplicate
    case similarPhoto
    case lowQualityPhoto
    case exceedsPhotoLimit
    case rawWithJpeg
    case olderProjectVersion
    case corruptProject
    case olderRender
    case nameCollision
}

public struct FileOperation: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var kind: OperationKind
    public var reason: OperationReason
    /// Paths relative to the root (or to the review root for `quarantine`).
    public var source: String
    public var destination: String
    public var size: Int64
    /// Free-form note, e.g. "duplicate of <keeper path>".
    public var note: String
    /// Companion path that justifies the operation (e.g. the JPEG kept for a deleted RAW).
    public var partner: String?
    /// Heuristic decision the user should double-check before applying.
    public var needsAttention: Bool
    /// User can untick an operation in the plan view.
    public var enabled: Bool

    public init(kind: OperationKind, reason: OperationReason, source: String, destination: String,
                size: Int64, note: String = "", partner: String? = nil, needsAttention: Bool = false, enabled: Bool = true) {
        self.id = UUID()
        self.kind = kind
        self.reason = reason
        self.source = source.nfc
        self.destination = destination.nfc
        self.size = size
        self.note = note
        self.partner = partner?.nfc
        self.needsAttention = needsAttention
        self.enabled = enabled
    }
}

public struct Plan: Codable, Sendable {
    public var createdAt: Date
    public var rootPath: String
    public var reviewPath: String
    public var operations: [FileOperation]
    /// Empty folders the plan wants to create (e.g. empty city folders for future months).
    public var foldersToCreate: [String]
    public var warnings: [String]

    public init(createdAt: Date = Date(), rootPath: String, reviewPath: String,
                operations: [FileOperation] = [], foldersToCreate: [String] = [], warnings: [String] = []) {
        self.createdAt = createdAt
        self.rootPath = rootPath
        self.reviewPath = reviewPath
        self.operations = operations
        self.foldersToCreate = foldersToCreate
        self.warnings = warnings
    }
}

public extension String {
    /// Canonical composed form. macOS APFS is normalisation-insensitive but exFAT/NTFS are not,
    /// so every path comparison in the engine uses NFC.
    var nfc: String { precomposedStringWithCanonicalMapping }
    var lowerNFC: String { precomposedStringWithCanonicalMapping.lowercased() }
}
