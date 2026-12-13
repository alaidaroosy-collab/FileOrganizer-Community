import SwiftUI
import AppKit
import UniformTypeIdentifiers
import FOCore

// MARK: - backend (the face engine runs as the `tools/facesearch` helper for now; a native Swift engine replaces it later)

struct FaceHit: Identifiable, Decodable, Hashable {
    var id: String { path }
    var path: String
    var kind: String
    var score: Double
    var tier: String
    var face_id: Int?
    var segments: [[Double]]?
    var online: Bool?
    var idx = 0                               // position in results.json = thumbnail number
    var isVideo: Bool { kind == "video" }
    enum CodingKeys: String, CodingKey { case path, kind, score, tier, face_id, segments, online }
    var timeText: String {
        guard let s = segments, !s.isEmpty else { return "" }
        func mmss(_ ms: Double) -> String { let t = Int(ms / 1000); return String(format: "%d:%02d", t / 60, t % 60) }
        return s.prefix(6).map { $0.count >= 2 && $0[1] > $0[0] ? "\(mmss($0[0]))–\(mmss($0[1]))" : mmss($0[0]) }.joined(separator: " · ") + (s.count > 6 ? " …" : "")
    }
}

struct FaceIndexStats: Decodable { var files = 0, images = 0, videos = 0, faces = 0, withFaces = 0, lastUpdate: Double? = nil }

private final class LineBuffer: @unchecked Sendable { var data = Data(); var tail: [String] = [] }

final class ToolRunner: @unchecked Sendable {
    private(set) var process: Process?
    func interrupt() { process?.interrupt() }
    func run(args: [String], lowPriority: Bool = false, onLine: @escaping @Sendable (String) -> Void) async -> (code: Int32, tail: [String]) {
        await withCheckedContinuation { (cont: CheckedContinuation<(code: Int32, tail: [String]), Never>) in
            let p = Process()
            if lowPriority { p.executableURL = URL(fileURLWithPath: "/usr/bin/nice"); p.arguments = ["-n", "10", "/usr/bin/python3", "-E", "-B"] + args }
            else { p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.arguments = ["-E", "-B"] + args }
            var env = ProcessInfo.processInfo.environment; env["PYTHONUNBUFFERED"] = "1"; p.environment = env
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
            let lock = NSLock(); let box = LineBuffer()
            pipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData; guard !d.isEmpty else { return }
                lock.lock(); box.data.append(d)
                while let r = box.data.firstRange(of: Data([0x0A])) {
                    let line = String(decoding: box.data[..<r.lowerBound], as: UTF8.self); box.data.removeSubrange(..<r.upperBound)
                    if line.contains("WARN") || line.contains("DecompressionBomb") || line.contains("warnings.warn") { continue }
                    box.tail.append(line); if box.tail.count > 40 { box.tail.removeFirst() }
                    onLine(line)
                }
                lock.unlock()
            }
            p.terminationHandler = { pr in
                pipe.fileHandleForReading.readabilityHandler = nil
                lock.lock(); let t = box.tail; lock.unlock()
                cont.resume(returning: (pr.terminationStatus, t))
            }
            do { try p.run(); process = p } catch { cont.resume(returning: (-1, [error.localizedDescription])) }
        }
    }
}

@MainActor
final class FaceSearchModel: ObservableObject {
    static let shared = FaceSearchModel()

    enum Phase { case idle, indexing, searching, tagging }
    enum Tier: String, CaseIterable, Identifiable { case strong = "قوي", candidate = "قوي + مرشّح", all = "الكل (فيه أخطاء)"
        var id: String { rawValue }
        var minScore: Double { switch self { case .strong: return 0.50; case .candidate: return 0.45; case .all: return 0.0 } }
    }
    struct Counters { var done = 0, total = 0, strongImg = 0, strongVid = 0, candImg = 0, candVid = 0 }

    @Published var refs: [URL] = []
    @Published var name = ""
    @Published var wantImages = true
    @Published var wantVideos = true
    @Published var phase: Phase = .idle
    @Published var status = ""
    @Published var progress: Double?
    @Published var indexNote = ""                 // what the archive updater is doing / did last
    @Published var stats = FaceIndexStats()
    @Published var counters = Counters()
    @Published var searchStart: Date?
    @Published var hits: [FaceHit] = []
    @Published var resultDir: URL?
    @Published var confirmed: Set<String> = []
    @Published var rejected: Set<String> = []
    @Published var tier: Tier = .strong
    @Published var message: String?
    @Published var searched = false
    @Published var autoUpdate: Bool { didSet { UserDefaults.standard.set(autoUpdate, forKey: "faceAutoUpdate") } }
    private let runner = ToolRunner()
    private var mountObserver: NSObjectProtocol?
    private var timer: Timer?
    private var started = false

