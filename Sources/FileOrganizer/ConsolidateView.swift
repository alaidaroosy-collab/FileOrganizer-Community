import SwiftUI
import AppKit
import FOCore

@MainActor
final class ConsolidateModel: ObservableObject {
    @Published var folder: URL?
    @Published var searchRoots: [URL] = []
    @Published var options = ConsolidationOptions()
    @Published var plan: ConsolidationPlan?
    @Published var result: ConsolidationResult?
    @Published var busy = false
    @Published var status = ""
    @Published var progress: Double?
    @Published var error: String?
    @Published var confirmClosedPremiere = false
    @Published var confirmReviewed = false
    @Published var journals: [URL] = []
    @Published var filter = "الكل"
    @Published var units: [URL] = []
    @Published var timelineXMLs: [URL] = []
    @Published var separateUnits = true
    @Published var searchRelated = true
    /// Set when the user drilled into one independent project: its sibling projects (in `relatedParent`) get relinked too.
    @Published var relatedParent: URL?
    var structureNames: Set<String> = []

    var premiereRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { ($0.bundleIdentifier ?? "").lowercased().contains("premiere") }
    }

    func pick() {
        FolderPicker.choose(message: "اختر مجلد المشروع (الذي فيه ملف Premiere وملفاته)") { [weak self] us in
            guard let self, let u = us.first else { return }
            self.relatedParent = nil
            self.setFolder(u)
        }
    }
    func setFolder(_ u: URL) {
        folder = u; plan = nil; result = nil; units = []; refreshJournals()
        let names = structureNames
        Task.detached(priority: .utility) { [model = self] in
            let found = ProjectUnits.detect(in: u, structureNames: names)
            await MainActor.run { if model.folder == u { model.units = found } }
        }
    }
    func addSearch() {
        FolderPicker.choose(message: "أماكن إضافية يبحث فيها البرنامج عن الملفات المفقودة", prompt: "إضافة", multiple: true) { [weak self] us in
            guard let self else { return }
            for u in us where !self.searchRoots.contains(u) { self.searchRoots.append(u) }
        }
    }
    func addXML() {
        FolderPicker.chooseFiles(message: "اختر ملفات XML التي صدّرها المونتير (File ▸ Export ▸ Final Cut Pro XML)", types: [.xml]) { [weak self] us in
            guard let self else { return }
            for u in us where !self.timelineXMLs.contains(u) { self.timelineXMLs.append(u) }
            self.plan = nil
        }
    }
    func addCommon(_ d: FileManager.SearchPathDirectory) {
        if let u = FileManager.default.urls(for: d, in: .userDomainMask).first, !searchRoots.contains(u) { searchRoots.append(u) }
    }

    func analyze(profile: Profile) {
        guard let f = folder, !busy else { return }
        busy = true; progress = nil; status = "تحليل المشروع…"; plan = nil; result = nil; confirmReviewed = false
        var opts = options; opts.searchRoots = searchRoots.map { $0.path }
        opts.timelineXMLs = timelineXMLs.map { $0.path }
        if separateUnits { opts.excludedSubfolders = units.map { $0.path } }
        if searchRelated {
            // when drilled into a project: its siblings; otherwise the parent folder (bounded search)
            opts.relatedRoots = [(relatedParent ?? f.deletingLastPathComponent()).path]
        }
        Task.detached(priority: .userInitiated) { [model = self] in
            do {
                let p = try Consolidator(folder: f, profile: profile, options: opts).plan { s in Task { @MainActor in model.status = s } }
                await MainActor.run { model.plan = p; model.busy = false; model.status = "جاهزة: \(p.items.count) عملية" }
            } catch { await MainActor.run { model.error = error.localizedDescription; model.busy = false } }
        }
    }

    func toggle(_ id: UUID, _ on: Bool) {
        guard var p = plan, let i = p.items.firstIndex(where: { $0.id == id }) else { return }
        p.items[i].enabled = on; plan = p; confirmReviewed = false
    }

    func apply() {
        guard let p = plan, !busy else { return }
        busy = true; progress = 0; status = "جارٍ التنفيذ…"
        Task.detached(priority: .userInitiated) { [model = self] in
            do {
                let r = try ConsolidationExecutor(plan: p).apply { t, d, n in Task { @MainActor in model.status = "\(t) \(d)/\(n)"; model.progress = Double(d) / Double(max(n, 1)) } }
                await MainActor.run { model.result = r; model.busy = false; model.progress = nil; model.refreshJournals() }
            } catch { await MainActor.run { model.error = error.localizedDescription; model.busy = false; model.progress = nil } }
        }
    }

    func undo(_ j: URL) {
        busy = true; status = "جارٍ التراجع…"
        Task.detached(priority: .userInitiated) { [model = self] in
            let r = ConsolidationExecutor.undo(journalDir: j)
            await MainActor.run {
                model.busy = false; model.plan = nil; model.result = nil
                model.status = r.problems.isEmpty ? "تم التراجع: \(r.restored) خطوة" : "تراجع مع ملاحظات: \(r.problems.prefix(3).joined(separator: " | "))"
                model.refreshJournals()
            }
        }
    }

    func refreshJournals() {
        guard let f = folder else { journals = []; return }
        journals = ProjectStore(root: f).journals().filter { $0.lastPathComponent.hasPrefix("تجميع-") }
    }

    func pdf() {
        guard let p = plan ?? (try? JSONDecoder().decode(ConsolidationPlan.self, from: Data(contentsOf: journals.first!.appendingPathComponent("consolidation-plan.json")))), let f = folder else { return }
        let r = result
        busy = true; status = "إنشاء PDF…"
        Task.detached(priority: .userInitiated) { [model = self] in
            let dir = ProjectStore(root: f).reportsDir
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let out = dir.appendingPathComponent("تجميع-\(r == nil ? "معاينة" : "بعد-التنفيذ")-\(DateFormatter.stamp.string(from: Date())).pdf")
            do { try ConsolidationReport(plan: p, applied: r).write(to: out)
                await MainActor.run { model.busy = false; model.status = "حُفظ التقرير"; NSWorkspace.shared.open(out) }
            } catch { await MainActor.run { model.busy = false; model.error = error.localizedDescription } }
        }
    }
}

