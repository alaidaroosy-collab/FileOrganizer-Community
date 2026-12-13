import Foundation
import AppKit
import FOCore

func usage() -> Never {
    print("""
    fo — أداة الفرز (سطر الأوامر)
      scan <root>
      plan <root> --review <dir> [--curate] [--out plan.json] [--profile profile.json]
      apply <root> --review <dir> --plan plan.json            (تنفيذ فعلي)
      undo <root> --review <dir> --journal <journalDir>
      report <root> --review <dir> --plan plan.json --out report.pdf [--applied]
      consolidate <folder> [--search <dir>]... [--out plan.json] [--apply]   (تجميع مشروع Premiere)
      consolidate-undo <journalDir>
      relink-test <project.prproj> --search <dir> --out <new.prproj>          (نسخة معاد ربطها، لا يمس الأصل)
      auto-plan | auto-status | auto-tick --yes | auto-undo [n] | auto-config [--documents documents|general] [--approve-delete|--revoke-delete] [--approve-migration] [--pause|--resume]
                                        (الترتيب التلقائي لـ Downloads/Documents/Desktop؛ بدون --yes لا يتغير شيء)
      deep-scan [--min-mb N] [--external <path>]… [--no-projects] [--all]   (تكرارات قرص النظام مقابل نسخ المشاريع — قراءة فقط)
      deep-clean --yes [--policy trash|delete|quarantine] [--review <folder>] [--min-mb N]   (يزيل SAFE_DUPLICATE فقط بعد إعادة التحقق)
      backup-scan | backup-clean --yes [--policy trash|delete|quarantine] [--review <folder>] [--approve <path>]…   (نسخ التطبيقات الاحتياطية والكاش: SAFE_TO_DELETE / VERIFY_FIRST / PROTECTED)
      trash-check                       (فحص سلة الأقراص الخارجية — قراءة فقط)
      trash-purge [--volume <mount>] [--only <name>]… [--yes]   (تفريغ السلة؛ بدون --yes معاينة فقط)
      adobe-scan [<disk-folder>]        (مخلفات أدوبي — قراءة فقط)
      distance <imageA> <imageB>                               (مسافة Vision للمعايرة)
    """)
    exit(2)
}
setvbuf(stdout, nil, _IOLBF, 0)
var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { usage() }
args.removeFirst()
func opt(_ name: String) -> String? { if let i = args.firstIndex(of: name), i + 1 < args.count { return args[i + 1] }; return nil }
func flag(_ name: String) -> Bool { args.contains(name) }

func loadProfile(_ root: URL) -> Profile {
    if let p = opt("--profile") { return (try? Profile.load(from: URL(fileURLWithPath: p))) ?? Profile.default }
    return ProjectStore(root: root).loadProfile()
}