    init() { autoUpdate = UserDefaults.standard.object(forKey: "faceAutoUpdate") as? Bool ?? true }

    var busy: Bool { phase != .idle }
    var kinds: String { wantImages && wantVideos ? "all" : wantImages ? "image" : "video" }
    var canSearch: Bool { !busy && !refs.isEmpty && (wantImages || wantVideos) && stats.faces > 0 }
    var whyNot: String? {
        if refs.isEmpty { return "أضف صورة واحدة على الأقل للشخص" }
        if !wantImages && !wantVideos { return "اختر صوراً أو فيديو أو الاثنين" }
        if stats.faces == 0 { return "الأرشيف فارغ بعد — اضغط «حدّث الأرشيف الآن» أولاً" }
        if phase == .indexing { return "ينتظر انتهاء تحديث الأرشيف" }
        return nil
    }
    /// Run from the checkout, or set FO_PROJECT_ROOT to an existing checkout.
    static let projectRoot: String = {
        let configured = ProcessInfo.processInfo.environment["FO_PROJECT_ROOT"] ?? ""
        return configured.isEmpty ? FileManager.default.currentDirectoryPath : (configured as NSString).expandingTildeInPath
    }()
    var tool: URL? {
        let u = URL(fileURLWithPath: Self.projectRoot + "/tools/facesearch/facesearch.py")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
    var shown: [FaceHit] { hits.filter { $0.score >= tier.minScore && !rejected.contains($0.path) } }
    func count(_ t: Tier) -> Int { hits.filter { $0.score >= t.minScore && !rejected.contains($0.path) }.count }
    func thumb(_ h: FaceHit) -> NSImage? { resultDir.flatMap { NSImage(contentsOf: $0.appendingPathComponent("thumbs/\(h.idx).jpg")) } }
    var lastUpdateText: String {
        guard let t = stats.lastUpdate, t > 0 else { return "لم يُحدَّث بعد" }
        let f = RelativeDateTimeFormatter(); f.locale = Locale(identifier: "ar"); f.unitsStyle = .full
        return "آخر تحديث " + f.localizedString(for: Date(timeIntervalSince1970: t), relativeTo: Date())
    }

    private func run(_ args: [String], low: Bool = false, onLine: @escaping @Sendable (String) -> Void = { _ in }) async -> (code: Int32, tail: [String]) {
        guard let t = tool else { return (-1, ["مسار المشروع غير متاح أو الأداة غير موجودة. اضبط FO_PROJECT_ROOT: " + Self.projectRoot + "/tools/facesearch/facesearch.py"]) }
        return await runner.run(args: [t.path] + args, lowPriority: low, onLine: onLine)
    }

    func refreshStats() {
        Task {
            let r = await run(["stats", "--json"])
            if let line = r.tail.last(where: { $0.hasPrefix("{") }), let d = line.data(using: .utf8), let s = try? JSONDecoder().decode(FaceIndexStats.self, from: d) { stats = s }
        }
    }

    // MARK: archive: built once, then only what is new or changed is read (automatically)

    /// Starts watching: updates the archive when FO opens, when a disk is connected, and every few hours while FO is open.
    func startAutoUpdate() {
        guard !started else { return }; started = true
        refreshStats()
        mountObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in try? await Task.sleep(nanoseconds: 20_000_000_000); self?.updateArchive(automatic: true) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3 * 3600, repeats: true) { [weak self] _ in Task { @MainActor in self?.updateArchive(automatic: true) } }
        Task { try? await Task.sleep(nanoseconds: 8_000_000_000); self.updateArchive(automatic: true) }
    }

