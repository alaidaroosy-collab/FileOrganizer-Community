import SwiftUI
import AppKit
import FOCore

@MainActor
final class MaintenanceModel: ObservableObject {
    enum Kind { case adobe, system }
    @Published var kind: Kind = .adobe
    @Published var adobeItems: [AdobeItem] = []
    @Published var sysItems: [AdobeItem] = []
    var items: [AdobeItem] {
        get { kind == .adobe ? adobeItems : sysItems }
        set { if kind == .adobe { adobeItems = newValue } else { sysItems = newValue } }
    }
    @Published var externalRoot: URL?
    @Published var busy = false
    @Published var status = ""
    @Published var error: String?
    @Published var running: [String] = []
    @Published var lastJournal: URL?
    @Published var confirm = false
    @Published var preview: AdobeItem?
    @Published var trash: [VolumeTrashStatus] = []
    @Published var finderError: String?

    func refreshRunning() {
        let ids = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }
        running = kind == .adobe ? AdobeCleaner.runningAdobeApps(bundleIDs: ids) : ids.filter { !$0.lowercased().hasPrefix("com.apple.") }
    }

    func scan() {
        if kind == .system { return scanSystem() }
        busy = true; status = "فحص مواقع أدوبي…"; refreshRunning()
        let ext = externalRoot
        Task.detached(priority: .userInitiated) { [model = self] in
            var list = AdobeCleaner.scanSystem()
            if let e = ext { list += AdobeCleaner.scanExternal(root: e) }
            let run = await MainActor.run { model.running.map { $0.lowercased() } }
            for i in list.indices {
                if let app = list[i].blockingApps.first(where: { pre in run.contains { $0.hasPrefix(pre) } }) {
                    list[i].enabled = false
                    list[i].note = "مستثنى الآن لأن \(app.replacingOccurrences(of: "com.adobe.", with: "")) يعمل — أغلقه ثم أعد الفحص"
                }
            }
            let final = list
            await MainActor.run { model.adobeItems = final; model.busy = false; model.status = "" }
        }
    }
    func scanSystem() {
        busy = true; status = "فحص مخلفات النظام والبرامج…"; refreshRunning()
        let run = Set(running)
        Task.detached(priority: .userInitiated) { [model = self] in
            let list = SystemCleaner.scan(runningBundleIDs: run)
            await MainActor.run { model.sysItems = list; model.busy = false; model.status = "" }
        }
    }
    func pickExternal() {
        FolderPicker.choose(message: "اختر قرصاً أو مجلد مشاريع للبحث فيه عن كاش أدوبي") { [weak self] us in self?.externalRoot = us.first; self?.scan() }
    }
    func toggle(_ id: String, _ on: Bool) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].level != .protected else { return }
        let run = running.map { $0.lowercased() }
        if on, items[i].blockingApps.contains(where: { pre in run.contains { $0.hasPrefix(pre) } }) { return }   // app still open
        items[i].enabled = on
    }
    var selected: [AdobeItem] { items.filter { $0.enabled && $0.level != .protected } }
    var problems: [String] { AdobeCleanupExecutor.preflight(selected, running: running) }

    func apply() {
        refreshRunning()
        let sel = selected, run = running
        busy = true; status = "جارٍ النقل…"
        Task.detached(priority: .userInitiated) { [model = self] in
            do {
                let r = try AdobeCleanupExecutor.apply(sel, running: run)
                await MainActor.run {
                    model.lastJournal = r.journal; model.busy = false
                    model.status = "نُقل \(r.done) عنصراً (\(ByteCountFormatter.string(fromByteCount: r.freed, countStyle: .file))): الداخلي إلى سلة المحذوفات، والخارجي إلى مجلد المراجعة" + (r.problems.isEmpty ? "" : " — ملاحظات: \(r.problems.joined(separator: " | "))")
                    model.scan()
                }
            } catch { await MainActor.run { model.error = error.localizedDescription; model.busy = false } }
        }
    }
    func undo() {
        guard let j = lastJournal else { return }
        let r = AdobeCleanupExecutor.undo(journal: j)
        status = r.problems.isEmpty ? "استُرجع \(r.restored) عنصراً إلى مكانه" : "استُرجع \(r.restored) — \(r.problems.joined(separator: " | "))"
        lastJournal = nil; scan()
    }

    @Published var purgeCandidate: VolumeTrashStatus?
    @Published var needsFDA = false

    func purge(_ v: VolumeTrashStatus) {
        busy = true; status = "بانتظار كلمة المرور…"
        Task.detached(priority: .userInitiated) { [model = self] in
            let r = ExternalTrash.purge(v)
            await MainActor.run {
                model.busy = false
                switch r {
                case .done: model.status = "حُذف محتوى سلة \(v.mountPoint) — جارٍ التحقق…"
                case .cancelled: model.status = "أُلغي، لم يُحذف شيء"
                case .needsFullDiskAccess: model.needsFDA = true; model.status = "منعه macOS: يحتاج البرنامج «الوصول الكامل إلى القرص»"
                case .refused(let why): model.error = why
                case .failed(let m): model.error = "لم يكتمل الحذف: \(m)"
                }
                if r == .done { model.checkTrash() }
            }
        }
    }

    func checkTrash() {
        busy = true; status = "فحص سلة الأقراص…"
        Task.detached(priority: .userInitiated) { [model = self] in
            let r = ExternalTrash.check()
            await MainActor.run { model.trash = r.volumes; model.finderError = r.finderError; model.busy = false; model.status = "" }
        }
    }
}

