import SwiftUI
import AppKit
import FOCore

extension OperationReason {
    var title: String {
        switch self {
        case .sortIntoCategory: return "نقل إلى مجلد الفئة"
        case .rename: return "نقل مع إعادة تسمية"
        case .nameCollision: return "تعارض اسم"
        case .cacheFile: return "كاش / مؤقت"
        case .exactDuplicate: return "مكرر تماماً"
        case .similarPhoto: return "صورة متشابهة"
        case .lowQualityPhoto: return "ضعيفة الجودة"
        case .exceedsPhotoLimit: return "فائضة عن الحد"
        case .rawWithJpeg: return "RAW لها JPG"
        case .olderProjectVersion: return "نسخة مشروع أقدم"
        case .corruptProject: return "مشروع تالف"
        case .olderRender: return "مُرندَر أقدم"
        }
    }
    var isRemoval: Bool { ![.sortIntoCategory, .rename, .nameCollision].contains(self) }
}

// MARK: 3 plan

struct PlanView: View {
    @EnvironmentObject var m: AppModel
    @State private var filter: OperationReason? = nil
    @State private var onlyAttention = false
    @State private var query = ""

    var ops: [FileOperation] {
        (m.plan?.operations ?? []).filter { o in
            (filter == nil || o.reason == filter) && (!onlyAttention || o.needsAttention || !o.enabled)
                && (query.isEmpty || o.source.localizedCaseInsensitiveContains(query) || o.destination.localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        if let plan = m.plan {
            VStack(spacing: 0) {
                SummaryGrid(plan: plan, filter: $filter)
                HStack {
                    TextField("بحث في المسارات", text: $query).frame(maxWidth: 260)
                    Toggle("ما يحتاج انتباهاً/معطّل فقط", isOn: $onlyAttention)
                    Spacer()
                    Button { m.exportPreviewPDF() } label: { Label("ملف PDF للمعاينة بالصور", systemImage: "doc.richtext") }.disabled(m.busy)
                }.padding(.horizontal, 16).padding(.vertical, 8)
                Table(ops) {
                    TableColumn("") { o in Toggle("", isOn: Binding(get: { o.enabled }, set: { m.setEnabled(o.id, $0) })).labelsHidden() }.width(30)
                    TableColumn("النوع") { o in Text(o.reason.title).foregroundStyle(o.reason.isRemoval ? Color.orange : Color.primary) }.width(110)
                    TableColumn("من") { o in Text(o.source).lineLimit(1).truncationMode(.middle).help(o.source) }
                    TableColumn("إلى") { o in Text(o.kind == .quarantine ? "المراجعة/" + o.destination : (o.kind == .trash ? "سلة المحذوفات" : (o.kind == .delete ? "حذف نهائي" : o.destination))).lineLimit(1).truncationMode(.middle).help(o.destination) }
                    TableColumn("الحجم") { o in Text(ByteCountFormatter.string(fromByteCount: o.size, countStyle: .file)).monospacedDigit() }.width(80)
                    TableColumn("ملاحظة") { o in HStack(spacing: 4) { if o.needsAttention { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }; Text(o.note).lineLimit(1).help(o.note) } }
                }
                Text("\(ops.count) معروضة من \(plan.operations.count) · المفعَّلة \(m.enabledOps.count)").font(FO.small).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
        } else {
            EmptyState(icon: "list.bullet.rectangle", text: "لا توجد خطة بعد. ابدأ من «اختيار المجلد» ثم «فحص وبناء الخطة».")
        }
    }
}

struct SummaryGrid: View {
    let plan: Plan
    @Binding var filter: OperationReason?
    var body: some View {
        let groups = Dictionary(grouping: plan.operations, by: { $0.reason })
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                chip(nil, "الكل", plan.operations.count, plan.operations.filter { !$0.enabled }.count)
                ForEach(groups.keys.sorted { $0.rawValue < $1.rawValue }, id: \.self) { r in
                    chip(r, r.title, groups[r]!.count, groups[r]!.filter { !$0.enabled }.count)
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
        }
    }
    func chip(_ r: OperationReason?, _ title: String, _ n: Int, _ off: Int) -> some View {
        Button { filter = r } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(FO.small).foregroundStyle(.secondary)
                Text("\(n)").font(.title3.bold()).monospacedDigit()
                if off > 0 { Text("\(off) معطّل").font(FO.small).foregroundStyle(.orange) }
            }.padding(8).frame(minWidth: 96, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(filter == r ? Brand.soft : Color.secondary.opacity(0.10)))
        }.buttonStyle(.plain)
    }
}

struct EmptyState: View {
    let icon: String; let text: String
    var body: some View { VStack(spacing: 10) { Image(systemName: icon).font(.system(size: 42)).foregroundStyle(.secondary); Text(text).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
}

// MARK: 4 review with thumbnails

struct ThumbView: View {
    let url: URL?
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(0.10))
            if let i = image { Image(nsImage: i).resizable().scaledToFit() } else { Image(systemName: url == nil ? "questionmark.square.dashed" : "photo").foregroundStyle(.secondary) }
        }
        .frame(height: 150)
        .task(id: url) {
            guard let u = url else { image = nil; return }
            image = await Task.detached(priority: .utility) { () -> NSImage? in
                guard let cg = Thumbnailer.shared.image(for: u, maxSide: 360) else { return nil }
                return NSImage(cgImage: cg, size: .zero)
            }.value
        }
    }
}