    func updateArchive(automatic: Bool = false) {
        guard !busy else { return }
        if automatic {
            guard autoUpdate else { return }
            if let t = stats.lastUpdate, t > 0, Date().timeIntervalSince1970 - t < 2 * 3600 { return }     // updated recently: nothing to do
        }
        phase = .indexing; progress = nil; message = nil
        indexNote = automatic ? "تحديث الأرشيف تلقائياً (الجديد فقط)…" : "جارٍ تحديث الأرشيف…"
        let rx = try? NSRegularExpression(pattern: #"(\d+)/(\d+) ملف \| (\d+) وجه .*المتبقي ≈ (\d+) دقيقة"#)
        Task {
            while phase == .indexing { try? await Task.sleep(nanoseconds: 20_000_000_000); if phase == .indexing { refreshStats() } }
        }
        Task {
            let r = await run(["index", "--workers", automatic ? "3" : "6"], low: automatic) { line in
                if line.contains("للفحص الآن") || line.contains("الأرشيف محدّث") {
                    Task { @MainActor in self.indexNote = line.replacingOccurrences(of: "• ", with: "").replacingOccurrences(of: "✓ ", with: "") }
                }
                guard let rx, let m = rx.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return }
                func g(_ i: Int) -> Int { Int((line as NSString).substring(with: m.range(at: i))) ?? 0 }
                let done = g(1), total = max(g(2), 1), faces = g(3), mins = g(4)
                Task { @MainActor in
                    self.progress = Double(done) / Double(total)
                    self.indexNote = "يقرأ الملفات الجديدة: \(done) من \(total) · \(faces) وجه · المتبقي نحو \(mins) دقيقة"
                }
            }
            phase = .idle; progress = nil
            if r.code == 0 || r.code == 130 { indexNote = "الأرشيف محدّث" }
            else { indexNote = r.tail.last(where: { !$0.isEmpty }) ?? "توقف التحديث" }
            refreshStats()
        }
    }
    func stopUpdate() { runner.interrupt() }

    // MARK: reference photos

    func addRefs(_ urls: [URL]) {
        let imgs = urls.filter { ["jpg", "jpeg", "png", "heic", "tif", "tiff", "webp", "bmp"].contains($0.pathExtension.lowercased()) }
        for u in imgs where !refs.contains(u) && refs.count < 5 { refs.append(u) }
    }

    // MARK: search (reads the archive, with live counters)

    func search(refine: Bool = false) {
        guard canSearch else { return }
        phase = .searching; status = ""; message = nil; counters = Counters(); searchStart = Date(); progress = 0
        if !refine { hits = []; searched = false }
        var args = ["query", "--refs"] + refs.map(\.path) + ["--name", name.isEmpty ? "شخص" : name, "--json", "--loose", "--top", "600", "--kinds", kinds]
        if refine { args += ["--also-face"] + hits.filter { confirmed.contains($0.path) }.compactMap { $0.face_id.map(String.init) } }
        Task {
            let r = await run(args) { line in
                let p = line.split(separator: " ")
                if p.count == 7, p[0] == "SCAN", let a = Int(p[1]), let b = Int(p[2]), let c = Int(p[3]), let d = Int(p[4]), let e = Int(p[5]), let f = Int(p[6]) {
                    Task { @MainActor in self.counters = Counters(done: a, total: b, strongImg: c, strongVid: d, candImg: e, candVid: f); self.progress = Double(a) / Double(max(b, 1)) }
                }
            }
            phase = .idle; progress = nil
            guard r.code == 0 else { message = r.tail.last(where: { !$0.isEmpty }) ?? "فشل البحث"; return }
            guard let dirLine = r.tail.last(where: { $0.hasPrefix("RESULT_DIR=") }) else { status = "لا توجد نتائج"; hits = []; searched = true; return }
            let dir = URL(fileURLWithPath: String(dirLine.dropFirst("RESULT_DIR=".count)))
            resultDir = dir
            if let d = try? Data(contentsOf: dir.appendingPathComponent("results.json")), var arr = try? JSONDecoder().decode([FaceHit].self, from: d) {
                for i in arr.indices { arr[i].idx = i }
                hits = arr
            }
            if !refine { confirmed = []; rejected = [] }
            searched = true
            let secs = Int(Date().timeIntervalSince(searchStart ?? Date()))
            status = "انتهى البحث خلال \(secs) ثانية · \(count(.strong)) تطابق قوي و\(count(.candidate) - count(.strong)) مرشّح"
        }
    }