switch cmd {
case "scan":
    guard let r = args.first else { usage() }
    let root = URL(fileURLWithPath: r)
    let s = Scanner.scan(root: root, profile: loadProfile(root))
    var by: [String: Int] = [:]; for e in s.entries { by[e.ext, default: 0] += 1 }
    print("files:", s.entries.count, "junk ignored:", s.junkIgnored, "symlinks:", s.skippedSymlinks)
    for (k, v) in by.sorted(by: { $0.value > $1.value }) { print("  .\(k)  \(v)") }

case "plan", "apply":
    guard let r = args.first, let rv = opt("--review") else { usage() }
    let root = URL(fileURLWithPath: r), review = URL(fileURLWithPath: rv)
    let profile = loadProfile(root)
    let store = ProjectStore(root: root)
    if cmd == "plan" {
        let scan = Scanner.scan(root: root, profile: profile)
        print("scanned \(scan.entries.count) files")
        let dups = DuplicateFinder.find(root: root, entries: scan.entries) { st, d, t in FileHandle.standardError.write(Data("\r\(st) \(d)/\(t)   ".utf8)) }
        var checks: [String: ProjectCheck] = [:]
        for e in scan.entries where e.ext == "prproj" { checks[e.relPath] = ProjectChecker.check(url: root.appendingPathComponent(e.relPath)) }
        let planner = Planner(root: root, reviewRoot: review, profile: profile)
        var input = PlannerInput(entries: scan.entries, duplicates: dups, projectChecks: checks)
        if flag("--curate") {
            let first = planner.build(input)
            let cur = PhotoCurator(root: root, profile: profile).curate(entries: scan.entries, excluded: Set(first.operations.filter { $0.kind != .move }.map { $0.source })) { st, d, t in FileHandle.standardError.write(Data("\r\(st) \(d)/\(t)   ".utf8)) }
            input.extraRemovals = cur.removals
            for s in cur.summaries { print("  \(s.unit): kept \(s.kept)/\(s.considered)") }
        }
        let plan = planner.build(input)
        var counts: [String: Int] = [:]; for o in plan.operations { counts["\(o.kind.rawValue)/\(o.reason.rawValue)", default: 0] += 1 }
        print("\nplan:", plan.operations.count, "operations,", plan.operations.filter { !$0.enabled }.count, "disabled")
        for (k, v) in counts.sorted(by: { $0.key < $1.key }) { print("  \(k): \(v)") }
        for w in plan.warnings.prefix(10) { print("  ⚠︎", w) }
        if let out = opt("--out") {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(plan).write(to: URL(fileURLWithPath: out)); print("saved", out)
        }
    } else {
        guard let pf = opt("--plan") else { usage() }
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: pf)))
        let ex = Executor(root: root, reviewRoot: review)
        let res = try ex.apply(plan: plan, store: store) { d, t in FileHandle.standardError.write(Data("\r\(d)/\(t)   ".utf8)) }
        print("\napplied:", res.applied, "failed:", res.failed.count, "journal:", res.journalDir?.path ?? "-")
        if let v = res.verification { print("verification ok:", v.ok, "files before/after:", v.before.files, v.after.files); v.problems.forEach { print("  ✗", $0) } }
    }

case "undo":
    guard let r = args.first, let rv = opt("--review"), let j = opt("--journal") else { usage() }
    let ex = Executor(root: URL(fileURLWithPath: r), reviewRoot: URL(fileURLWithPath: rv))
    let u = ex.undo(journalDir: URL(fileURLWithPath: j))
    print("restored:", u.restored, "problems:", u.problems.count); u.problems.forEach { print("  ✗", $0) }

case "report":
    guard let r = args.first, let rv = opt("--review"), let pf = opt("--plan"), let out = opt("--out") else { usage() }
    let root = URL(fileURLWithPath: r), review = URL(fileURLWithPath: rv)
    let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: pf)))
    var ver: VerificationReport? = nil
    if let j = opt("--journal"), let d = try? Data(contentsOf: URL(fileURLWithPath: j).appendingPathComponent("verification.json")) { ver = try? JSONDecoder().decode(VerificationReport.self, from: d) }
    let rp = ReportPDF(input: ReportInput(title: "تقرير الفرز", root: root, review: review, plan: plan, verification: ver, applied: flag("--applied")))
    rp.progress = { t, d, n in FileHandle.standardError.write(Data("\r\(t) \(d)/\(n)   ".utf8)) }
    try rp.write(to: URL(fileURLWithPath: out)); print("\nwrote", out)

