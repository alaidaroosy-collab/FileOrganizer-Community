import Foundation

/// What a folder in the user's structure receives.
public enum Slot: String, Codable, CaseIterable, Identifiable, Sendable {
    case video, videoUsed, videoUnused
    case photo, photoLogo, photoFull, photoCutout, photoAI, photoDesign, photoScreenshot, photoRaw
    case audio, audioUsed, audioUnused
    case project, projectAutosave, projectCache, projectBackup
    case render
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .video: return "الفيديو (كله)"
        case .videoUsed: return "فيديو مستخدم في المونتاج"
        case .videoUnused: return "فيديو غير مستخدم"
        case .photo: return "الصور (كلها)"
        case .photoLogo: return "شعارات"
        case .photoFull: return "صور كاملة"
        case .photoCutout: return "صور مفرغة PNG"
        case .photoAI: return "صور AI"
        case .photoDesign: return "ملفات تصميم (PSD/AI)"
        case .photoScreenshot: return "لقطات شاشة"
        case .photoRaw: return "صور RAW"
        case .audio: return "الصوت (كله)"
        case .audioUsed: return "صوت مستخدم"
        case .audioUnused: return "صوت غير مستخدم"
        case .project: return "ملفات المشروع (Premiere/AE)"
        case .projectAutosave: return "حفظ تلقائي"
        case .projectCache: return "ملفات مؤقتة للمونتاج"
        case .projectBackup: return "نسخ احتياطية"
        case .render: return "الرندر / المخرجات النهائية"
        }
    }

    /// If no folder claims this slot, the file goes where its parent slot goes.
    public var fallback: Slot? {
        switch self {
        case .videoUsed, .videoUnused: return .video
        case .photoLogo, .photoFull, .photoCutout, .photoAI, .photoDesign, .photoScreenshot, .photoRaw: return .photo
        case .audioUsed, .audioUnused: return .audio
        case .projectAutosave, .projectCache, .projectBackup: return .project
        default: return nil
        }
    }
    public static let primary: [Slot] = [.video, .photo, .audio, .project, .render]
}

public struct FolderNode: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var slots: [Slot] = []
    public var children: [FolderNode] = []
    public init(_ name: String, _ slots: [Slot] = [], _ children: [FolderNode] = []) { self.name = name; self.slots = slots; self.children = children }
}

/// A folder structure the user builds (or picks from suggestions). Every file slot resolves to a path.
public struct StructureTemplate: Codable, Hashable, Sendable {
    public var name: String
    public var folders: [FolderNode]
    public init(name: String, folders: [FolderNode]) { self.name = name; self.folders = folders }

    /// Path components for a slot, following fallbacks (videoUsed → video …). nil = not placed anywhere.
    public func path(for slot: Slot) -> [String]? {
        var s: Slot? = slot
        while let cur = s {
            if let p = Self.find(cur, in: folders, prefix: []) { return p }
            s = cur.fallback
        }
        return nil
    }
    static func find(_ slot: Slot, in nodes: [FolderNode], prefix: [String]) -> [String]? {
        for n in nodes {
            let here = prefix + [n.name]
            if n.slots.contains(slot) { return here }
            if let d = find(slot, in: n.children, prefix: here) { return d }
        }
        return nil
    }
    /// Every folder path in the structure (used to create an empty, ready skeleton).
    public var allPaths: [[String]] {
        var out: [[String]] = []
        func walk(_ ns: [FolderNode], _ p: [String]) { for n in ns { out.append(p + [n.name]); walk(n.children, p + [n.name]) } }
        walk(folders, [])
        return out
    }
    public var allNames: Set<String> { Set(allPaths.compactMap { $0.last }) }

    /// Problems that would make sorting ambiguous or lossy.
    public func validate() -> [String] {
        var p: [String] = []
        for s in Slot.primary where path(for: s) == nil { p.append("لا يوجد مجلد يستقبل: \(s.title)") }
        var seen: [Slot: Int] = [:]
        func walk(_ ns: [FolderNode]) { for n in ns { for s in n.slots { seen[s, default: 0] += 1 }; walk(n.children) } }
        walk(folders)
        for (s, c) in seen where c > 1 { p.append("\(s.title) مُسنَد إلى أكثر من مجلد") }
        func names(_ ns: [FolderNode]) {
            let ls = ns.map { $0.name.trimmingCharacters(in: .whitespaces).lowercased() }
            if Set(ls).count != ls.count { p.append("اسم مجلد مكرر في نفس المستوى") }
            for n in ns {
                if n.name.trimmingCharacters(in: .whitespaces).isEmpty { p.append("مجلد بلا اسم") }
                if n.name.contains("/") || n.name.contains(":") { p.append("اسم «\(n.name)» يحوي / أو :") }
                names(n.children)
            }
        }
        names(folders)
        return p
    }
}

