import Foundation

/// Groups raw footage by the camera/card that shot it, from the file name alone:
/// C0816 → "C", life2-0292 → "life2", zve20265 → "zve", DJI_0012 → "DJI", V3_20250315_0001 → "V3".
public enum CameraGroup {
    public static let folderPrefix = "خام - "
    public static let otherName = "خام - متنوع"

    /// nil when the name has no camera-style numbering (e.g. an edited export).
    public static func key(stem: String) -> String? {
        // a file already renamed by a naming template ("الطائف - مبادرة - C0816") is judged by its last part
        let last = stem.components(separatedBy: " - ").last ?? stem
        var s = last.replacingOccurrences(of: "M\\d{2}$", with: "", options: .regularExpression)               // Sony sidecar C0001M01
        var stripped = false
        if let r = s.range(of: "[-_ ]Sub[-_ ]\\d+([-_]\\d+)*$", options: [.regularExpression, .caseInsensitive]) { s.removeSubrange(r); stripped = true }   // sub-clips
        s = s.replacingOccurrences(of: "\\s*\\(\\d+\\)$", with: "", options: .regularExpression)                // "(2)" copies
        while let r = s.range(of: "[-_ ]?\\d{3,}$", options: .regularExpression) { s.removeSubrange(r); stripped = true }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "-_ "))
        guard stripped, !s.isEmpty, s.count <= 24, s.range(of: "^[A-Za-z][A-Za-z0-9_\\-]*$", options: .regularExpression) != nil else { return nil }
        return s
    }

    public static func folderName(stem: String) -> String {
        key(stem: stem).map { folderPrefix + $0 } ?? otherName
    }

    /// Folder names produced by this grouping — dropped when re-reading a folder so running twice never nests.
    public static func isGroupFolder(_ name: String) -> Bool { name.hasPrefix(folderPrefix) }
}

/// Folder names that are only a wrapper around raw footage ("01 - الخام", "Footage", "فيديو"): they carry no meaning.
public enum RawWrapper {
    public static func matches(_ name: String) -> Bool {
        name.range(of: "^(\\d+\\s*[-–]?\\s*)?(ال)?(خام|فيديو|فديو|raw|footage|videos?|clips?|media)\\s*$", options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// Finds independent projects living inside one folder (a client job next to another job), so that sorting one
/// never absorbs — or breaks — the other.
public enum ProjectUnits {
    /// One spelling of a path for comparisons: symlinks resolved (/var ⇄ /private/var), composed Unicode.
    public static func canon(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path.nfc }

    static let categoryWords = ["فيديو", "صور", "صوت", "رندر", "موسيقى", "خام", "مشروع", "مشاريع", "مخرجات", "xml", "رسومات", "مونتاج", "نسخ",
                                "video", "photo", "image", "audio", "music", "render", "export", "raw", "footage", "project", "backup", "auto-save"]

    static func isAutosaveName(_ n: String) -> Bool {
        let l = n.lowercased()
        return l.contains("autosave") || l.contains("auto-save") || l.contains("recovered") || l.range(of: "--[0-9a-f]{8}-", options: .regularExpression) != nil
    }

    /// Direct children that hold their own (non auto-save) Premiere project and are not just a category folder.
    public static func detect(in folder: URL, structureNames: Set<String>, budget: TimeInterval = 8) -> [URL] {
        let fm = FileManager.default
        let deadline = Date().addingTimeInterval(budget)
        var out: [URL] = []
        let kids = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        for k in kids.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let n = k.lastPathComponent, l = n.lowercased()
            if structureNames.contains(n) || categoryWords.contains(where: { l.contains($0) }) || isAutosaveName(n) { continue }
            if hasOwnProject(k, deadline: deadline) { out.append(k) }
            if Date() > deadline { break }
        }
        return out
    }

    static func hasOwnProject(_ dir: URL, deadline: Date) -> Bool {
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return false }
        var n = 0
        for case let u as URL in en {
            n += 1; if n > 20000 || Date() > deadline { return false }
            if isAutosaveName(u.lastPathComponent) { en.skipDescendants(); continue }
            if u.pathExtension.lowercased() == "prproj" { return true }
        }
        return false
    }

    /// Other projects (outside the folder being sorted) that point at files this job is about to move.
    public static func findProjects(in roots: [URL], excluding inside: URL, keeping: [URL] = [], budget: TimeInterval = 25, limit: Int = 400) -> [URL] {
        let fm = FileManager.default
        let deadline = Date().addingTimeInterval(budget)
        let skip = canon(inside.path) + "/"
        let keep = keeping.map { canon($0.path) + "/" }        // independent projects inside the folder: still searched
        var out: [URL] = []
        for r in roots {
            guard let en = fm.enumerator(at: r, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in en {
                if Date() > deadline || out.count >= limit { return out }
                let n = u.lastPathComponent
                if n == "node_modules" || n == ".Trashes" { en.skipDescendants(); continue }
                if isAutosaveName(n) { if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { en.skipDescendants() }; continue }
                guard u.pathExtension.lowercased() == "prproj" else { continue }
                let c = canon(u.path)
                if c.hasPrefix(skip) && !keep.contains(where: { c.hasPrefix($0) }) { continue }
                out.append(u)
            }
        }
        return out
    }
}