    func tagConfirmed() {
        guard let dir = resultDir, !confirmed.isEmpty, !busy else { return }
        phase = .tagging; status = "وسم الملفات المؤكدة في Finder…"
        let list = dir.appendingPathComponent("confirmed.json")
        try? JSONSerialization.data(withJSONObject: Array(confirmed)).write(to: list)
        let tag = name.isEmpty ? "شخص" : name
        Task {
            let r = await run(["tag", "--results", dir.path, "--name", tag, "--paths-json", list.path, "--yes"])
            phase = .idle; status = r.tail.last ?? ""
        }
    }
}

// MARK: - screen: four numbered steps

private func num(_ n: Int) -> String { NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal) }

struct StepTitle: View {
    let n: Int; let title: String; var done = false
    var body: some View {
        HStack(spacing: 10) {
            Text(done ? "✓" : "\(n)").font(.system(size: 15, weight: .bold)).foregroundStyle(Brand.ink).frame(width: 28, height: 28)
                .background(Circle().fill(LinearGradient(colors: [Brand.yellow, Brand.yellowDeep], startPoint: .top, endPoint: .bottom)))
            Text(title).font(FO.heading)
        }
    }
}

struct FaceSearchView: View {
    @ObservedObject private var f = FaceSearchModel.shared
    @State private var dropping = false
    @State private var showImporter = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    archiveCard
                    step1
                    step2
                    step3
                    if let m = f.message { Text(m).font(FO.body).foregroundStyle(.red).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.08))) }
                    if f.searched { resultsPanel }
                }.padding(20)
            }
            if f.searched { footer }
        }
        .onAppear { f.startAutoUpdate(); f.refreshStats() }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.image], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { f.addRefs(urls) }
        }
    }

    var header: some View {
        HStack(spacing: 12) {
            IconChip(symbol: "person.crop.rectangle.stack.fill", size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text("البحث عن شخص").font(FO.title)
                Text("أضف صور وجهه، فيجد FO كل الصور والفيديوهات التي يظهر فيها على جهازك وكل الأقراص.").font(FO.small).foregroundStyle(.secondary)
            }
            Spacer()
            InfoTip(text: "كل شيء يعمل على جهازك ولا يُرفع شيء. بصمات الوجوه بيانات حيوية تبقى في أرشيف محلي. النتائج للمراجعة وليست حكماً آلياً: الدقة أقل مع الأطفال بعد سنوات والوجه الجانبي والنظارة الشمسية والكمامة والوجوه الصغيرة.")
        }
    }

    /// The archive: read once, then only new or changed files are read — so every later search is fast.
    var archiveCard: some View {
        Panel {
            HStack(spacing: 12) {
                Image(systemName: "externaldrive.fill.badge.checkmark").font(.system(size: 22)).foregroundStyle(Brand.accent)
                VStack(alignment: .leading, spacing: 3) {
                    if f.stats.files > 0 {
                        Text("الأرشيف: \(num(f.stats.files)) ملف (\(num(f.stats.images)) صورة · \(num(f.stats.videos)) فيديو) · \(num(f.stats.faces)) وجه").font(FO.body.weight(.semibold))
                    } else { Text("الأرشيف فارغ — أول تحديث يقرأ كل الملفات مرة واحدة").font(FO.body.weight(.semibold)) }
                    Text(f.phase == .indexing && !f.indexNote.isEmpty ? f.indexNote : (f.indexNote.isEmpty ? f.lastUpdateText : f.indexNote + " · " + f.lastUpdateText)).font(FO.small).foregroundStyle(.secondary)
                }
                Spacer()
                if f.phase == .indexing { Button("إيقاف") { f.stopUpdate() } }
                else { Button("حدّث الأرشيف الآن") { f.updateArchive() }.disabled(f.busy) }
            }
            if f.phase == .indexing { if let p = f.progress { ProgressView(value: p).tint(Brand.accent) } else { ProgressView().controlSize(.small) } }
            Toggle(isOn: $f.autoUpdate) { Text("تحديث الأرشيف تلقائياً: عند فتح FO وعند توصيل قرص وكل 3 ساعات، فيقرأ الصور الجديدة فقط ولا يعيد القديمة").font(FO.small) }
                .toggleStyle(.checkbox)
        }
    }

    var step1: some View {
        Panel {
            StepTitle(n: 1, title: "أضف صور الشخص", done: !f.refs.isEmpty)
            HStack(spacing: 10) {
                ForEach(f.refs, id: \.self) { u in
                    ZStack(alignment: .topLeading) {
                        if let img = NSImage(contentsOf: u) { Image(nsImage: img).resizable().scaledToFill().frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 10)) }
                        Button { f.refs.removeAll { $0 == u } } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(.white, .black.opacity(0.65)) }.buttonStyle(.plain).padding(4)
                    }
                }
                if f.refs.count < 5 {
                    Button { showImporter = true } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "photo.badge.plus").font(.system(size: 24, weight: .semibold))
                            Text(f.refs.isEmpty ? "اختر صوراً من الجهاز" : "أضف صورة").font(FO.small.weight(.semibold))
                            Text("أو اسحبها هنا").font(.system(size: 11)).foregroundStyle(.secondary)
                        }.frame(width: 150, height: 96)
                        .background(RoundedRectangle(cornerRadius: 10).fill(dropping ? Brand.soft : Color.clear))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).foregroundStyle(dropping ? Brand.accent : .secondary))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                for p in providers { _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in f.addRefs([url]) } } } }
                return true
            }
            TextField("اسم الشخص (للتقرير والوسم)", text: $f.name).textFieldStyle(.roundedBorder).font(FO.body).frame(maxWidth: 360)
            Text("من 1 إلى 3 صور بزوايا وإضاءة مختلفة، ووجه واحد واضح في كل صورة.").font(FO.small).foregroundStyle(.secondary)
        }
    }

    var step2: some View {
        Panel {
            StepTitle(n: 2, title: "ماذا تريد أن يبحث عنه؟")
            HStack(spacing: 10) {
                KindChip(title: "صور", symbol: "photo.fill", on: $f.wantImages)
                KindChip(title: "فيديو", symbol: "film.fill", on: $f.wantVideos)
            }
            Text("إن لم تحتج الفيديو أوقفه فيُبحث في الصور فقط وتكون النتائج أسرع وأنظف.").font(FO.small).foregroundStyle(.secondary)
        }
    }

    var step3: some View {
        Panel {
            StepTitle(n: 3, title: "ابدأ البحث", done: f.searched)
            HStack(spacing: 12) {
                Button { f.search() } label: {
                    HStack(spacing: 8) { Image(systemName: "magnifyingglass"); Text(f.searched ? "ابحث من جديد" : "ابدأ البحث") }.font(.system(size: 16, weight: .bold)).padding(.horizontal, 18).padding(.vertical, 6)
                }.buttonStyle(.brand).controlSize(.large).disabled(!f.canSearch)
                if let why = f.whyNot, f.phase != .searching { Text(why).font(FO.small).foregroundStyle(.secondary) }
            }
            if f.phase == .searching { liveCounters }
        }
    }

    /// Live: how many files were read, and how many of them are the person — updating while it searches.
    var liveCounters: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: f.progress ?? 0).tint(Brand.accent)
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("تم فحص").font(FO.small).foregroundStyle(.secondary)
                    Text("\(num(f.counters.done)) من \(num(f.counters.total)) ملف").font(.system(size: 18, weight: .bold)).monospacedDigit()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("وُجد للشخص").font(FO.small).foregroundStyle(.secondary)
                    HStack(spacing: 14) {
                        if f.wantImages { Label("\(num(f.counters.strongImg)) صورة", systemImage: "photo").font(.system(size: 18, weight: .bold)).foregroundStyle(Brand.accent).monospacedDigit() }
                        if f.wantVideos { Label("\(num(f.counters.strongVid)) فيديو", systemImage: "film").font(.system(size: 18, weight: .bold)).foregroundStyle(Brand.accent).monospacedDigit() }
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("مرشّحون للمراجعة").font(FO.small).foregroundStyle(.secondary)
                    Text("+ \(num(max(f.counters.candImg - f.counters.strongImg, 0) + max(f.counters.candVid - f.counters.strongVid, 0)))").font(.system(size: 18, weight: .bold)).monospacedDigit()
                }
                if let t = f.searchStart { TimelineView(.periodic(from: t, by: 0.5)) { ctx in
                    VStack(alignment: .leading, spacing: 2) { Text("الوقت").font(FO.small).foregroundStyle(.secondary); Text("\(Int(ctx.date.timeIntervalSince(t))) ث").font(.system(size: 18, weight: .bold)).monospacedDigit() }
                } }
            }
        }
    }

    var resultsPanel: some View {
        Panel {
            StepTitle(n: 4, title: "راجع النتائج")
            HStack(spacing: 12) {
                Picker("", selection: $f.tier) { ForEach(FaceSearchModel.Tier.allCases) { t in Text("\(t.rawValue) (\(f.count(t)))").tag(t) } }
                    .pickerStyle(.segmented).frame(maxWidth: 520)
                Spacer()
                if !f.confirmed.isEmpty { Text("مؤكَّد: \(f.confirmed.count)").font(FO.body.weight(.semibold)).foregroundStyle(Brand.accent) }
            }
            if !f.status.isEmpty { Text(f.status).font(FO.body).foregroundStyle(.secondary) }
            Text("انقر على الصورة لتأكيد أنها هو. انقر بزر الفأرة الأيمن لإخفاء ما ليس هو أو لإظهاره في Finder.").font(FO.small).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                ForEach(f.shown.prefix(300)) { h in HitCell(hit: h, image: f.thumb(h), confirmed: f.confirmed.contains(h.path)) {
                    if f.confirmed.contains(h.path) { f.confirmed.remove(h.path) } else { f.confirmed.insert(h.path) }
                } reject: { f.rejected.insert(h.path); f.confirmed.remove(h.path) } }
            }
            if f.shown.count > 300 { Text("المعروض أول 300 من \(f.shown.count). ضيّق الفئة أو أكّد ثم أعد البحث.").font(FO.small).foregroundStyle(.secondary) }
        }
    }

    var footer: some View {
        FooterBar {
            if let d = f.resultDir { Button("فتح التقرير") { NSWorkspace.shared.open(d.appendingPathComponent("index.html")) }.buttonStyle(.link) }
        } trailing: {
            if !f.confirmed.isEmpty {
                Button("وسم المؤكَّد في Finder") { f.tagConfirmed() }.disabled(f.busy)
                Button("أعد البحث بما أكدته") { f.search(refine: true) }.buttonStyle(.brand).disabled(f.busy)
            }
        }
    }
}