public extension StructureTemplate {
    /// The system agreed on for Ahalina (default).
    static let standard = StructureTemplate(name: "الافتراضي: فيديو · صور · صوت · مشروع · رندر", folders: [
        FolderNode("01 - فيديو", [.video], [FolderNode("01 - مستخدمة", [.videoUsed]), FolderNode("02 - غير مستخدمة", [.videoUnused])]),
        FolderNode("02 - صور", [.photo], [
            FolderNode("01 - شعارات", [.photoLogo]), FolderNode("02 - صور كاملة", [.photoFull], [FolderNode("RAW", [.photoRaw])]),
            FolderNode("03 - صور مفرغة PNG", [.photoCutout]), FolderNode("04 - صور AI", [.photoAI]),
            FolderNode("05 - ملفات تصميم", [.photoDesign]), FolderNode("06 - لقطات شاشة", [.photoScreenshot])]),
        FolderNode("03 - صوت", [.audio]),
        FolderNode("04 - مشروع", [.project], [FolderNode("Auto-Save", [.projectAutosave]), FolderNode("99 - ملفات Premiere المؤقتة", [.projectCache]),
                                              FolderNode("نسخ احتياطية قبل التجميع", [.projectBackup])]),
        FolderNode("05 - الرندر", [.render]),
    ])
    static let suggestions: [StructureTemplate] = [
        standard,
        StructureTemplate(name: "بسيط: ثلاثة مجلدات", folders: [
            FolderNode("فيديو", [.video, .render]), FolderNode("صور", [.photo]), FolderNode("مشروع", [.project, .audio]),
        ]),
        StructureTemplate(name: "مونتاج: خام · مستخدم · صوت · جرافيك · تسليم", folders: [
            FolderNode("01 - خام", [.videoUnused]), FolderNode("02 - مستخدم في المونتاج", [.videoUsed, .video]),
            FolderNode("03 - صوت وموسيقى", [.audio]), FolderNode("04 - جرافيك", [.photo], [FolderNode("شعارات", [.photoLogo]), FolderNode("مفرغ", [.photoCutout])]),
            FolderNode("05 - مشروع", [.project]), FolderNode("06 - تسليم نهائي", [.render]),
        ]),
        StructureTemplate(name: "تصوير فوتوغرافي: RAW · معدّل · مختار", folders: [
            FolderNode("01 - RAW", [.photoRaw]), FolderNode("02 - الصور", [.photo, .photoFull]), FolderNode("03 - فيديو", [.video]),
            FolderNode("04 - ملفات العمل", [.project, .audio, .photoDesign]), FolderNode("05 - التسليم", [.render]),
        ]),
    ]
}

/// Optional file naming: a template with tokens. `{الاسم}` (original name) is mandatory so camera numbering is never lost.
public struct NamingRule: Codable, Hashable, Sendable {
    public var enabled = false
    public var template = "{المجلد} - {الاسم}"
    public init() {}

    public static let tokens: [(String, String)] = [
        ("{الاسم}", "الاسم الأصلي (إلزامي، يحفظ الترقيم)"),
        ("{المجلد}", "اسم مجلد الوحدة/المدينة بلا ترقيم"),
        ("{المدينة}", "المدينة من الجدول"),
        ("{المبادرة}", "المبادرة من الجدول"),
        ("{الأب}", "اسم المجلد الأعلى (الشهر مثلاً)"),
        ("{التاريخ}", "تاريخ إنشاء الملف yyyy-MM-dd"),
    ]

    public func validate() -> String? {
        if !template.contains("{الاسم}") { return "القالب يجب أن يحوي {الاسم} حتى لا يضيع الترقيم الأصلي" }
        if template.contains("/") || template.contains(":") { return "القالب لا يقبل / أو :" }
        return nil
    }

    /// Renders the new file name. Returns nil when the file already carries the rendered prefix (idempotent).
    public func render(name: String, values: [String: String]) -> String? {
        guard enabled, validate() == nil else { return nil }
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var out = template
        for (k, v) in values where k != "{الاسم}" { out = out.replacingOccurrences(of: k, with: v) }
        // drop tokens with no value and tidy separators
        for (k, _) in Self.tokens where k != "{الاسم}" { out = out.replacingOccurrences(of: k, with: "") }
        out = out.replacingOccurrences(of: "\\s*-\\s*(-\\s*)+", with: " - ", options: .regularExpression)
        let parts = out.components(separatedBy: "{الاسم}")
        let prefix = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " -")), suffix = parts.count > 1 ? parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " -")) : ""
        if !prefix.isEmpty && stem.hasPrefix(prefix) { return nil }
        var result = (prefix.isEmpty ? "" : prefix + " - ") + stem + (suffix.isEmpty ? "" : " - " + suffix)
        result = result.trimmingCharacters(in: .whitespaces)
        return ext.isEmpty ? result : result + "." + ext
    }
}
