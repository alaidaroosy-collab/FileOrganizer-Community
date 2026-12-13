import Foundation

// MARK: - persisted state

public struct AutoTracked: Codable, Sendable { public var firstSeen: Date; public var screenshot: Bool }
public struct AutoTrashed: Codable, Sendable {
    public var originalPath: String; public var inode: UInt64; public var size: Int64
    public var trashedAt: Date; public var deleteAfter: Date
}
public struct AutoObservation: Codable, Sendable { public var size: Int64; public var mtime: Double; public var seenAt: Date }
public struct AutoJournalEntry: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case move, rename, trash, delete }
    public var at: Date; public var kind: Kind; public var from: String; public var to: String
    public var arrivedAt: Date?                // Date Added, recorded BEFORE the move
    public var note: String?
}
public struct AutoState: Codable, Sendable {
    public var activatedAt: Date?
    public var tracked: [String: AutoTracked] = [:]       // "dev:ino" → first seen on the Desktop
    public var trashed: [String: AutoTrashed] = [:]       // "dev:ino" → moved to Trash by this automation
    public var observations: [String: AutoObservation] = [:]
    public var journal: [AutoJournalEntry] = []
    public var lastDesktopNotice: Date?
    public var lastTrashNotice: Date?
    public init() {}
}

public struct AutoNotice: Sendable, Equatable {
    public enum Kind: String, Sendable { case desktop, trash, problem }
    public var kind: Kind; public var title: String; public var body: String; public var openPath: String
}

public struct AutoHealth: Sendable {
    public var desktopReadable = true, downloadsReadable = true, documentsReadable = true
    /// nil = unknown (command-line run). Permanent deletion needs `true`.
    public var notificationsAuthorized: Bool?
    public init(notificationsAuthorized: Bool? = nil) { self.notificationsAuthorized = notificationsAuthorized }
    public var problems: [String] {
        var p: [String] = []
        if !desktopReadable { p.append("لا صلاحية للوصول إلى سطح المكتب") }
        if !downloadsReadable { p.append("لا صلاحية للوصول إلى التنزيلات") }
        if !documentsReadable { p.append("لا صلاحية للوصول إلى المستندات") }
        if notificationsAuthorized == false { p.append("الإشعارات غير مفعّلة لـ FO") }
        return p
    }
    public var deletionAllowed: Bool { desktopReadable && notificationsAuthorized == true }
}

// MARK: - plan

public struct AutoMove: Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case incoming            // new file in Downloads → its section (automatic)
        case migration           // old per-extension folders → section root (needs approval)
        case documents           // loose file in Documents → a Downloads section (needs destination)
        case screenshot          // genuine screenshot → Desktop collection folder
        case desktopToTrash      // expired Desktop item → Trash
        case folderRename        // old section name → numbered name
    }
    public var id: String { from + "→" + to }
    public var kind: Kind; public var from: String; public var to: String; public var size: Int64
    public var note: String?
}
public struct AutoPending: Sendable { public var path: String; public var deadline: Date; public var screenshot: Bool }
public struct AutoPlan: Sendable {
    public var moves: [AutoMove] = []
    public var waitingToSettle: [String] = []             // seen but still being written / too new
    public var skipped: [(path: String, reason: String)] = []
    public var desktopPending: [AutoPending] = []
    public var trashPending: [(name: String, deleteAfter: Date)] = []
    public var needsDocumentsAnswer = false
    public var needsMigrationAnswer = false
    public var deletionBlockedReason: String?
    public func count(_ k: AutoMove.Kind) -> Int { moves.filter { $0.kind == k }.count }
}
public struct AutoResult: Sendable {
    public var moved = 0, renamed = 0, trashed = 0, deleted = 0, failed = 0
    public var notices: [AutoNotice] = []
    public var errors: [String] = []
}

// MARK: - the engine

/// One engine for Downloads, Documents, Desktop and the Trash items it manages. `home` and `now` are injectable so the
/// long durations (24 h, 48 h, 4 days) are tested by simulating time, never by shortening the real ones.
public final class AutoOrganizer {
    public let home: URL
    public var config: AutoConfig
    public var state: AutoState
    public var now: () -> Date
    public var health: AutoHealth
    /// Moves an item to the Trash and returns where it went. Injectable for tests.
    public var trasher: ((URL) throws -> URL?)?
    private let fm = FileManager.default