struct ReviewView: View {
    @EnvironmentObject var m: AppModel
    @State private var reason: OperationReason = .exactDuplicate
    let reasons: [OperationReason] = [.exactDuplicate, .similarPhoto, .lowQualityPhoto, .exceedsPhotoLimit, .rawWithJpeg, .olderProjectVersion, .corruptProject, .cacheFile]
    var ops: [FileOperation] { (m.plan?.operations ?? []).filter { $0.reason == reason } }
    var body: some View {
        if let plan = m.plan, let root = m.rootURL {
            VStack(spacing: 0) {
                HStack {
                    Picker("", selection: $reason) { ForEach(reasons, id: \.self) { r in Text("\(r.title) (\(plan.operations.filter { $0.reason == r }.count))").tag(r) } }.pickerStyle(.menu).frame(width: 280)
                    Button("تفعيل الكل") { m.setEnabled(reason: reason, true) }
                    Button("تعطيل الكل") { m.setEnabled(reason: reason, false) }
                    Spacer()
                    Text("أيمن: المُحتفَظ به · أيسر: المقترح نقله للمراجعة").font(FO.small).foregroundStyle(.secondary)
                }.padding(12)
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(ops.prefix(300)) { o in ReviewCard(op: o, root: root, plan: plan) }
                        if ops.count > 300 { Text("يُعرض أول 300 فقط؛ التقرير PDF يحوي الجميع.").font(FO.small).foregroundStyle(.secondary) }
                        if ops.isEmpty { EmptyState(icon: "checkmark.circle", text: "لا توجد عناصر في هذه الفئة.") }
                    }.padding(12)
                }
            }
        } else { EmptyState(icon: "photo.on.rectangle.angled", text: "ابنِ الخطة أولاً لتظهر المعاينة.") }
    }
}