struct MaintenanceView: View {
    @StateObject var m = MaintenanceModel()
    @State private var tab = 0
    @State private var confirmClean = false
    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("أدوبي").tag(0); Text("مخلفات النظام والبرامج").tag(1); Text("البرامج غير المستخدمة").tag(2); Text("سلة الأقراص").tag(3)
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 560).padding(10)
            if m.busy { HStack { ProgressView().controlSize(.small); Text(m.status) }.padding(.bottom, 6) }
            switch tab {
            case 0, 1: adobe
            case 2: AppsTab()
            default: trash
            }
        }
        .onChange(of: tab) { t in
            if t == 0 { m.kind = .adobe; if m.adobeItems.isEmpty { m.scan() } }
            if t == 1 { m.kind = .system; if m.sysItems.isEmpty { m.scan() } }
            m.confirm = false
        }
        .onAppear { if m.items.isEmpty { m.scan() } }
        .alert("تنبيه", isPresented: Binding(get: { m.error != nil }, set: { if !$0 { m.error = nil } })) { Button("حسناً", role: .cancel) {} } message: { Text(m.error ?? "") }
        .sheet(item: $m.preview) { i in ImagesSheet(item: i) }
    }

    var adobe: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(m.kind == .adobe ? "قائمة بيضاء: كاش أدوبي المعروف فقط — لا يُمس عملك." : "لا يُلمس شيء من macOS ولا كاش Apple — كاش البرامج والسجلات والمخلفات فقط.")
                .font(FO.small).foregroundStyle(.secondary).padding(.horizontal, 16)
            HStack {
                Button("إعادة الفحص") { m.scan() }
                if m.kind == .adobe { Button(m.externalRoot == nil ? "أضف قرص/مجلد مشاريع…" : "القرص: \(m.externalRoot!.lastPathComponent)") { m.pickExternal() } }
                Spacer()
                if m.kind == .adobe && !m.running.isEmpty { Label("مفتوح الآن: " + m.running.prefix(3).map { $0.replacingOccurrences(of: "com.adobe.", with: "") }.joined(separator: "، ") + (m.running.count > 3 ? " +\(m.running.count - 3)" : ""), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(FO.small) }
            }.padding(.horizontal, 16)
            List {
                ForEach(CacheLevel.allCases, id: \.self) { lvl in
                    let rows = m.items.filter { $0.level == lvl }
                    if !rows.isEmpty {
                        Section("\(lvl.title) — \(ByteCountFormatter.string(fromByteCount: rows.reduce(0) { $0 + $1.size }, countStyle: .file))") {
                            ForEach(rows) { i in row(i) }
                        }
                    }
                }
            }
            Divider()
            FooterBar {
                let sel = m.selected
                VStack(alignment: .leading, spacing: 1) {
                    Text("المحدد: \(sel.count) عنصر").font(FO.body.weight(.semibold))
                    Text(ByteCountFormatter.string(fromByteCount: sel.reduce(0) { $0 + $1.size }, countStyle: .file)).font(FO.small).foregroundStyle(.secondary)
                }
                if m.lastJournal != nil { Button("تراجع عن آخر تنظيف") { m.undo() } }
            } trailing: {
                let sel = m.selected
                Button { confirmClean = true } label: { Label(m.kind == .adobe ? "تنظيف المحدد" : "نقل المحدد للسلة", systemImage: "trash.fill") }
                    .buttonStyle(.brand).controlSize(.large).disabled(sel.isEmpty || !m.problems.isEmpty || m.busy)
            }
            .alert("نقل \(m.selected.count) عنصراً (\(ByteCountFormatter.string(fromByteCount: m.selected.reduce(0) { $0 + $1.size }, countStyle: .file)))؟", isPresented: $confirmClean) {
                Button("نقل", role: .destructive) { m.apply() }
                Button("إلغاء", role: .cancel) {}
            } message: { Text("الملفات على قرص الجهاز تذهب إلى سلة المحذوفات، وعلى الأقراص الخارجية إلى مجلد مراجعة في جذر القرص. يمكن التراجع.") }
            ForEach(m.problems.prefix(4), id: \.self) { Text("• " + $0).font(FO.small).foregroundStyle(.red).padding(.horizontal, 16) }
            if !m.status.isEmpty && !m.busy { Text(m.status).font(FO.small).padding(.horizontal, 16).padding(.bottom, 8) }
        }
    }

    func row(_ i: AdobeItem) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { i.enabled }, set: { m.toggle(i.id, $0) })).labelsHidden().disabled(i.level == .protected)
            VStack(alignment: .leading, spacing: 2) {
                Text(i.title).bold()
                Text(i.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(FO.small).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Text(i.note).font(FO.small).foregroundStyle(.secondary)
            }
            Spacer()
            if i.images > 0 { Button("\(i.images) صورة") { m.preview = i }.buttonStyle(.brandLink).font(FO.small) }
            Text("\(i.files) ملف").font(FO.small).foregroundStyle(.secondary)
            Text(ByteCountFormatter.string(fromByteCount: i.size, countStyle: .file)).monospacedDigit().frame(width: 80, alignment: .trailing)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: i.path)]) } label: { Image(systemName: "folder") }.buttonStyle(.plain).help("إظهار في Finder")
        }.opacity(i.level == .protected ? 0.7 : 1)
    }

    var trash: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Button("فحص الآن") { m.checkTrash() }; Spacer() }.padding(.horizontal, 16)
            if let e = m.finderError { Label(e, systemImage: "lock.fill").foregroundStyle(.orange).font(FO.small).padding(.horizontal, 16) }
            List(m.trash) { v in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: v.isStuck ? "exclamationmark.triangle.fill" : (v.atRisk ? "exclamationmark.circle" : "checkmark.circle.fill")).foregroundStyle(v.isStuck ? .red : (v.atRisk ? .orange : .green))
                        Text(v.mountPoint).bold(); Text("(\(v.fileSystem)\(v.noOwners ? "، noowners" : ""))").font(FO.small).foregroundStyle(.secondary)
                        Spacer()
                        Text(v.isStuck ? "عناصر عالقة" : (v.atRisk ? "معرّض للمشكلة — السلة فارغة" : "سليم")).font(FO.small)
                    }
                    ForEach(v.stuckItems, id: \.self) { s in Text((v.atRisk ? "عالق: " : "في السلة (يُفرَغ عادي): ") + s).font(FO.small).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    if let c = v.cleanCommand {
                        HStack {
                            Text(c).font(.system(.caption, design: .monospaced)).textSelection(.enabled).padding(6).background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
                            Button("نسخ الأمر") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string) }
                        }
                        Button { m.purgeCandidate = v } label: { Label("حذف ما في سلة هذا القرص نهائياً…", systemImage: "trash.slash") }
                            .buttonStyle(.brand).tint(.red).disabled(m.busy)
                        Text("يحذف ما في سلة هذا القرص فقط، بعد تأكيدك وكلمة مرورك في نافذة macOS. لا يمكن التراجع.").font(FO.small).foregroundStyle(.orange)
                    }
                }.padding(.vertical, 4)
            }
        }
        .onAppear { if m.trash.isEmpty { m.checkTrash() } }
        .alert("حذف نهائي من سلة القرص؟", isPresented: Binding(get: { m.purgeCandidate != nil }, set: { if !$0 { m.purgeCandidate = nil } })) {
            Button("حذف نهائياً", role: .destructive) { if let v = m.purgeCandidate { m.purge(v) }; m.purgeCandidate = nil }
            Button("إلغاء", role: .cancel) { m.purgeCandidate = nil }
        } message: {
            let v = m.purgeCandidate
            Text("القرص: \(v?.mountPoint ?? "")\n\nسيُحذف نهائياً كل ما في سلته، ومنه:\n" + (v?.stuckItems.map { "• " + ($0 as NSString).lastPathComponent }.joined(separator: "\n") ?? "") + "\n\nوقد توجد عناصر أخرى لا يعرضها Finder. لا يمكن التراجع.")
        }
        .alert("يحتاج «الوصول الكامل إلى القرص»", isPresented: $m.needsFDA) {
            Button("فتح الإعدادات") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }
            Button("لاحقاً", role: .cancel) {}
        } message: { Text("macOS يحمي مجلد السلة على الأقراص الخارجية. فعّل FileOrganizer في «الوصول الكامل إلى القرص»، ثم أعد فتح البرنامج واضغط الحذف مرة أخرى. لم يُحذف شيء.") }
    }
}