case "consolidate":
    guard let f = args.first else { usage() }
    var opts = ConsolidationOptions()
    var i = 0
    func tagArg(_ v: String) -> FinderTag? { FinderTag(rawValue: v.lowercased()) }
    while i < args.count {
        switch args[i] {
        case "--search": if i + 1 < args.count { opts.searchRoots.append(args[i + 1]); i += 1 }
        case "--related": if i + 1 < args.count { opts.relatedRoots.append(args[i + 1]); i += 1 }
        case "--exclude": if i + 1 < args.count { opts.excludedSubfolders.append(args[i + 1]); i += 1 }
        case "--tag-unused": if i + 1 < args.count { opts.unusedTag = tagArg(args[i + 1]); i += 1 }
        case "--tag-used": if i + 1 < args.count { opts.usedTag = tagArg(args[i + 1]); i += 1 }
        case "--xml": if i + 1 < args.count { opts.timelineXMLs.append(args[i + 1]); i += 1 }
        case "--rename-unused": opts.markUnusedInName = true
        case "--cache": if i + 1 < args.count { opts.premiereCache = CachePolicy(rawValue: args[i + 1]) ?? .trash; i += 1 }
        case "--same-folder": opts.separateUnusedFolder = false
        case "--no-camera-groups": opts.groupByCamera = false
        default: break
        }
        i += 1
    }
    let folder = URL(fileURLWithPath: f)
    let plan = try Consolidator(folder: folder, profile: ProjectStore(root: folder).loadProfile(), options: opts).plan { FileHandle.standardError.write(Data("\($0)\n".utf8)) }
    var byCat: [String: (Int, Int64)] = [:]
    for it in plan.items { let c = (it.action == .copy ? "[نسخ] " : "") + it.category; byCat[c] = ((byCat[c]?.0 ?? 0) + 1, (byCat[c]?.1 ?? 0) + it.size) }
    print("عمليات:", plan.items.count, " مشاريع:", plan.projects.count, " مفقود:", plan.missing.count, " تحتاج انتباه:", plan.items.filter { $0.needsAttention }.count)
    for (k, v) in byCat.sorted(by: { $0.key < $1.key }) { print("  \(k): \(v.0)  (\(ByteCountFormatter.string(fromByteCount: v.1, countStyle: .file)))") }
    for p in plan.projects { print("  مشروع:", (p.original as NSString).lastPathComponent, "→", p.destination.replacingOccurrences(of: plan.folder + "/", with: ""), " ملفات \(p.mediaTotal) / على التايملاين \(p.mediaUsed)") }
    for m in plan.missing.prefix(10) { print("  ✗ مفقود:", m.referencedPath, "—", m.reason) }
    for w in plan.warnings { print("  ⚠︎", w) }
    if let out = opt("--out") { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; try e.encode(plan).write(to: URL(fileURLWithPath: out)); print("saved", out) }
    if flag("--apply") {
        let r = try ConsolidationExecutor(plan: plan).apply { t, d, n in FileHandle.standardError.write(Data("\r\(t) \(d)/\(n)   ".utf8)) }
        print("\nok:", r.ok, "نقل:", r.moved, "نسخ:", r.copied, "مشاريع:", r.rewritten, "ملفات قبل/بعد:", r.filesBefore, r.filesAfter, "سجل:", r.journalDir?.path ?? "-")
        r.projectChecks.forEach { print("  ✓", $0) }; r.problems.forEach { print("  ✗", $0) }
    }

case "consolidate-report":
    guard let j = args.first, let out = opt("--out") else { usage() }
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
    let plan = try dec.decode(ConsolidationPlan.self, from: Data(contentsOf: URL(fileURLWithPath: j).appendingPathComponent("consolidation-plan.json")))
    let r = ConsolidationReport(plan: plan)
    try r.write(to: URL(fileURLWithPath: out)); print("wrote", out)

case "consolidate-undo":
    guard let j = args.first else { usage() }
    let u = ConsolidationExecutor.undo(journalDir: URL(fileURLWithPath: j))
    print("استُرجع:", u.restored, "مشاكل:", u.problems.count); u.problems.forEach { print("  ✗", $0) }

case "relink-test":
    guard let pf = args.first, let s = opt("--search"), let out = opt("--out") else { usage() }
    let src = URL(fileURLWithPath: pf)
    let info = try PremiereProject.analyze(url: src)
    let loc = MediaLocator(searchRoots: [URL(fileURLWithPath: s)])
    var map: [String: String] = [:]; var found = 0, missing = 0, ambiguous = 0, inPlace = 0
    for m in info.media { guard let p = m.path else { continue }
        if FileManager.default.fileExists(atPath: p) { inPlace += 1; continue }
        switch loc.locate(originalPath: p, modTime: m.modDate) {
        case .found(let u): map[p] = u.path; found += 1
        case .ambiguous(let us): map[p] = us[0].path; ambiguous += 1
        default: missing += 1 } }
    let r = try PremiereRelinker.rewrite(xml: try PremiereProject.readXML(src), mapping: map, oldProjectDir: src.deletingLastPathComponent().path, newProjectDir: URL(fileURLWithPath: out).deletingLastPathComponent().path)
    try PremiereProject.writeXML(r.xml, to: URL(fileURLWithPath: out))
    let after = try PremiereProject.analyze(url: URL(fileURLWithPath: out))
    let offline = after.media.compactMap { $0.path }.filter { !FileManager.default.fileExists(atPath: $0) }
    print("ملفات:", info.media.count, "كانت متصلة:", inPlace, "أعيد ربطها:", found, "متعددة النسخ:", ambiguous, "لم يُعثر عليها:", missing)
    print("بعد: ملفات", after.media.count, "على التايملاين", after.media.filter { $0.usedOnTimeline }.count, "(قبل \(info.media.filter { $0.usedOnTimeline }.count))", "غير متصل", offline.count, "سليم:", ProjectChecker.check(url: URL(fileURLWithPath: out)) == .ok)
    offline.prefix(5).forEach { print("  ✗", $0) }