struct ReviewCard: View {
    @EnvironmentObject var m: AppModel
    let op: FileOperation; let root: URL; let plan: Plan
    var body: some View {
        let resolver = LocationResolver(root: root, review: m.reviewURL ?? root, plan: plan)
        let keep = op.partner.flatMap { resolver.url(for: $0) }
        let move = resolver.url(for: op.source)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(isOn: Binding(get: { op.enabled }, set: { m.setEnabled(op.id, $0) })) { Text(op.reason.title).bold() }
                if op.needsAttention { Label("يحتاج انتباهك", systemImage: "exclamationmark.triangle.fill").font(FO.small).foregroundStyle(.orange) }
                Spacer(); Text(op.note).font(FO.small).foregroundStyle(.secondary).lineLimit(1)
            }
            Grid(horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow { ThumbView(url: keep); ThumbView(url: move) }
                GridRow {
                    Text(keep?.lastPathComponent ?? "—").font(FO.small.weight(.semibold)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Text((op.source as NSString).lastPathComponent).font(FO.small.weight(.semibold)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                }
                GridRow {
                    Text(op.partner ?? "—").font(FO.small).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                    Text(op.source).font(FO.small).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(op.enabled ? 0.35 : 0.15)))
        .opacity(op.enabled ? 1 : 0.55)
    }
}

// MARK: 5 apply

struct ApplyView: View {
    @EnvironmentObject var m: AppModel
    @State private var confirmText = ""
    var canApply: Bool {
        m.plan != nil && m.reviewedPlan && m.understandsNoDelete && m.preflightProblems.isEmpty && !m.busy && !m.enabledOps.isEmpty
            && (m.profile.deletionPolicy == .quarantine || confirmText == (m.profile.deletionPolicy == .delete ? "حذف" : "تنفيذ"))
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let plan = m.plan {
                    let ops = m.enabledOps
                    Panel(title: "ما الذي سيحدث") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(ops.filter { !$0.reason.isRemoval }.count) ملفاً يُنقل ويُرتَّب").font(FO.body)
                            Text("\(ops.filter { $0.reason.isRemoval }.count) ملفاً \(m.profile.deletionPolicy == .delete ? "يُحذف نهائياً" : "يُنقل إلى " + (m.profile.deletionPolicy == .quarantine ? "مجلد المراجعة" : "سلة المحذوفات")) (\(ByteCountFormatter.string(fromByteCount: ops.filter { $0.reason.isRemoval }.reduce(0) { $0 + $1.size }, countStyle: .file)))").font(FO.body)
                            Text("\(plan.foldersToCreate.count) مجلداً فارغاً يُنشأ من الجدول").font(FO.body)
                            Text("لا كتابة فوق أي ملف، ولا نسخ بين الأقراص، وكل خطوة تُسجَّل للتراجع.").font(FO.small).foregroundStyle(.secondary)
                        }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Panel(title: "الفحص قبل التنفيذ") {
                        if m.preflightProblems.isEmpty { Label("سليم: كل المصادر موجودة وبأحجامها، ولا تعارض في الوجهات", systemImage: "checkmark.seal.fill").foregroundStyle(.green).padding(6) }
                        else { VStack(alignment: .leading) { ForEach(m.preflightProblems.prefix(12), id: \.self) { Label($0, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(FO.small) } }.padding(6) }
                    }
                    Toggle("راجعتُ الخطة والصور المقترحة بنفسي", isOn: $m.reviewedPlan)
                    Toggle("أفهم أن ما يُزال يذهب إلى المراجعة ويمكن التراجع عنه", isOn: $m.understandsNoDelete)
                    if m.profile.deletionPolicy != .quarantine {
                        let word = m.profile.deletionPolicy == .delete ? "حذف" : "تنفيذ"
                        VStack(alignment: .leading, spacing: 4) {
                            if m.profile.deletionPolicy == .delete {
                                Label("سيُحذف \(ByteCountFormatter.string(fromByteCount: ops.filter { $0.reason.isRemoval }.reduce(0) { $0 + $1.size }, countStyle: .file)) نهائياً ولا يمكن التراجع عنه", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                            }
                            HStack { Text("للتأكيد اكتب «\(word)»"); TextField("", text: $confirmText).frame(width: 120) }
                        }
                    }
                    HStack {
                        Button { m.apply() } label: { Label("تنفيذ الآن", systemImage: "play.fill").padding(.horizontal, 10) }
                            .buttonStyle(.brand).controlSize(.large).disabled(!canApply)
                        Button("معاينة PDF قبل التنفيذ") { m.exportPreviewPDF() }.disabled(m.busy)
                    }
                } else if m.verification == nil {
                    Text("لا توجد خطة قيد التنفيذ.").foregroundStyle(.secondary)
                }
                if !m.lastApplyMessage.isEmpty { Text(m.lastApplyMessage).font(FO.heading) }
                if let v = m.verification { VerificationView(v: v) }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct VerificationView: View {
    @EnvironmentObject var m: AppModel
    let v: VerificationReport
    var body: some View {
        VStack(spacing: FO.gap) {
            Panel {
                Label(v.ok ? "سليم — لم يُفقد أي ملف" : "توجد ملاحظات", systemImage: v.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill").foregroundStyle(v.ok ? .green : .red).font(FO.heading)
                Text("عدد الملفات: قبل \(v.before.files) · بعد \(v.after.files)")
                ForEach(v.problems.prefix(20), id: \.self) { Text("• " + $0).font(FO.small).foregroundStyle(.red) }
            }
            if let sp = m.space { SpaceCard(space: sp) }
            HStack { Button { m.exportPreviewPDF(applied: true) } label: { Label("تقرير PDF بالصور", systemImage: "doc.richtext") }.buttonStyle(.brand).controlSize(.large); Spacer() }
        }
    }
}

/// The difference on the disk, in plain numbers.
struct SpaceCard: View {
    let space: SpaceReport
    var body: some View {
        Panel(title: "المساحة — القرص «\(space.volumeName)»") {
            HStack(spacing: 0) {
                stat("الحرة قبل", SpaceReport.bytes(space.freeBefore))
                Image(systemName: "arrow.left").foregroundStyle(.secondary).frame(width: 40)
                stat("الحرة بعد", SpaceReport.bytes(space.freeAfter))
                Spacer()
                VStack(alignment: .leading, spacing: 2) {
                    Text("الفرق").font(FO.small).foregroundStyle(.secondary)
                    Text((space.measuredGain >= 0 ? "+" : "−") + SpaceReport.bytes(abs(space.measuredGain))).font(.system(size: 22, weight: .bold)).foregroundStyle(space.measuredGain > 0 ? Color.green : .primary)
                }
            }
            if space.deletedBytes > 0 { row("trash.fill", "حُذف نهائياً — تحرّرت مساحته", space.deletedBytes) }
            if space.trashedBytes > 0 { row("trash", "في سلة المحذوفات — تتحرر عند إفراغها", space.trashedBytes) }
            if space.reviewBytes > 0 { row("tray.full.fill", "في مجلد المراجعة — تتحرر عند حذفه من هناك", space.reviewBytes) }
            if space.copiedBytes > 0 { row("doc.on.doc.fill", "استهلكته النسخ من خارج المجلد", space.copiedBytes) }
        }
    }
    func stat(_ t: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(t).font(FO.small).foregroundStyle(.secondary); Text(v).font(.system(size: 18, weight: .semibold)) }
    }
    func row(_ icon: String, _ t: String, _ n: Int64) -> some View {
        HStack { Image(systemName: icon).foregroundStyle(Brand.yellowDeep).frame(width: 22); Text(t); Spacer(); Text(SpaceReport.bytes(n)).font(FO.body.weight(.semibold)).monospacedDigit() }
    }
}
// MARK: 6 history

struct HistoryView: View {
    @EnvironmentObject var m: AppModel
    @State private var confirm: JournalInfo?
    var body: some View {
        VStack(alignment: .leading) {
            Text("السجل والتراجع").font(FO.title).padding([.top, .horizontal], 16)
            if !m.lastApplyMessage.isEmpty { Text(m.lastApplyMessage).padding(.horizontal, 16).font(FO.heading) }
            List(m.journals) { j in
                HStack {
                    VStack(alignment: .leading) {
                        Text(j.date.formatted(date: .abbreviated, time: .shortened)).bold()
                        Text("\(j.applied) خطوة مسجّلة").font(FO.small).foregroundStyle(.secondary)
                    }
                    if let ok = j.ok { Image(systemName: ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill").foregroundStyle(ok ? .green : .orange) }
                    Spacer()
                    Button("إظهار") { NSWorkspace.shared.activateFileViewerSelecting([j.url]) }
                    Button("تراجع") { confirm = j }.disabled(m.busy)
                }
            }
            .overlay { if m.journals.isEmpty { EmptyState(icon: "clock.arrow.circlepath", text: "لا توجد عمليات منفَّذة بعد.") } }
        }
        .alert("التراجع عن هذه العملية؟", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("تراجع", role: .destructive) { if let j = confirm { m.undo(j) }; confirm = nil }
            Button("إلغاء", role: .cancel) { confirm = nil }
        } message: { Text("ستُعاد الملفات إلى أماكنها الأصلية.") }
    }
}