struct ConsolidateView: View {
    @EnvironmentObject var app: AppModel
    @StateObject var m = ConsolidateModel()

    var body: some View {
        VStack(spacing: 0) {
            if m.busy {
                HStack { if let p = m.progress { ProgressView(value: p).frame(width: 240) } else { ProgressView().controlSize(.small) }; Text(m.status); Spacer() }
                    .padding(.horizontal, 16).padding(.vertical, 8).background(.bar)
            }
            if m.plan == nil && m.result == nil {
                // before analysis: two wide columns, nothing squeezed and nothing empty
                ScrollView {
                    HStack(alignment: .top, spacing: 14) {
                        colA.frame(maxWidth: .infinity, alignment: .topLeading)
                        colB.frame(maxWidth: .infinity, alignment: .topLeading)
                    }.padding(16)
                }
                Divider()
                FooterBar {
                    if !m.status.isEmpty && !m.busy { Text(m.status).font(FO.small).foregroundStyle(.secondary) }
                } trailing: {
                    Button { m.analyze(profile: app.profile) } label: { Label("تحليل وبناء الخطة", systemImage: "wand.and.stars") }
                        .buttonStyle(.brand).controlSize(.large).disabled(m.folder == nil || m.busy)
                }
            } else {
                HStack(spacing: 0) {
                    ScrollView { VStack(alignment: .leading, spacing: 12) { colA; colB }.padding(14) }.frame(width: 370)
                    Divider()
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .alert("تنبيه", isPresented: Binding(get: { m.error != nil }, set: { if !$0 { m.error = nil } })) { Button("حسناً", role: .cancel) {} } message: { Text(m.error ?? "") }
        .onAppear { m.structureNames = app.profile.structure.allNames; takePending() }
        .onChange(of: app.pendingConsolidateFolder) { _ in takePending() }
    }

    func takePending() {
        guard let f = app.pendingConsolidateFolder else { return }
        app.pendingConsolidateFolder = nil
        m.relatedParent = nil
        m.setFolder(f)
    }

    var colA: some View {
        VStack(alignment: .leading, spacing: 12) {
                Panel(title: "مجلد المشروع") {
                    HStack { Text(m.folder?.path ?? "لم يُحدَّد").lineLimit(2).truncationMode(.middle).font(FO.body); Spacer(); Button("اختيار…") { m.pick() } }.padding(4)
                }
                if !m.units.isEmpty {
                    Panel {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("وُجدت مشاريع مستقلة داخل هذا المجلد", systemImage: "square.split.2x1").font(FO.body.weight(.semibold))
                            Text("كل مشروع له ملفاته. لا تُدمج ببعضها كي لا يختلط أو ينكسر أحدها.").font(FO.small).foregroundStyle(.secondary)
                            ForEach(m.units, id: \.self) { u in
                                HStack {
                                    Image(systemName: "folder.fill").foregroundStyle(Brand.yellowDeep)
                                    Text(u.lastPathComponent).font(FO.body).lineLimit(1)
                                    Spacer()
                                    Button("رتّبه بمفرده") { m.relatedParent = m.folder; m.setFolder(u) }.font(FO.small)
                                }
                            }
                            Toggle("رتّب هذا المجلد بدونها (موصى به)", isOn: $m.separateUnits).font(FO.small)
                        }.padding(4)
                    }
                }
                Panel(title: "XML المونتير — المرجع لما هو مستخدم") {
                    VStack(alignment: .leading, spacing: 8) {
                        if m.timelineXMLs.isEmpty { Text("اختياري: بدونه يُستنتج المستخدم من المشروع نفسه.").foregroundStyle(.secondary) }
                        ForEach(m.timelineXMLs, id: \.self) { u in
                            HStack { Image(systemName: "doc.text.fill").foregroundStyle(Brand.yellowDeep); Text(u.lastPathComponent).lineLimit(1).truncationMode(.middle); Spacer()
                                Button { m.timelineXMLs.removeAll { $0 == u }; m.plan = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary) }
                        }
                        HStack {
                            Button { m.addXML() } label: { Label("إضافة XML…", systemImage: "plus") }.buttonStyle(.brand)
                            InfoTip(text: "من Premiere: افتح التسلسل ثم File ▸ Export ▸ Final Cut Pro XML. صدّر كل تسلسل رئيسي. الفيديو والصوت والصور الموجودة فيه تُعتمد «مستخدمة»، وغير الموجود يوضع جانباً في قائمة المفقود.")
                        }
                    }.padding(4)
                }
                Panel(title: "أين أبحث عن الملفات المفقودة؟") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(m.searchRoots, id: \.self) { u in
                            HStack { Text(u.path).font(FO.small).lineLimit(1).truncationMode(.middle); Spacer(); Button { m.searchRoots.removeAll { $0 == u } } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain) }
                        }
                        HStack { Button("إضافة مجلد…") { m.addSearch() }; Button("التنزيلات") { m.addCommon(.downloadsDirectory) }; Button("المستندات") { m.addCommon(.documentDirectory) }; Button("سطح المكتب") { m.addCommon(.desktopDirectory) } }.font(FO.small)
                    }.padding(4)
                }
                Panel(title: "الهيكل (يُعدَّل من الإعدادات)") {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.profile.structure.folders.map { $0.name }.joined(separator: "   ·   ")).font(FO.body).fixedSize(horizontal: false, vertical: true)
                        Button("تعديل الهيكل والتسمية…") { app.step = .settings }.buttonStyle(.brandLink).font(FO.small)
                        Toggle("قسّم الصوت أيضاً إلى مستخدم/غير مستخدم", isOn: $m.options.splitAudioUsage).padding(.top, 4)
                        Toggle("احذف المجلدات الفارغة بعد الترتيب (يمكن التراجع)", isOn: $m.options.removeEmptyFolders)
                    }.font(FO.small).padding(4).frame(maxWidth: .infinity, alignment: .leading)
                }
        }
    }

    var colB: some View {
        VStack(alignment: .leading, spacing: 12) {
                Panel(title: "الفيديو غير المستخدم في المونتاج") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("انقله إلى مجلد «غير مستخدمة» منفصل", isOn: $m.options.separateUnusedFolder)
                        Toggle("رتّب الفيديو حسب الكاميرا (خام - C، خام - life2…)", isOn: $m.options.groupByCamera)
                        tagPicker("لوّن غير المستخدم", $m.options.unusedTag, [.red, .orange, .yellow])
                        tagPicker("لوّن المستخدم", $m.options.usedTag, [.green, .blue])
                        Toggle("أضف «غير مستخدم» لاسم الملف", isOn: $m.options.markUnusedInName)
                        Picker("ملفات Premiere المؤقتة (معاينات وموجات)", selection: $m.options.premiereCache) {
                            Text("إلى سلة المحذوفات").tag(CachePolicy.trash)
                            Text("حذف نهائي").tag(CachePolicy.delete)
                            Text("إبقاؤها في مجلد خاص").tag(CachePolicy.keep)
                        }
                        Toggle("ابحث عن مشاريع أخرى تستخدم نفس الملفات وأعد ربطها", isOn: $m.searchRelated)
                    }.font(FO.body).padding(4)
                }
                if !m.journals.isEmpty {
                    Panel(title: "عمليات سابقة") {
                        ForEach(m.journals, id: \.self) { j in
                            HStack { Text(j.lastPathComponent.replacingOccurrences(of: "تجميع-", with: "")).font(FO.small.monospacedDigit()); Spacer(); Button("تراجع") { m.undo(j) }.disabled(m.busy) }
                        }
                    }
                }
        }
    }

    func tagPicker(_ title: String, _ sel: Binding<FinderTag?>, _ choices: [FinderTag]) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker("", selection: sel) {
                Text("بدون").tag(FinderTag?.none)
                ForEach(choices) { t in Text(t.title).tag(FinderTag?.some(t)) }
            }.labelsHidden().frame(width: 110)
        }
    }

    @ViewBuilder var detail: some View {
        if let r = m.result { resultView(r) }
        else if let p = m.plan { planView(p) }
        else { VStack(spacing: 10) { Image(systemName: "film.stack").font(.system(size: 44)).foregroundStyle(.secondary); Text("اختر مجلد المشروع ثم «تحليل وبناء الخطة».").foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
    }

    func planView(_ p: ConsolidationPlan) -> some View {
        let cats = ["الكل"] + Array(Set(p.items.map { $0.category })).sorted()
        let shown = p.items.filter { m.filter == "الكل" || $0.category == m.filter }
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    stat("عمليات", "\(p.items.filter { $0.enabled }.count)")
                    stat("نسخ من الخارج", "\(p.items.filter { $0.action == .copy }.count) · " + ByteCountFormatter.string(fromByteCount: p.copyBytes, countStyle: .file))
                    stat("مشاريع تُعاد ربطها", "\(p.projects.count)")
                    stat("مفقود", "\(p.missing.count)", warn: !p.missing.isEmpty)
                    stat("تحتاج انتباهك", "\(p.items.filter { $0.needsAttention }.count)", warn: true)
                }.padding(12)
            }
            ForEach(p.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(FO.small).foregroundStyle(.orange).padding(.horizontal, 12) }
            HStack {
                Picker("الفئة", selection: $m.filter) { ForEach(cats, id: \.self) { Text($0).tag($0) } }.frame(maxWidth: 300)
                Spacer()
                Button { m.pdf() } label: { Label("PDF للمعاينة بالصور", systemImage: "doc.richtext") }.disabled(m.busy)
            }.padding(.horizontal, 12).padding(.vertical, 6)
            List {
                if !p.missing.isEmpty && m.filter == "الكل" {
                    Section("ملفات مفقودة (تبقى غير متصلة)") {
                        ForEach(p.missing, id: \.referencedPath) { x in VStack(alignment: .leading) { Text((x.referencedPath as NSString).lastPathComponent).bold(); Text(x.reason).font(FO.small).foregroundStyle(.secondary) } }
                    }
                }
                Section("الملفات (\(shown.count))") {
                    ForEach(shown.prefix(1500)) { it in ItemRow(item: it, root: p.folder) { m.toggle(it.id, $0) } }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                if m.premiereRunning { Label("Premiere مفتوح الآن: أغلق هذا المشروع فيه قبل التنفيذ", systemImage: "exclamationmark.octagon.fill").foregroundStyle(.red).font(FO.body) }
                Toggle("أغلقت المشروع في Premiere", isOn: $m.confirmClosedPremiere)
                Toggle("راجعت الخطة (الأصل خارج المجلد يُنسخ ولا يُنقل، ونسخة احتياطية من كل مشروع قبل تعديله)", isOn: $m.confirmReviewed)
                Button { m.apply() } label: { Label("تنفيذ التجميع", systemImage: "play.fill") }
                    .buttonStyle(.brand).disabled(!m.confirmClosedPremiere || !m.confirmReviewed || m.busy)
            }.padding(12)
        }
    }

    func resultView(_ r: ConsolidationResult) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label(r.ok ? "اكتمل التجميع بنجاح" : "توقف التنفيذ", systemImage: r.ok ? "checkmark.seal.fill" : "xmark.octagon.fill").font(.title2.bold()).foregroundStyle(r.ok ? .green : .red)
                Text("نقل \(r.moved) · نسخ \(r.copied) (تحقق SHA-256) · مشاريع أعيد ربطها \(r.rewritten)")
                Text("الملفات قبل \(r.filesBefore) · بعد \(r.filesAfter)").foregroundStyle(.secondary)
                if let sp = r.space { SpaceCard(space: sp) }
                ForEach(r.projectChecks, id: \.self) { Label($0, systemImage: "film").font(FO.body) }
                ForEach(r.problems, id: \.self) { Label($0, systemImage: "xmark.circle").foregroundStyle(.red).font(FO.body) }
                HStack { Button("تقرير PDF بعد التنفيذ") { m.pdf() }; if let j = r.journalDir { Button("تراجع عن هذه العملية") { m.undo(j) } } }
                Text("افتح المشروع من مجلد «\(app.profile.projectFolder)». الأصل محفوظ في مجلد النسخ الاحتياطية.").font(FO.small).foregroundStyle(.secondary)
                Text(ReportPDF.developerLine).font(FO.small.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func stat(_ t: String, _ v: String, warn: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(t).font(FO.small).foregroundStyle(.secondary); Text(v).font(.title3.bold()).foregroundStyle(warn && v != "0" ? .orange : .primary) }
            .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
    }
}

struct ItemRow: View {
    let item: ConsolidationItem
    let root: String
    let toggle: (Bool) -> Void
    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { item.enabled }, set: toggle)).labelsHidden()
            ThumbView(url: URL(fileURLWithPath: item.source)).frame(width: 72, height: 48).clipped()
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text((item.source as NSString).lastPathComponent).bold().lineLimit(1)
                    if item.action == .copy { Text("نسخ").font(FO.small).padding(.horizontal, 5).background(Capsule().fill(Brand.soft)) }
                    if item.needsAttention { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }
                Text(item.action == .trash ? "→ سلة المحذوفات" : item.action == .delete ? "→ حذف نهائي" : "→ " + item.destination.replacingOccurrences(of: root + "/", with: "")).font(FO.small).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if !item.note.isEmpty { Text(item.note).font(FO.small).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            Text(item.category).font(FO.small).foregroundStyle(.secondary)
        }.opacity(item.enabled ? 1 : 0.5)
    }
}
