import SwiftUI
import AppKit
import FOCore

struct JournalInfo: Identifiable, Hashable {
    var id: String { url.lastPathComponent }
    var url: URL
    var date: Date
    var applied: Int
    var ok: Bool?
}

/// Every screen of the app. The four sort stages share one sidebar entry and a stepper at the top.
enum Step: String, CaseIterable, Identifiable {
    case home, setup, plan, review, apply, consolidate, people, maintenance, history, settings
    var id: String { rawValue }
    static let sortStages: [Step] = [.setup, .plan, .review, .apply]
    var stageTitle: String {
        switch self {
        case .setup: return "المجلد"
        case .plan: return "الخطة"
        case .review: return "المراجعة"
        case .apply: return "التنفيذ"
        default: return ""
        }
    }
    var sidebar: SidebarItem {
        switch self {
        case .home: return .home
        case .setup, .plan, .review, .apply: return .sort
        case .consolidate: return .consolidate
        case .people: return .people
        case .maintenance: return .maintenance
        case .history: return .history
        case .settings: return .settings
        }
    }
}

enum SidebarItem: String, CaseIterable, Identifiable {
    case home, sort, consolidate, people, maintenance, history, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return "الرئيسية"
        case .sort: return "فرز وتنظيف"
        case .consolidate: return "تجميع Premiere"
        case .people: return "البحث عن شخص"
        case .maintenance: return "الصيانة"
        case .history: return "السجل"
        case .settings: return "الإعدادات"
        }
    }
    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .sort: return "square.grid.2x2.fill"
        case .consolidate: return "film.stack.fill"
        case .people: return "person.crop.rectangle.stack.fill"
        case .maintenance: return "wrench.and.screwdriver.fill"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape.fill"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var step: Step = .home { didSet { if step.sidebar == .sort { lastSortStep = step } } }
    @Published var lastSortStep: Step = .setup
    /// Folder handed from the home screen / scout to the Premiere consolidation screen.
    @Published var pendingConsolidateFolder: URL?
    @Published var rootURL: URL?
    @Published var reviewURL: URL?
    @Published var profile = Profile.default

    @Published var scanCount = 0
    @Published var scanNotes: [String] = []
    @Published var plan: Plan?
    @Published var curationSummaries: [CurationSummary] = []
    @Published var includeCuration = true
    @Published var busy = false
    @Published var status = ""
    @Published var progress: Double?
    @Published var errorMessage: String?

    @Published var reviewedPlan = false
    @Published var understandsNoDelete = false
    @Published var preflightProblems: [String] = []
    @Published var verification: VerificationReport?
    @Published var space: SpaceReport?
    @Published var lastApplyMessage = ""
    @Published var journals: [JournalInfo] = []
    @Published var cacheSize: Int64 = 0

    private var cancelFlag = CancelFlag()
    final class CancelFlag: @unchecked Sendable { var value = false }

    var store: ProjectStore? { rootURL.map { ProjectStore(root: $0) } }
    var enabledOps: [FileOperation] { plan?.operations.filter { $0.enabled } ?? [] }

    init() {
        if let s = ProcessInfo.processInfo.environment["FO_START_STEP"], let st = Step(rawValue: s) { step = st }   // for screenshots/tests
        TempManager.shared.housekeeping()
        cacheSize = TempManager.shared.cacheSize()
    }

    // MARK: folders

    func pickRoot() {
        FolderPicker.choose(message: "اختر مجلد العمل الذي يحوي المجلدات المراد فرزها") { [weak self] us in if let u = us.first { self?.setRoot(u) } }
    }

    func setRoot(_ u: URL) {
        rootURL = u
        profile = ProjectStore(root: u).loadProfile()
        reviewURL = u.deletingLastPathComponent().appendingPathComponent(profile.reviewFolderName)
        plan = nil; verification = nil; reviewedPlan = false; understandsNoDelete = false; scanNotes = []
        refreshJournals()
    }

    func pickReview() {
        FolderPicker.choose(message: "اختر أو أنشئ مجلد المراجعة (لا يُحذف فيه شيء)", canCreate: true) { [weak self] us in if let u = us.first { self?.reviewURL = u } }
    }

    func saveProfile() {
        guard let s = store else { return }
        do { try s.saveProfile(profile) } catch { errorMessage = "تعذّر حفظ الإعدادات: \(error.localizedDescription)" }
    }

    // MARK: analysis

    func cancel() { cancelFlag.value = true }

    func analyze() {
        guard let root = rootURL, let review = reviewURL, !busy else { return }
        saveProfile()
        busy = true; progress = 0; status = "جارٍ الفحص…"; plan = nil; verification = nil
        reviewedPlan = false; understandsNoDelete = false
        cancelFlag = CancelFlag(); let flag = cancelFlag
        let prof = profile; let curate = includeCuration
        Task.detached(priority: .userInitiated) { [model = self] in
            let scan = Scanner.scan(root: root, profile: prof) { n in Task { @MainActor in model.status = "فُحص \(n) ملفاً…" } }
            await MainActor.run { model.scanCount = scan.entries.count; model.progress = 0.15 }

            let dups = prof.detectExactDuplicates
                ? DuplicateFinder.find(root: root, entries: scan.entries, progress: { st, d, t in Task { @MainActor in model.status = "\(st) \(d)/\(t)"; model.progress = 0.15 + 0.35 * Double(d) / Double(max(t, 1)) } }, cancel: { flag.value })
                : []
            var checks: [String: ProjectCheck] = [:]
            for e in scan.entries where e.ext == "prproj" { checks[e.relPath] = ProjectChecker.check(url: root.appendingPathComponent(e.relPath)) }
            await MainActor.run { model.status = "بناء الخطة…"; model.progress = 0.55 }

            let planner = Planner(root: root, reviewRoot: review, profile: prof)
            var input = PlannerInput(entries: scan.entries, duplicates: dups, projectChecks: checks)
            var summaries: [CurationSummary] = []
            if curate && !flag.value {
                let first = planner.build(input)
                let cur = PhotoCurator(root: root, profile: prof).curate(entries: scan.entries, excluded: Set(first.operations.filter { $0.kind != .move }.map { $0.source }),
                    progress: { st, d, t in Task { @MainActor in model.status = "\(st) \(d)/\(t)"; model.progress = 0.55 + 0.4 * Double(d) / Double(max(t, 1)) } }, cancel: { flag.value })
                input.extraRemovals = cur.removals; summaries = cur.summaries
            }
            let plan = planner.build(input)
            var notes: [String] = []
            if scan.skippedSymlinks > 0 { notes.append("تم تجاهل \(scan.skippedSymlinks) رابطاً رمزياً") }
            if !scan.skippedBundles.isEmpty { notes.append("حِزم لم تُمسّ: \(scan.skippedBundles.joined(separator: "، "))") }
            if !scan.unreadable.isEmpty { notes.append("تعذّرت قراءة \(scan.unreadable.count) عنصراً") }
            let finalPlan = plan, finalSummaries = summaries, finalNotes = notes
            await MainActor.run {
                model.plan = flag.value ? nil : finalPlan
                model.curationSummaries = finalSummaries
                model.scanNotes = finalNotes
                model.busy = false; model.progress = nil
                model.status = flag.value ? "أُلغي الفحص" : "جاهزة: \(finalPlan.operations.count) عملية"
                if !flag.value { model.step = .plan; model.refreshPreflight() }
            }
        }
    }

    func setEnabled(_ id: UUID, _ on: Bool) {
        guard var p = plan, let i = p.operations.firstIndex(where: { $0.id == id }) else { return }
        p.operations[i].enabled = on; plan = p
        reviewedPlan = false
        refreshPreflight()
    }
    func setEnabled(reason: OperationReason, _ on: Bool) {
        guard var p = plan else { return }
        for i in p.operations.indices where p.operations[i].reason == reason { p.operations[i].enabled = on }
        plan = p; reviewedPlan = false; refreshPreflight()
    }

    func refreshPreflight() {
        guard let root = rootURL, let review = reviewURL, let plan = plan else { preflightProblems = []; return }
        Task.detached(priority: .userInitiated) { [model = self] in
            let p = Executor(root: root, reviewRoot: review).preflight(plan: plan)
            await MainActor.run { model.preflightProblems = p }
        }
    }

    // MARK: apply / undo

    func apply() {
        guard let root = rootURL, let review = reviewURL, let plan = plan, let store = store, !busy else { return }
        busy = true; progress = 0; status = "جارٍ التنفيذ…"; verification = nil
        cancelFlag = CancelFlag(); let flag = cancelFlag
        Task.detached(priority: .userInitiated) { [model = self] in
            do {
                let res = try Executor(root: root, reviewRoot: review).apply(plan: plan, store: store, progress: { d, t in
                    Task { @MainActor in model.progress = Double(d) / Double(max(t, 1)); model.status = "تنفيذ \(d)/\(t)" }
                }, cancel: { flag.value })
                await MainActor.run {
                    model.verification = res.verification
                    model.space = res.space
                    model.lastApplyMessage = res.failed.isEmpty ? (res.cancelled ? "أُوقف التنفيذ بطلبك" : "اكتمل التنفيذ: \(res.applied) عملية") : "توقف التنفيذ عند خطأ: \(res.failed[0])"
                    model.busy = false; model.progress = nil; model.plan = nil; model.refreshJournals()
                }
            } catch {
                await MainActor.run { model.errorMessage = error.localizedDescription; model.busy = false; model.progress = nil }
            }
        }
    }

    func undo(_ j: JournalInfo) {
        guard let root = rootURL, let review = reviewURL, !busy else { return }
        busy = true; status = "جارٍ التراجع…"; progress = 0
        Task.detached(priority: .userInitiated) { [model = self] in
            let r = Executor(root: root, reviewRoot: review).undo(journalDir: j.url) { d, t in Task { @MainActor in model.progress = Double(d) / Double(max(t, 1)) } }
            await MainActor.run {
                model.busy = false; model.progress = nil; model.plan = nil
                model.lastApplyMessage = r.problems.isEmpty ? "تم التراجع: استُرجع \(r.restored) ملفاً" : "تراجع جزئي (\(r.restored)) — ملاحظات: \(r.problems.prefix(3).joined(separator: " | "))"
                model.refreshJournals()
            }
        }
    }

    func refreshJournals() {
        guard let s = store else { journals = []; return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        journals = s.journals().map { u in
            var applied = 0, ok: Bool? = nil, date = Date()
            if let d = try? Data(contentsOf: u.appendingPathComponent("header.json")), let h = try? dec.decode(JournalHeader.self, from: d) { date = h.startedAt }
            if let raw = try? String(contentsOf: u.appendingPathComponent("journal.jsonl"), encoding: .utf8) { applied = raw.split(separator: "\n").count }
            if let d = try? Data(contentsOf: u.appendingPathComponent("verification.json")), let v = try? JSONDecoder().decode(VerificationReport.self, from: d) { ok = v.ok }
            return JournalInfo(url: u, date: date, applied: applied, ok: ok)
        }
    }

    // MARK: reports

    func exportPreviewPDF(applied: Bool = false) {
        guard let root = rootURL, let review = reviewURL, let store = store else { return }
        let p = plan ?? Plan(rootPath: root.path, reviewPath: review.path)
        let ver = verification
        let sp = space
        busy = true; progress = 0; status = "جارٍ إنشاء ملف PDF…"
        Task.detached(priority: .userInitiated) { [model = self] in
            let stamp = DateFormatter.stamp.string(from: Date())
            let out = store.reportsDir.appendingPathComponent("\(applied ? "بعد-التنفيذ" : "معاينة")-\(stamp).pdf")
            try? FileManager.default.createDirectory(at: store.reportsDir, withIntermediateDirectories: true)
            let r = ReportPDF(input: ReportInput(title: "تقرير الفرز — \(store.root.lastPathComponent)", root: root, review: review, plan: p, verification: ver, applied: applied, space: applied ? sp : nil))
            r.progress = { t, d, n in Task { @MainActor in model.status = "\(t) \(d)/\(n)" } }
            do { try r.write(to: out)
                await MainActor.run { model.busy = false; model.progress = nil; model.status = "حُفظ: \(out.lastPathComponent)"; NSWorkspace.shared.open(out); model.cacheSize = TempManager.shared.cacheSize() }
            } catch { await MainActor.run { model.busy = false; model.errorMessage = error.localizedDescription } }
        }
    }

    func clearCache() { TempManager.shared.clearAll(); cacheSize = TempManager.shared.cacheSize() }
}