    public init(home: URL = URL(fileURLWithPath: NSHomeDirectory()), config: AutoConfig = AutoConfig(), state: AutoState = AutoState(),
                health: AutoHealth = AutoHealth(), now: @escaping () -> Date = { Date() }) {
        self.home = home; self.config = config; self.state = state; self.health = health; self.now = now
    }

    var downloads: URL { home.appendingPathComponent("Downloads") }
    var documents: URL { home.appendingPathComponent("Documents") }
    var desktop: URL { home.appendingPathComponent("Desktop") }
    var trashDir: URL { home.appendingPathComponent(".Trash") }
    var collection: URL { desktop.appendingPathComponent(config.screenshotsFolderName) }

    // MARK: file helpers

    struct FileInfo { var url: URL; var isDir: Bool; var isLink: Bool; var isPackage: Bool; var size: Int64; var mtime: Double; var inode: UInt64; var dev: Int32; var added: Date? }
    func info(_ u: URL) -> FileInfo? {
        var st = stat()
        guard lstat(u.path, &st) == 0 else { return nil }
        let t = st.st_mode & S_IFMT
        let rv = try? u.resourceValues(forKeys: [.isPackageKey, .addedToDirectoryDateKey, .isAliasFileKey])
        let alias = rv?.isAliasFile ?? false
        return FileInfo(url: u, isDir: t == S_IFDIR, isLink: t == S_IFLNK || alias, isPackage: rv?.isPackage ?? false,
                        size: Int64(st.st_size), mtime: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9,
                        inode: UInt64(st.st_ino), dev: st.st_dev, added: rv?.addedToDirectoryDate)
    }
    func key(_ i: FileInfo) -> String { "\(i.dev):\(i.inode)" }
    func list(_ dir: URL) -> [URL]? {
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return nil }
        return names.sorted().map { dir.appendingPathComponent($0) }
    }
    func isHidden(_ n: String) -> Bool { n.hasPrefix(".") }

    func uniqueDestination(_ dir: URL, _ name: String) -> URL {
        var u = dir.appendingPathComponent(name)
        guard info(u) != nil else { return u }
        let ns = name as NSString, base = ns.deletingPathExtension, ext = ns.pathExtension
        var i = 2
        repeat {
            u = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(i))" : "\(base) (\(i)).\(ext)"); i += 1
        } while info(u) != nil
        return u
    }

    /// A file is "settled" when two observations at least `settleSeconds` apart saw it unchanged.
    func settled(_ i: FileInfo, record: Bool) -> Bool {
        let k = i.url.path, n = now()
        if n.timeIntervalSince1970 - i.mtime < config.settleSeconds { if record { state.observations[k] = .init(size: i.size, mtime: i.mtime, seenAt: n) }; return false }
        if let o = state.observations[k], o.size == i.size, o.mtime == i.mtime, n.timeIntervalSince(o.seenAt) >= config.settleSeconds { return true }
        if record { state.observations[k] = .init(size: i.size, mtime: i.mtime, seenAt: state.observations[k].flatMap { $0.size == i.size && $0.mtime == i.mtime ? $0.seenAt : nil } ?? n) }
        return false
    }

    func isGenuineScreenshot(_ i: FileInfo) -> Bool {
        guard !i.isDir else { return false }
        if getxattr(i.url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, XATTR_NOFOLLOW) >= 0 { return true }
        // fallback for screenshots whose metadata was stripped: the system's own default name AND an image extension
        let n = i.url.lastPathComponent.replacingOccurrences(of: "\u{200F}", with: "").replacingOccurrences(of: "\u{200E}", with: "")
        let pats = ["لقطة الشاشة", "Screenshot", "Screen Shot", "Capture d’écran", "Bildschirmfoto"]
        return pats.contains { n.hasPrefix($0) } && ["png", "jpg", "jpeg", "heic", "tiff"].contains(i.url.pathExtension.lowercased())
    }

    // MARK: Downloads section folders

    /// Existing folder to use for a section: the numbered one, else the old name (to be renamed).
    func sectionFolder(_ s: AutoSection) -> (url: URL, needsRename: URL?) {
        let numbered = downloads.appendingPathComponent(s.folderName)
        if info(numbered) != nil { return (numbered, nil) }
        for l in s.legacyNames { let u = downloads.appendingPathComponent(l); if info(u)?.isDir == true { return (numbered, u) } }
        return (numbered, nil)
    }
    /// Known per-extension sub-folders created by the old sorter (flattened only with approval). User-named folders stay.
    static let extensionFolderNames: Set<String> = ["excel", "word", "powerpoint", "pdf", "نصوص", "كتب", "apple", "heic", "webp", "png", "jpeg", "jpg", "gif", "svg", "bmp", "tiff", "psd", "mp4", "mov", "zip", "rar", "7z", "tar", "gzip", "gz", "html", "xml", "dmg", "jsx", "gsx", "notesairdropdocument"]
    func isExtensionFolder(_ n: String) -> Bool { Self.extensionFolderNames.contains(n.lowercased()) || (n == n.uppercased() && n.count <= 24 && n.rangeOfCharacter(from: .letters) != nil && !n.contains(" ")) }

    // MARK: PLAN (read-only)

    public func plan() -> AutoPlan {
        var p = AutoPlan()
        if config.documentsDestination == nil { p.needsDocumentsAnswer = true }
        let n = now()

        // 1) folder renames (old names → numbered)
        for s in AutoSection.allCases {
            let r = sectionFolder(s)
            if let old = r.needsRename { p.moves.append(.init(kind: .folderRename, from: old.path, to: r.url.path, size: 0, note: "إعادة تسمية مجلد قائم")) }
        }
        func dest(_ s: AutoSection) -> URL { sectionFolder(s).url }

        // 2) new files at the Downloads root
        if let items = list(downloads) {
            for u in items where !isHidden(u.lastPathComponent) {
                guard let i = info(u) else { continue }
                if i.isLink { p.skipped.append((u.path, "رابط رمزي")); continue }
                if i.isDir { continue }                                 // folders are never moved
                if AutoClassifier.isPartial(u.lastPathComponent) { p.skipped.append((u.path, "تنزيل غير مكتمل")); continue }
                if !settled(i, record: false) { p.waitingToSettle.append(u.path); continue }
                let s = AutoClassifier.section(forExtension: u.pathExtension)
                p.moves.append(.init(kind: .incoming, from: u.path, to: uniqueDestination(dest(s), u.lastPathComponent).path, size: i.size))
            }
        }
        // 3) migration of the old per-extension sub-folders (and mis-filed files such as ZIPs inside "عام")
        for s in AutoSection.allCases {
            let root = sectionFolder(s)
            var sources: [URL] = []
            let renaming = root.needsRename != nil            // the folder itself is renamed, so its direct files already land in place
            if let old = root.needsRename { sources.append(old) }
            else {
                if info(root.url) != nil { sources.append(root.url) }
                for l in s.legacyNames { let u = downloads.appendingPathComponent(l); if info(u)?.isDir == true { sources.append(u) } }
            }
            for src in sources {
                for sub in list(src) ?? [] where !isHidden(sub.lastPathComponent) {
                    guard let si = info(sub) else { continue }
                    if si.isDir, !si.isPackage, !si.isLink {
                        guard isExtensionFolder(sub.lastPathComponent) else { continue }          // user-named folders stay as they are
                        for f in list(sub) ?? [] where !isHidden(f.lastPathComponent) {
                            guard let fi = info(f), !fi.isDir, !fi.isLink else { continue }
                            let target = AutoClassifier.section(forExtension: f.pathExtension)
                            p.moves.append(.init(kind: .migration, from: f.path, to: uniqueDestination(dest(target), f.lastPathComponent).path, size: fi.size, note: "إخراج من مجلد الامتداد «\(sub.lastPathComponent)»"))
                        }
                    } else if !si.isDir, !si.isLink {
                        let target = AutoClassifier.section(forExtension: sub.pathExtension)
                        if target != s || (src != root.url && !renaming) { p.moves.append(.init(kind: .migration, from: sub.path, to: uniqueDestination(dest(target), sub.lastPathComponent).path, size: si.size, note: target != s ? "ملف في قسم غير مناسب" : "من المجلد القديم")) }
                    }
                }
            }
        }
        if p.count(.migration) > 0 && !config.migrationApproved { p.needsMigrationAnswer = true }

        // 4) loose files at the Documents root (folders — Adobe, Premiere, Codex, projects — are never touched)
        if let items = list(documents) {
            for u in items where !isHidden(u.lastPathComponent) {
                guard let i = info(u), !i.isDir, !i.isLink, !AutoClassifier.isPartial(u.lastPathComponent) else { continue }
                // answer "عام": everything goes to 06; otherwise (or while unanswered, as a proposal) by file type
                let s: AutoSection = config.documentsDestination == .generalSection ? .general : AutoClassifier.section(forExtension: u.pathExtension)
                p.moves.append(.init(kind: .documents, from: u.path, to: uniqueDestination(dest(s), u.lastPathComponent).path, size: i.size,
                                     note: config.documentsDestination == nil ? "مقترح — بانتظار تأكيدك للوجهة" : nil))
            }
        }

        // 5) Desktop
        let start = state.activatedAt ?? n
        func consider(_ u: URL, inCollection: Bool) {
            guard let i = info(u), !isHidden(u.lastPathComponent), !i.isLink else { return }
            if !inCollection, u.standardizedFileURL == collection.standardizedFileURL { return }
            let shot = isGenuineScreenshot(i)
            if i.isDir, inCollection { return }
            let k = key(i)
            let first = state.tracked[k]?.firstSeen ?? min(n, max(i.added ?? start, start))
            let deadline = first.addingTimeInterval((shot ? config.screenshotHours : config.desktopHours) * 3600)
            p.desktopPending.append(.init(path: u.path, deadline: deadline, screenshot: shot))
            let due = n >= deadline
            if due, i.isDir || settled(i, record: false) {
                p.moves.append(.init(kind: .desktopToTrash, from: u.path, to: "Trash", size: i.size, note: shot ? "لقطة شاشة" : "عنصر على سطح المكتب"))
            } else if shot && !inCollection && settled(i, record: false) {
                p.moves.append(.init(kind: .screenshot, from: u.path, to: uniqueDestination(collection, u.lastPathComponent).path, size: i.size))
            }
        }
        for u in list(desktop) ?? [] { consider(u, inCollection: false) }
        for u in list(collection) ?? [] { consider(u, inCollection: true) }

        // 6) Trash items owned by this automation
        for (_, t) in state.trashed { p.trashPending.append((URL(fileURLWithPath: t.originalPath).lastPathComponent, t.deleteAfter)) }
        if !config.permanentDeleteApproved { p.deletionBlockedReason = "الحذف النهائي غير مفعّل: بانتظار موافقتك الصريحة" }
        else if !health.deletionAllowed { p.deletionBlockedReason = "الحذف النهائي موقوف: " + (health.problems.first ?? "الإشعارات لم تُتحقق بعد") }
        return p
    }

    // MARK: TICK (does the work)

    @discardableResult
    public func tick(apply: Bool = true) -> AutoResult {
        var r = AutoResult()
        guard config.enabled, !config.paused else { return r }
        let n = now()
        if state.activatedAt == nil { state.activatedAt = n }
        refreshHealth()
        if !health.problems.isEmpty, health.notificationsAuthorized == false || !health.desktopReadable {
            r.notices.append(.init(kind: .problem, title: "FO: مشكلة في الصلاحيات", body: health.problems.joined(separator: "، ") + ". أوقفت الحذف النهائي حتى تُحل.", openPath: ""))
        }
        detectRestores()
        // record observations first so a file becomes movable on the NEXT tick once it is verifiably stable
        for dir in [downloads, documents] { for u in list(dir) ?? [] { if let i = info(u), !i.isDir, !i.isLink { _ = settled(i, record: true) } } }
        for u in (list(desktop) ?? []) + (list(collection) ?? []) { if let i = info(u), !i.isLink { _ = settled(i, record: true) } }

        let plan = self.plan()
        guard apply else { return r }

        // Desktop tracking must be saved BEFORE anything expires, so a later tick can never lose a start time.
        var present = Set<String>()
        for pd in plan.desktopPending {
            guard let i = info(URL(fileURLWithPath: pd.path)) else { continue }
            let k = key(i); present.insert(k)
            if state.tracked[k] == nil { state.tracked[k] = AutoTracked(firstSeen: pd.deadline.addingTimeInterval(-(pd.screenshot ? config.screenshotHours : config.desktopHours) * 3600), screenshot: pd.screenshot) }
        }
        state.tracked = state.tracked.filter { present.contains($0.key) }      // moved away by the user → cleanup cancelled

        for m in plan.moves where m.kind == .folderRename { if move(m, journal: .rename, &r) { r.renamed += 1 } }
        let work = plan.moves.contains { $0.kind == .folderRename } ? self.plan() : plan      // paths changed after the renames
        for m in work.moves {
            switch m.kind {
            case .folderRename: continue
            case .incoming:
                if move(m, journal: .move, &r) { r.moved += 1 }
            case .migration:
                guard config.migrationApproved else { continue }
                if move(m, journal: .move, &r) { r.moved += 1 }
            case .documents:
                guard config.documentsDestination != nil else { continue }
                if move(m, journal: .move, &r) { r.moved += 1 }
            case .screenshot:
                try? fm.createDirectory(at: collection, withIntermediateDirectories: true)
                if move(m, journal: .move, &r) { r.moved += 1 }
            case .desktopToTrash:
                trashItem(m.from, &r)
            }
        }
        reconcileTrash(&r)
        r.notices += notices(plan: self.plan())
        trimJournal()
        return r
    }

    /// An item that left the Trash and sits on the Desktop again was restored by the user on purpose: its scheduled
    /// deletion is cancelled and its Desktop clock starts over from now.
    func detectRestores() {
        guard !state.trashed.isEmpty else { return }
        var inTrash = Set<String>()
        for u in list(trashDir) ?? [] { if let i = info(u) { inTrash.insert(key(i)) } }
        var onDesktop: [String: FileInfo] = [:]
        for u in (list(desktop) ?? []) + (list(collection) ?? []) { if let i = info(u) { onDesktop[key(i)] = i } }
        let n = now()
        for (k, t) in state.trashed where !inTrash.contains(k) {
            if let i = onDesktop[k], i.inode == t.inode { state.tracked[k] = AutoTracked(firstSeen: n, screenshot: isGenuineScreenshot(i)) }
            state.trashed[k] = nil
        }
    }

    func refreshHealth() {
        health.desktopReadable = (try? fm.contentsOfDirectory(atPath: desktop.path)) != nil
        health.downloadsReadable = (try? fm.contentsOfDirectory(atPath: downloads.path)) != nil
        health.documentsReadable = (try? fm.contentsOfDirectory(atPath: documents.path)) != nil
    }

    @discardableResult
    func move(_ m: AutoMove, journal kind: AutoJournalEntry.Kind, _ r: inout AutoResult) -> Bool {
        let from = URL(fileURLWithPath: m.from)
        guard let before = info(from) else { return false }
        var to = URL(fileURLWithPath: m.to)
        try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        if kind == .rename { // never overwrite: if the numbered folder appeared meanwhile, merge by moving contents instead
            if info(to) != nil { r.errors.append("المجلد موجود: \(to.lastPathComponent)"); return false }
        } else if info(to) != nil { to = uniqueDestination(to.deletingLastPathComponent(), to.lastPathComponent) }
        do {
            try fm.moveItem(at: from, to: to)
            state.journal.append(.init(at: now(), kind: kind, from: from.path, to: to.path, arrivedAt: before.added, note: m.note))
            state.observations[from.path] = nil
            return true
        } catch { r.failed += 1; r.errors.append("\(from.lastPathComponent): \(error.localizedDescription)"); return false }
    }

    func trashItem(_ path: String, _ r: inout AutoResult) {
        let u = URL(fileURLWithPath: path)
        guard let i = info(u) else { return }
        var out: NSURL?
        do {
            if let t = trasher { out = try t(u) as NSURL? } else { try fm.trashItem(at: u, resultingItemURL: &out) }
            let n = now()
            state.trashed[key(i)] = AutoTrashed(originalPath: path, inode: i.inode, size: i.size, trashedAt: n, deleteAfter: n.addingTimeInterval(config.trashRetentionDays * 86400))
            state.tracked[key(i)] = nil
            state.journal.append(.init(at: n, kind: .trash, from: path, to: (out as URL?)?.path ?? "Trash", arrivedAt: i.added, note: nil))
            r.trashed += 1
        } catch { r.failed += 1; r.errors.append("\(u.lastPathComponent): \(error.localizedDescription)") }
    }

    /// Finds our items in ~/.Trash by inode. Gone or restored → the scheduled deletion is cancelled; due → deleted
    /// permanently (only if approved and healthy), and only these exact items, never the rest of the Trash.
    func reconcileTrash(_ r: inout AutoResult) {
        guard !state.trashed.isEmpty else { return }
        var byKey: [String: (url: URL, info: FileInfo)] = [:]
        for u in list(trashDir) ?? [] { if let i = info(u) { byKey[key(i)] = (u, i) } }
        let n = now()
        for (k, t) in state.trashed {
            guard let found = byKey[k], found.info.inode == t.inode else { state.trashed[k] = nil; continue }   // restored / removed by the user
            guard n >= t.deleteAfter, config.permanentDeleteApproved, health.deletionAllowed else { continue }
            let target = TrashPurger.Target(path: trashDir.path, volume: "/", isExternal: false)
            guard TrashPurger.isSafeTarget(target.path) else { continue }
            let rep = TrashPurger.purge(target, only: [found.url.lastPathComponent])
            if rep.failures.isEmpty && rep.unreachable.isEmpty && info(found.url) == nil {
                state.trashed[k] = nil; r.deleted += 1
                state.journal.append(.init(at: n, kind: .delete, from: t.originalPath, to: "حُذف نهائياً", arrivedAt: nil, note: nil))
            } else { r.failed += 1; r.errors.append("تعذّر الحذف النهائي: \(found.url.lastPathComponent)") }
        }
    }

    // MARK: notifications (aggregated, throttled)

    func notices(plan: AutoPlan) -> [AutoNotice] {
        var out: [AutoNotice] = []
        let n = now()
        let pending = plan.desktopPending.filter { $0.deadline > n }
        if !pending.isEmpty, n.timeIntervalSince(state.lastDesktopNotice ?? .distantPast) >= config.desktopNoticeEveryHours * 3600 {
            let nearest = pending.map(\.deadline).min()!
            let shots = pending.filter(\.screenshot).count
            out.append(.init(kind: .desktop, title: "عناصر على سطح المكتب تنتظر النقل إلى السلة",
                             body: "\(pending.count) عنصر" + (shots > 0 ? " (منها \(shots) لقطة شاشة)" : "") + "، أقربها بعد " + Self.humanDuration(nearest.timeIntervalSince(n)) + ". افتح سطح المكتب لمراجعتها.",
                             openPath: desktop.path))
            state.lastDesktopNotice = n
        }
        if !state.trashed.isEmpty, n.timeIntervalSince(state.lastTrashNotice ?? .distantPast) >= config.trashNoticeEveryHours * 3600 {
            let nearest = state.trashed.values.map(\.deleteAfter).min()!
            let tail = config.permanentDeleteApproved ? "سيُحذف نهائياً ولا يمكن التراجع عنه من السلة." : "الحذف النهائي غير مفعّل، فسيبقى في السلة."
            out.append(.init(kind: .trash, title: "عناصر في السلة ستُحذف نهائياً",
                             body: "\(state.trashed.count) عنصر نقلها FO، أقربها " + (nearest > n ? "بعد " + Self.humanDuration(nearest.timeIntervalSince(n)) : "الآن") + ". " + tail + " استرجع ما تريد قبل ذلك.",
                             openPath: trashDir.path))
            state.lastTrashNotice = n
        }
        return out
    }
    public static func humanDuration(_ s: TimeInterval) -> String {
        let m = Int(s / 60)
        if m < 60 { return "\(max(m, 1)) دقيقة" }
        let h = m / 60
        if h < 48 { return "\(h) ساعة" }
        return "\(h / 24) يوم"
    }

    // MARK: undo (moves only — permanent deletion cannot be undone)

    @discardableResult
    public func undoLast(_ count: Int = 1) -> Int {
        var done = 0
        for e in state.journal.reversed() where done < count {
            guard e.kind == .move || e.kind == .rename else { continue }
            let from = URL(fileURLWithPath: e.to), back = URL(fileURLWithPath: e.from)
            guard info(from) != nil, info(back) == nil else { continue }
            if (try? fm.moveItem(at: from, to: back)) != nil { done += 1; if let i = state.journal.lastIndex(where: { $0.at == e.at && $0.to == e.to }) { state.journal.remove(at: i) } }
        }
        return done
    }
    func trimJournal() { if state.journal.count > 5000 { state.journal.removeFirst(state.journal.count - 5000) } }
}

// MARK: - storage

public enum AutoStore {
    public static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FileOrganizer/Automation")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func load<T: Decodable>(_ f: String, _ t: T.Type, in d: URL) -> T? {
        guard let data = try? Data(contentsOf: d.appendingPathComponent(f)) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(T.self, from: data)
    }
    static func save<T: Encodable>(_ v: T, _ f: String, in d: URL) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(v) { try? data.write(to: d.appendingPathComponent(f), options: .atomic) }
    }
    public static func loadConfig(in d: URL = dir) -> AutoConfig { load("config.json", AutoConfig.self, in: d) ?? AutoConfig() }
    public static func saveConfig(_ c: AutoConfig, in d: URL = dir) { save(c, "config.json", in: d) }
    public static func loadState(in d: URL = dir) -> AutoState { load("state.json", AutoState.self, in: d) ?? AutoState() }
    public static func saveState(_ s: AutoState, in d: URL = dir) { save(s, "state.json", in: d) }
}