case "trash-check":
    let r = ExternalTrash.check()
    if let e = r.finderError { print("⚠︎ Finder:", e) }
    for v in r.volumes {
        print("\(v.atRisk ? "⚠️" : "✓")  \(v.mountPoint)  (\(v.fileSystem)\(v.noOwners ? ", noowners" : ""))")
        for s in v.stuckItems { print(v.atRisk ? "     عالق:" : "     في السلة (تُفرَغ عادي):", s) }
        if let c = v.cleanCommand { print("     الأمر:", c) }
    }

case "auto-plan", "auto-status":
    let cfg = AutoStore.loadConfig(); let o = AutoOrganizer(config: cfg, state: AutoStore.loadState())
    let fmt = { (b: Int64) in ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    let pl = o.plan()
    print("الحالة: \(cfg.paused ? "⏸ متوقف مؤقتاً" : cfg.enabled ? "▶︎ يعمل" : "معطّل")   |  الحذف النهائي: \(cfg.permanentDeleteApproved ? "مفعّل" : "غير مفعّل")  |  وجهة Documents: \(cfg.documentsDestination.map { $0 == .generalSection ? "06 - عام" : "حسب النوع (04 - مستندات …)" } ?? "لم تُحدَّد بعد")")
    let names: [(AutoMove.Kind, String)] = [(.folderRename, "إعادة تسمية مجلدات قائمة"), (.incoming, "ملفات جديدة في التنزيلات"), (.migration, "إخراج الملفات من مجلدات الامتدادات القديمة"), (.documents, "ملفات سائبة في Documents"), (.screenshot, "لقطات شاشة → مجلد «لقطات الشاشة»"), (.desktopToTrash, "منتهية → السلة الآن")]
    for (k, title) in names {
        let ms = pl.moves.filter { $0.kind == k }
        print("\n■ \(title): \(ms.count)" + (ms.isEmpty ? "" : "  (\(fmt(ms.reduce(0) { $0 + $1.size })))"))
        for m in ms.prefix(cmd == "auto-plan" ? (flag("--all") ? 100000 : 6) : 0) { print("   \((m.from as NSString).lastPathComponent)\n      من: \(m.from)\n      إلى: \(m.to)\(m.note.map { "   [\($0)]" } ?? "")") }
        if ms.count > 6 && cmd == "auto-plan" && !flag("--all") { print("   … و\(ms.count - 6) أخرى (للقائمة الكاملة: fo auto-plan --all)") }
    }
    print("\n■ سطح المكتب — عناصر بمدة: \(pl.desktopPending.count)  (لقطات: \(pl.desktopPending.filter(\.screenshot).count))")
    for d in pl.desktopPending.sorted(by: { $0.deadline < $1.deadline }).prefix(cmd == "auto-plan" ? 40 : 0) { print("   \(d.screenshot ? "📷" : "•") \((d.path as NSString).lastPathComponent)   ← \(d.deadline.formatted(date: .abbreviated, time: .shortened))") }
    print("■ تنتظر الاستقرار: \(pl.waitingToSettle.count)   |  متروكة: \(pl.skipped.count)   |  في السلة بجدول حذف: \(pl.trashPending.count)")
    if pl.needsDocumentsAnswer { print("⚠︎ يلزم جوابك: وجهة ملفات Documents") }
    if pl.needsMigrationAnswer { print("⚠︎ يلزم جوابك: إخراج الملفات من مجلدات الامتدادات القديمة") }
    if let b = pl.deletionBlockedReason { print("⚠︎ \(b)") }

case "auto-tick":
    guard flag("--yes") else { print("معاينة فقط. أضف --yes للتنفيذ (استخدم auto-plan لرؤية التفاصيل)."); exit(0) }
    let cfg = AutoStore.loadConfig(); let o = AutoOrganizer(config: cfg, state: AutoStore.loadState())
    o.health = AutoHealth(notificationsAuthorized: flag("--notifications-ok") ? true : nil)
    let r = o.tick()
    AutoStore.saveState(o.state)
    print("نُقل \(r.moved)، أُعيدت تسميته \(r.renamed)، إلى السلة \(r.trashed)، حُذف نهائياً \(r.deleted)، فشل \(r.failed)")
    for n in r.notices { print("🔔 \(n.title): \(n.body)") }
    for e in r.errors.prefix(10) { print("✗", e) }

case "auto-undo":
    let o = AutoOrganizer(config: AutoStore.loadConfig(), state: AutoStore.loadState())
    let n = o.undoLast(Int(args.first ?? "1") ?? 1); AutoStore.saveState(o.state); print("تم التراجع عن \(n) عملية")

case "auto-config":
    var c = AutoStore.loadConfig()
    if let d = opt("--documents") { c.documentsDestination = d == "general" ? .generalSection : .documentsSection }
    if flag("--approve-delete") { c.permanentDeleteApproved = true }
    if flag("--revoke-delete") { c.permanentDeleteApproved = false }
    if flag("--approve-migration") { c.migrationApproved = true }
    if flag("--pause") { c.paused = true }
    if flag("--resume") { c.paused = false }
    AutoStore.saveConfig(c); print("تم الحفظ في", AutoStore.dir.path)

case "deep-scan", "deep-clean":
    let minMB = Double(opt("--min-mb") ?? "1") ?? 1
    let externals = args.enumerated().filter { $0.element == "--external" && $0.offset + 1 < args.count }.map { URL(fileURLWithPath: args[$0.offset + 1]) }
    var o = DeepScanOptions(systemRoots: DeepScanOptions.defaultSystemRoots(), externalRoots: externals.isEmpty ? DeepScanOptions.defaultExternalRoots() : externals)
    o.minSize = Int64(minMB * 1_000_000)
    let fmt = { (b: Int64) in ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    if !flag("--no-projects") { print("• قراءة مشاريع Premiere لمعرفة الملفات المرتبطة …"); o.referencedPaths = DeepScanner.projectReferences(in: o.externalRoots + [URL(fileURLWithPath: NSHomeDirectory() + "/Documents")]) ; print("  ملفات مرتبطة بمشاريع:", o.referencedPaths.count) }
    print("• أقراص المشاريع:", o.externalRoots.map(\.path).joined(separator: " | "))
    let free0 = FreeSpace.available()
    let rep = DeepScanner.scan(o, progress: { print("  \($0)") })
    let saveDir = AutoStore.dir.deletingLastPathComponent().appendingPathComponent("DeepScan"); try? FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? enc.encode(rep) { try? data.write(to: saveDir.appendingPathComponent("last-scan.json")); print("• حُفظ تقرير الفحص: \(saveDir.path)/last-scan.json") }
    print("\nفُحص \(rep.filesSeen) ملف في \(String(format: "%.0f", rep.seconds)) ث   |   المساحة الحرة الحقيقية الآن: \(fmt(free0))")
    print("\n══ لوحة قرص النظام ══")
    for (k, v) in rep.safeByCategory.sorted(by: { $0.value > $1.value }) { print(String(format: "  %-24@ %@", k as NSString, fmt(v) as NSString)) }
    print("  ─────────────\n  قابل للاسترداد (SAFE_DUPLICATE): \(fmt(rep.safeBytes))  — \(rep.count(.safeDuplicate)) نسخة")
    print("  تحتاج تحققاً (VERIFY_FIRST): \(rep.count(.verifyFirst))   محمية (PROTECTED): \(rep.count(.protected))   تحتاج مراجعة (REVIEW_REQUIRED): \(rep.count(.reviewRequired))")
    if !rep.protectedPaths.isEmpty { print("\n⚠︎ مسارات لم يسمح macOS بفحصها (\(rep.protectedPaths.count)):"); for x in rep.protectedPaths.prefix(10) { print("   \(x.path)") } }
    if cmd == "deep-scan" {
        for g in rep.groups.prefix(flag("--all") ? 100000 : 12) {
            print("\n■ \(fmt(g.size)) × \(g.duplicates.count)   SHA-256 \(g.sha256.prefix(12))…")
            print("   ✓ النسخة المعتمدة: \(g.primary?.path ?? "— لا توجد —")")
            for d in g.duplicates { print("   • [\(d.verdict.rawValue)] \(d.copy.path)\n        \(d.reason)") }
        }
    } else {
        guard flag("--yes") else { print("\nمعاينة فقط. أضف --yes للتنفيذ."); exit(0) }
        let policy = DeletionPolicy(rawValue: opt("--policy") ?? "trash") ?? .trash
        let o2 = DeepExecutor.clean(groups: rep.groups, policy: policy, reviewFolder: opt("--review").map { URL(fileURLWithPath: $0) }, allowedRoots: o.systemRoots, referencedPaths: o.referencedPaths)
        print("\nأُزيل \(o2.removed) ملف (\(fmt(o2.bytesRemoved)))   |   المسترد فعلياً من المساحة الحرة: \(fmt(o2.actuallyRecovered))")
        for r in o2.refused.prefix(10) { print("  ✗ رُفض: \(r.path) — \(r.reason)") }
        print("السجل الدائم:", DeepExecutor.defaultLogURL.path)
    }

case "backup-scan", "backup-clean":
    let fmt = { (b: Int64) in ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    let rep = AppBackupCleaner.scan()
    print("المساحة الحرة الحقيقية الآن: \(fmt(FreeSpace.available()))   (فحص في \(String(format: "%.1f", rep.seconds)) ث)\n")
    for v in [BackupVerdict.safeToDelete, .verifyFirst, .protected] {
        let xs = rep.items.filter { $0.verdict == v }
        print("■ \(v.rawValue): \(xs.count) عنصر — \(fmt(rep.bytes(v)))")
        for i in xs.prefix(flag("--all") ? 100000 : 12) { print("   \(fmt(i.bytes).padding(toLength: 9, withPad: " ", startingAt: 0)) [\(i.kind.rawValue)] \(i.title)\n        \(i.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))\n        \(i.reason)  (\(i.files) ملف، آخر تعديل \(i.newest.formatted(date: .abbreviated, time: .omitted)))") }
        if xs.count > 12 && !flag("--all") { print("   … و\(xs.count - 12) أخرى (--all للقائمة الكاملة)") }
        print("")
    }
    print("لوحة قابل للاسترداد:"); for (k, b) in rep.safeByKind.sorted(by: { $0.value > $1.value }) { print("   \(k.padding(toLength: 28, withPad: " ", startingAt: 0)) \(fmt(b))") }
    print("   ─────\n   الإجمالي القابل للاسترداد: \(fmt(rep.safeBytes))")
    if cmd == "backup-clean" {
        guard flag("--yes") else { print("\nمعاينة فقط. أضف --yes للتنفيذ."); exit(0) }
        let policy = DeletionPolicy(rawValue: opt("--policy") ?? "trash") ?? .trash
        let approved = Set(args.enumerated().filter { $0.element == "--approve" && $0.offset + 1 < args.count }.map { args[$0.offset + 1] })
        let o = AppBackupExecutor.clean(rep.items, policy: policy, approvedVerify: approved, reviewFolder: opt("--review").map { URL(fileURLWithPath: $0) })
        print("\nأُزيل \(o.removed) عنصر (\(fmt(o.bytes)))   |   المسترد فعلياً من المساحة الحرة: \(fmt(o.actuallyRecovered))")
        for r in o.refused.prefix(10) { print("  ✗ رُفض: \(r.path) — \(r.reason)") }
        print("السجل الدائم:", DeepExecutor.defaultLogURL.path)
    }

case "trash-purge":
    let wanted = opt("--volume")
    let only = args.enumerated().filter { $0.element == "--only" && $0.offset + 1 < args.count }.map { args[$0.offset + 1] }
    let go = flag("--yes")
    let fmt = { (b: Int64) in ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    for t in TrashPurger.targets() where wanted == nil || t.volume == wanted {
        let inv = TrashPurger.inventory(t)
        print("\n\(t.isExternal ? "قرص" : "الجهاز"): \(t.volume)  (\(t.path))")
        if inv.isEmpty { print("   السلة فارغة ✓"); continue }
        for i in inv { print("   \(i.onlyMetadata ? "◦ هيكل فارغ" : "• ") \(i.name)  —  \(i.files) ملف، \(i.folders) مجلد، \(i.appleDouble) ملف ._  (\(fmt(i.bytes)))") }
        let filter: Set<String>? = only.isEmpty ? nil : Set(only)
        let r = TrashPurger.purge(t, only: filter, dryRun: !go, progress: { r, cur in print("   … \(r.removedFiles) ملف — \(cur)") })
        print(go ? "   حُذف: \(r.removedFiles) ملف و\(r.removedFolders) مجلد (\(fmt(r.bytesFreed))) في \(String(format: "%.1f", r.seconds)) ث"
                 : "   معاينة فقط — سيُحذف: \(r.removedFiles) ملف و\(r.removedFolders) مجلد (\(fmt(r.bytesFreed))). أضف --yes للتنفيذ")
        if go {
            for f in r.failures.prefix(10) { print("   ✗ \(String(cString: strerror(f.code))): \(f.path)") }
            if r.needsFullDiskAccess { print("   ⚠︎ macOS منع الوصول: امنح الطرفية/البرنامج «الوصول الكامل للقرص») من الخصوصية والأمان") }
            if r.needsDiskRepair {
                print("   ⚠︎ \(r.unreachable.count) مدخل تالف في القرص لا يمكن حذفه باسمه — يلزم إصلاح القرص:")
                for u in r.unreachable.prefix(5) { print("       ", u) }
                if let c = TrashPurger.repairCommand(volume: t.volume) { print("     الأمر (يفصل القرص أولاً):  sudo \(c)") }
            }
            print(r.isEmpty ? "   ✓ السلة فارغة تماماً" : "   المتبقي: \(r.remaining)")
        }
    }

case "adobe-scan":
    for i in AdobeCleaner.scanSystem() {
        print(String(format: "%-9@ %8@  %5d ملف  %4d صورة  %@", i.level.rawValue as NSString, ByteCountFormatter.string(fromByteCount: i.size, countStyle: .file) as NSString, i.files, i.images, i.title as NSString))
    }
    if let r = args.first { print("--- قرص:", r); for i in AdobeCleaner.scanExternal(root: URL(fileURLWithPath: r)).prefix(30) { print("  ", ByteCountFormatter.string(fromByteCount: i.size, countStyle: .file), i.path) } }

case "system-scan":
    let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
    for i in SystemCleaner.scan(runningBundleIDs: running) {
        print(String(format: "%-9@ %9@  %@", i.level.rawValue as NSString, ByteCountFormatter.string(fromByteCount: i.size, countStyle: .file) as NSString, i.title as NSString))
    }

case "apps":
    let days = Int(args.first ?? "90") ?? 90
    let all = AppUsage.installedApps()
    let stale = AppUsage.stale(all, days: days)
    print("برامج مثبّتة:", all.count, " غير مستخدمة منذ \(days) يوماً:", stale.count, " (\(ByteCountFormatter.string(fromByteCount: stale.reduce(0) { $0 + $1.size }, countStyle: .file)))")
    for a in stale { print(String(format: "  %5d يوم  %9@  %@%@", a.daysUnused ?? -1, ByteCountFormatter.string(fromByteCount: a.size, countStyle: .file) as NSString, a.name as NSString, a.isAdobe ? "  [Adobe]" : "")) }

case "scout":
    let t = Date()
    let r = DriveScout.scanAll(DriveScout.connectedVolumes(), structureNames: StructureTemplate.standard.allNames)
    print("مجلدات غير مرتبة: \(r.findings.count) — الزمن \(String(format: "%.1f", Date().timeIntervalSince(t))) ث")
    if !r.unresponsive.isEmpty { print("⚠︎ أقراص لا تستجيب (تُخطّيت):", r.unresponsive.joined(separator: "، ")) }
    for x in r.findings.prefix(15) { print("   [\(x.volume)] \(x.name) — فيديو \(x.videos) صوت \(x.audios) صور \(x.photos) مشاريع \(x.projects) — \(x.reason)") }
    exit(0)

case "distance":
    guard args.count >= 2, let a = PhotoAnalyzer.analyze(URL(fileURLWithPath: args[0])), let b = PhotoAnalyzer.analyze(URL(fileURLWithPath: args[1])) else { print("تعذّر التحليل"); exit(1) }
    print(String(format: "%.4f", PhotoAnalyzer.distance(a, b) ?? -1), "sharp \(Int(a.sharpness))/\(Int(b.sharpness)) faces \(a.faces.count)/\(b.faces.count)")
default: usage()
}