struct KindChip: View {
    let title: String; let symbol: String
    @Binding var on: Bool
    var body: some View {
        Button { on.toggle() } label: {
            HStack(spacing: 8) { Image(systemName: on ? "checkmark.circle.fill" : "circle"); Image(systemName: symbol); Text(title).font(FO.body.weight(.semibold)) }
                .foregroundStyle(on ? Brand.ink : .primary).padding(.horizontal, 16).padding(.vertical, 9)
                .background(Capsule().fill(on ? AnyShapeStyle(LinearGradient(colors: [Brand.yellow, Brand.yellowDeep], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Color.secondary.opacity(0.12))))
        }.buttonStyle(.plain)
    }
}

struct HitCell: View {
    let hit: FaceHit
    let image: NSImage?
    let confirmed: Bool
    let toggle: () -> Void
    let reject: () -> Void
    var body: some View {
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let image { Image(nsImage: image).resizable().scaledToFill() } else { Rectangle().fill(Color.secondary.opacity(0.15)) }
                    }.frame(height: 140).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
                    if confirmed { Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(Brand.ink, Brand.yellow).padding(6) }
                    if hit.online == false { Text("القرص غير متصل").font(.system(size: 10, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Color.black.opacity(0.7))).padding(6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading) }
                }
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(confirmed ? Brand.yellow : hit.score >= 0.5 ? Brand.yellowDeep.opacity(0.6) : Color.clear, lineWidth: confirmed ? 3 : 1.5))
                HStack(spacing: 4) {
                    Image(systemName: hit.isVideo ? "film" : "photo").font(.system(size: 11))
                    Text(String(format: "%.2f", hit.score)).font(FO.small.weight(.bold))
                    Spacer(minLength: 0)
                    Text(hit.score >= 0.5 ? "قوي" : hit.score >= 0.45 ? "مرشّح" : "ضعيف").font(FO.small).foregroundStyle(.secondary)
                }
                if hit.isVideo, !hit.timeText.isEmpty { Text(hit.timeText).font(FO.small).foregroundStyle(Brand.accent).environment(\.layoutDirection, .leftToRight) }
                Text((hit.path as NSString).lastPathComponent).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("ليس هو — إخفاء", action: reject)
            Button("إظهار في Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hit.path)]) }
            if hit.isVideo { Button("فتح الفيديو") { NSWorkspace.shared.open(URL(fileURLWithPath: hit.path)) } }
        }
        .help(hit.path)
    }
}