struct ImagesSheet: View {
    let item: AdobeItem
    @Environment(\.dismiss) var dismiss
    @State private var urls: [URL] = []
    var body: some View {
        VStack(alignment: .leading) {
            HStack { Text("الصور داخل: \(item.title)").font(FO.heading); Spacer(); Button("إغلاق") { dismiss() } }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                    ForEach(urls, id: \.self) { u in
                        VStack(spacing: 2) { ThumbView(url: u).frame(height: 100); Text(u.lastPathComponent).font(FO.small).lineLimit(1) }
                            .onTapGesture(count: 2) { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                    }
                }
            }
        }
        .padding(16).frame(width: 760, height: 560)
        .task { urls = await Task.detached { AdobeCleaner.images(in: item.path) }.value }
    }
}

// MARK: - apps not used for a long time

struct AppsTab: View {
    @EnvironmentObject var ai: SmartAssistant
    @State private var confirm: AppInfo?
    @State private var message = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("برامج لم تُفتح منذ").font(FO.body)
                Picker("", selection: $ai.unusedDays) { Text("90 يوماً").tag(90); Text("180 يوماً").tag(180); Text("سنة").tag(365) }
                    .labelsHidden().frame(width: 110)
                    .onChange(of: ai.unusedDays) { _ in ai.loadApps(notify: false) }
                Spacer()
                if ai.appsLoading { ProgressView().controlSize(.small) }
                Button("تحديث") { ai.loadApps(notify: false) }
            }.padding(.horizontal, 16)
            List {
                if ai.staleApps.isEmpty && !ai.appsLoading { Text("لا توجد برامج غير مستخدمة لهذه المدة 👍").foregroundStyle(.secondary) }
                ForEach(ai.staleApps) { a in
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: a.path)).resizable().frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack { Text(a.name).bold(); if a.isAdobe { Text("Adobe").font(FO.small).padding(.horizontal, 5).background(Capsule().fill(Brand.soft)) } }
                            Text(a.lastUsed == nil ? "لم يُفتح منذ تثبيته قبل \(a.daysUnused ?? 0) يوماً" : "آخر استخدام قبل \(a.daysUnused ?? 0) يوماً").font(FO.small).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: a.size, countStyle: .file)).monospacedDigit()
                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: a.path)]) } label: { Image(systemName: "folder") }.buttonStyle(.plain).help("إظهار في Finder")
                        Button(a.isAdobe ? "إزالة عبر Creative Cloud" : "نقل للسلة…") {
                            if a.isAdobe { openCreativeCloud() } else { confirm = a }
                        }
                    }
                }
            }
            HStack {
                Text("المجموع: \(ai.staleApps.count) برنامج — " + ByteCountFormatter.string(fromByteCount: ai.staleApps.reduce(0) { $0 + $1.size }, countStyle: .file)).bold()
                Spacer(); if !message.isEmpty { Text(message).font(FO.small) }
            }.padding(12)
        }
        .onAppear { if ai.allApps.isEmpty { ai.loadApps(notify: false) } }
        .alert("نقل البرنامج إلى سلة المحذوفات؟", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("نقل للسلة", role: .destructive) { if let a = confirm { remove(a) }; confirm = nil }
            Button("إلغاء", role: .cancel) { confirm = nil }
        } message: { Text("\(confirm?.name ?? "") — يمكنك استرجاعه من السلة ما دامت لم تُفرغ.") }
    }

    func remove(_ a: AppInfo) {
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == a.bundleID }) { message = "أغلق \(a.name) أولاً"; return }
        var out: NSURL?
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: a.path), resultingItemURL: &out); message = "نُقل \(a.name) إلى السلة"; ai.loadApps(notify: false) }
        catch {
            message = "يحتاج صلاحية المدير: اسحبه إلى السلة من Finder"
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: a.path)])
        }
    }

    func openCreativeCloud() {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.adobe.acc.AdobeCreativeCloud") { NSWorkspace.shared.open(u); message = "من Creative Cloud: البرامج ← ⋯ بجانب البرنامج ← إلغاء التثبيت" }
        else { message = "Creative Cloud غير مثبّت على هذا الجهاز" }
    }
}
