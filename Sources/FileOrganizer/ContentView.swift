import SwiftUI
import AppKit
import FOCore

struct ContentView: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var ai: SmartAssistant

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { m.step.sidebar }, set: { item in
                guard let item else { return }
                switch item {
                case .home: m.step = .home
                case .sort: m.step = m.lastSortStep
                case .consolidate: m.step = .consolidate
                case .people: m.step = .people
                case .maintenance: m.step = .maintenance
                case .history: m.step = .history
                case .settings: m.step = .settings
                }
            })) {
                ForEach(SidebarItem.allCases) { i in
                    HStack(spacing: 10) {
                        IconChip(symbol: i.icon, size: 30, filled: m.step.sidebar == i)
                        Text(i.title).font(FO.body.weight(.medium))
                        Spacer(minLength: 0)
                        if i == .home && !ai.findings.isEmpty { Text("\(ai.findings.count)").font(FO.small.weight(.bold)).foregroundStyle(Brand.ink).padding(.horizontal, 7).padding(.vertical, 1).background(Capsule().fill(Brand.yellow)) }
                        if i == .maintenance && !ai.staleApps.isEmpty { Circle().fill(Brand.yellowDeep).frame(width: 8, height: 8) }
                    }.padding(.vertical, 3).tag(i)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .top) { BrandBadge().frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 10) }
            .safeAreaInset(edge: .bottom) { SidebarFooter() }
        } detail: {
            VStack(spacing: 0) {
                if m.busy && m.step.sidebar == .sort { BusyBar() }
                switch m.step {
                case .home: HomeView()
                case .setup, .plan, .review, .apply:
                    SortStepper()
                    Divider()
                    Group {
                        switch m.step {
                        case .plan: PlanView()
                        case .review: ReviewView()
                        case .apply: ApplyView()
                        default: SetupView()
                        }
                    }
                    Divider()
                    SortFooter()
                case .consolidate: ConsolidateView()
                case .people: FaceSearchView()
                case .maintenance: MaintenanceView()
                case .history: HistoryView()
                case .settings: SettingsView()
                }
            }
        }
        .font(FO.body)
        .sheet(isPresented: $ai.showWelcome) { WelcomeView { ai.finishWelcome() }.interactiveDismissDisabled() }
        .sheet(isPresented: Binding(get: { !ai.newFindings.isEmpty && !ai.showWelcome }, set: { if !$0 { ai.newFindings = [] } })) { ScoutPrompt() }
        .onAppear { ai.start(structureNames: m.profile.structure.allNames); FaceSearchModel.shared.startAutoUpdate() }
    }
}

// MARK: sort flow: stepper on top, back/next always at the bottom

struct SortStepper: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(Step.sortStages.enumerated()), id: \.element) { i, s in
                let current = m.step == s
                let reachable = s == .setup || m.plan != nil || (s == .apply && m.verification != nil)
                Button { m.step = s } label: {
                    HStack(spacing: 8) {
                        Text("\(i + 1)").font(FO.small.weight(.bold)).frame(width: 24, height: 24)
                            .background(Circle().fill(current ? Brand.yellowDeep : Color.secondary.opacity(0.2))).foregroundStyle(current ? Brand.ink : .secondary)
                        Text(s.stageTitle).font(FO.heading).foregroundStyle(current ? Color.primary : .secondary)
                    }.padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(current ? Brand.soft : .clear))
                }.buttonStyle(.plain).disabled(!reachable)
                if i < Step.sortStages.count - 1 { Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary) }
            }
            Spacer()
        }.padding(.horizontal, 14).padding(.vertical, 8)
    }
}

struct SortFooter: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        FooterBar {
            if m.step != .setup {
                Button { m.step = m.step == .plan ? .setup : (m.step == .review ? .plan : .review) } label: { Label("رجوع", systemImage: "chevron.right") }
                    .controlSize(.large)
            }
            if m.scanCount > 0 && m.step == .setup { Text("آخر فحص: \(m.scanCount) ملفاً").font(FO.small).foregroundStyle(.secondary) }
        } trailing: {
            switch m.step {
            case .setup:
                Button { m.analyze() } label: { Label("فحص وبناء الخطة", systemImage: "magnifyingglass") }
                    .buttonStyle(.brand).controlSize(.large).disabled(m.rootURL == nil || m.reviewURL == nil || m.busy)
            case .plan:
                Button { m.step = .review } label: { Label("التالي: المراجعة بالصور", systemImage: "chevron.left") }.buttonStyle(.brand).controlSize(.large)
            case .review:
                Button { m.step = .apply } label: { Label("التالي: التنفيذ", systemImage: "chevron.left") }.buttonStyle(.brand).controlSize(.large)
            default: EmptyView()
            }
        }
    }
}

struct SidebarFooter: View {
    var body: some View {
        VStack(spacing: 2) {
            Divider()
            Text(ReportPDF.developerLine).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8).padding(.vertical, 8).padding(.horizontal, 8)
        }
    }
}

struct BusyBar: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack(spacing: 12) {
            if let p = m.progress { ProgressView(value: p).frame(width: 240) } else { ProgressView().controlSize(.small) }
            Text(m.status).font(FO.body)
            Spacer()
            Button("إيقاف") { m.cancel() }
        }.padding(.horizontal, 16).padding(.vertical, 8).background(.bar)
    }
}

// MARK: home

struct HomeView: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var ai: SmartAssistant
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FO.gap) {
                HStack(spacing: FO.gap) {
                    tile("فرز وتنظيف", "رتّب مجلداً واكشف المكرر", "square.grid.2x2.fill") { m.step = .setup }
                    tile("تجميع Premiere", "بعد المونتاج: اجمع واربط", "film.stack.fill") { m.step = .consolidate }
                    tile("الصيانة", "أدوبي · النظام · البرامج · السلة", "wrench.and.screwdriver.fill") { m.step = .maintenance }
                }
                Panel {
                    HStack {
                        Label("مجلدات تحتاج ترتيباً", systemImage: "sparkles").font(FO.heading)
                        Spacer()
                        if ai.scanning { ProgressView().controlSize(.small) }
                        Button("فحص الأقراص") { ai.scan(volumes: DriveScout.connectedVolumes(), structureNames: m.profile.structure.allNames, announce: false) }
                    }
                    if !ai.unresponsive.isEmpty {
                        Label("قرص لا يستجيب وتُخطّي: " + ai.unresponsive.joined(separator: "، "), systemImage: "exclamationmark.triangle.fill").font(FO.small).foregroundStyle(.orange)
                    }
                    if ai.findings.isEmpty { Text(ai.scanning ? "جارٍ فحص الأقراص…" : "كل المجلدات على الأقراص الموصولة مرتّبة.").foregroundStyle(.secondary) }
                    ForEach(ai.findings.prefix(12)) { f in FindingRow(f: f); if f.id != ai.findings.prefix(12).last?.id { Divider() } }
                }
                if !ai.staleApps.isEmpty {
                    Panel {
                        HStack {
                            Label("برامج لم تُفتح منذ \(ai.unusedDays) يوماً", systemImage: "app.badge.fill").font(FO.heading)
                            Spacer()
                            Text("\(ai.staleApps.count) برنامج · " + ByteCountFormatter.string(fromByteCount: ai.staleApps.reduce(0) { $0 + $1.size }, countStyle: .file)).foregroundStyle(.secondary)
                            Button("عرض") { m.step = .maintenance }
                        }
                    }
                }
            }.padding(16)
        }
    }
    func tile(_ t: String, _ s: String, _ icon: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            VStack(alignment: .leading, spacing: 10) {
                IconChip(symbol: icon, size: 44)
                Text(t).font(.system(size: 17, weight: .semibold))
                Text(s).font(FO.small).foregroundStyle(.secondary).multilineTextAlignment(.leading).lineLimit(2)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct FindingRow: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var ai: SmartAssistant
    let f: ScoutFinding
    var body: some View {
        HStack(spacing: 12) {
            IconChip(symbol: f.suggestsConsolidation ? "film.stack.fill" : "folder.fill", size: 34, filled: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name).font(FO.body.weight(.semibold)).lineLimit(1)
                Text("\(f.volume) · " + [f.videos > 0 ? "فيديو \(f.videos)" : nil, f.audios > 0 ? "صوت \(f.audios)" : nil, f.photos > 0 ? "صور \(f.photos)" : nil,
                                         f.projects > 0 ? "مشاريع \(f.projects)" : nil].compactMap { $0 }.joined(separator: " · ")).font(FO.small).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if f.suggestsConsolidation { Button("تجميع Premiere") { consolidate() }.buttonStyle(.brand) }
            if f.suggestsConsolidation { Button("رتّب") { sort() } } else { Button("رتّب") { sort() }.buttonStyle(.brand) }
            Button { ai.ignore(f) } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary).help("تجاهل هذا المجلد")
        }.padding(.vertical, 4)
    }
    func sort() { m.setRoot(URL(fileURLWithPath: f.path)); ai.newFindings.removeAll { $0.path == f.path }; m.step = .setup }
    func consolidate() { m.pendingConsolidateFolder = URL(fileURLWithPath: f.path); ai.newFindings.removeAll { $0.path == f.path }; m.step = .consolidate }
}

/// Appears when new messy folders are found on a connected disk.
struct ScoutPrompt: View {
    @EnvironmentObject var ai: SmartAssistant
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("وجدت مجلدات غير مرتبة", systemImage: "sparkles").font(FO.title)
            Text("هل تريد ترتيبها؟ لا يتغيّر شيء قبل موافقتك.").foregroundStyle(.secondary)
            ScrollView { VStack(spacing: 2) { ForEach(ai.newFindings) { f in FindingRow(f: f); Divider() } } }.frame(maxHeight: 340)
            HStack { Spacer(); Button("لاحقاً") { ai.newFindings = [] }.controlSize(.large) }
        }.padding(20).frame(width: 680).environment(\.layoutDirection, .rightToLeft)
    }
}

// MARK: 1 · folder

struct SetupView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        ScrollView {
            VStack(spacing: FO.gap) {
                Panel {
                    pathRow("folder.fill", "مجلد العمل", m.rootURL?.path ?? "لم يُحدَّد بعد", "اختيار…", primary: m.rootURL == nil) { m.pickRoot() }
                    Divider()
                    pathRow("tray.full.fill", "مجلد المراجعة", m.reviewURL?.path ?? "—", "تغيير…", primary: false) { m.pickReview() }.disabled(m.rootURL == nil)
                }
                Panel(title: "ماذا يُفعل؟") {
                    HStack { Toggle("كشف الملفات المكررة", isOn: $m.profile.detectExactDuplicates); InfoTip(text: "مقارنة المحتوى الكامل (SHA-256)، لا الاسم فقط."); Spacer() }
                    Divider()
                    HStack {
                        Toggle("انتقاء أفضل الصور", isOn: $m.includeCuration)
                        InfoTip(text: "الصور شبه المتطابقة تُجمع ويُختار أفضلها جودةً وكادراً؛ الضبابية وسيئة التعريض تُقترح للمراجعة.")
                        Spacer()
                        Stepper("حتى \(m.profile.maxPhotosPerUnit) صورة لكل مجلد", value: $m.profile.maxPhotosPerUnit, in: 5...500, step: 5).disabled(!m.includeCuration)
                    }
                    Divider()
                    HStack {
                        Toggle("توحيد أسماء الملفات", isOn: $m.profile.naming.enabled)
                        Text(m.profile.naming.template).font(FO.small).foregroundStyle(.secondary)
                        Spacer()
                        Button("الهيكل والتسمية…") { m.step = .settings }
                    }
                }
                Label("لا يُحذف شيء دون موافقتك — وكل خطوة يمكن التراجع عنها.", systemImage: "checkmark.shield.fill").font(FO.small).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                ForEach(m.scanNotes, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading) }
            }.padding(16)
        }
    }
    func pathRow(_ icon: String, _ title: String, _ value: String, _ button: String, primary: Bool, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            IconChip(symbol: icon, size: 34, filled: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(FO.small).foregroundStyle(.secondary)
                Text(value).font(FO.body).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if primary { Button(button, action: action).buttonStyle(.brand) } else { Button(button, action: action) }
        }
    }
}

// MARK: settings (tabs instead of one endless page)

enum SettingsTab: String, CaseIterable, Identifiable {
    case structure, naming, photos, cleanup, schedule, general
    var id: String { rawValue }
    var title: String {
        switch self { case .structure: return "الهيكل"; case .naming: return "الأسماء"; case .photos: return "الصور"; case .cleanup: return "التنظيف"; case .schedule: return "الجدول"; case .general: return "عام" }
    }
}

struct SettingsView: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var ai: SmartAssistant
    @State private var tab: SettingsTab = .structure
    @State private var newCity = ""
    @State private var newInit = ""
    @State private var newMonth = 4

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) { ForEach(SettingsTab.allCases) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 560).padding(12)
            ScrollView {
                VStack(spacing: FO.gap) {
                    switch tab {
                    case .structure:
                        Panel { StructureEditor(structure: $m.profile.structure) }
                        Panel {
                            Picker("«الوحدة» التي يُرتَّب داخلها", selection: $m.profile.unitDepth) {
                                Text("المجلد المختار كله وحدة واحدة").tag(0)
                                Text("كل مجلد داخله وحدة (مدينة، عميل، حلقة…)").tag(1)
                            }
                            Picker("مجلدات الصور", selection: $m.profile.photoLayout) { Text("الإبقاء على المجلدات الفرعية").tag(PhotoLayout.preserve); Text("كلها في مجلد واحد").tag(PhotoLayout.flat) }
                            TextField("مجلد المونتاج الشهري", text: $m.profile.montageFolderName)
                        }
                    case .naming:
                        Panel { NamingEditor(rule: $m.profile.naming, example: "C0001.MP4", values: ["{المجلد}": "الطائف", "{المدينة}": "الطائف", "{المبادرة}": "اليوم الوطني", "{الأب}": "أبريل", "{التاريخ}": "2026-04-02"]) }
                    case .photos:
                        Panel {
                            Stepper("أقصى عدد صور لكل مجلد: \(m.profile.maxPhotosPerUnit)", value: $m.profile.maxPhotosPerUnit, in: 5...500, step: 5)
                            HStack {
                                Text("حساسية التشابه"); InfoTip(text: "نفس اللقطة عادةً ≤ 0.31، ولقطتان مختلفتان ≥ 0.68. الأقل = صرامة أقل.")
                                Slider(value: Binding(get: { Double(m.profile.similarPhotoDistance) }, set: { m.profile.similarPhotoDistance = Float($0) }), in: 0.2...0.7)
                                Text(String(format: "%.2f", m.profile.similarPhotoDistance)).monospacedDigit()
                            }
                            Toggle("لا أقترح إزالة RAW إلا بتطابق بصري مع JPG", isOn: $m.profile.requireVisualMatchForRawRemoval)
                        }
                    case .cleanup:
                        Panel(title: "ماذا يحدث للمكرر والكاش؟") {
                            Picker("", selection: $m.profile.deletionPolicy) {
                                Text("نقل إلى مجلد المراجعة على نفس القرص — لا يستهلك مساحة").tag(DeletionPolicy.quarantine)
                                Text("سلة المحذوفات").tag(DeletionPolicy.trash)
                                Text("حذف نهائي — يحرّر المساحة فوراً ولا رجعة فيه").tag(DeletionPolicy.delete)
                            }.pickerStyle(.radioGroup).labelsHidden()
                        }
                        Panel {
                            Toggle("كشف الملفات المكررة", isOn: $m.profile.detectExactDuplicates)
                            ListEditor(title: "امتدادات الكاش", items: Binding(get: { m.profile.cacheExtensions.sorted() }, set: { m.profile.cacheExtensions = Set($0) }))
                            ListEditor(title: "أسماء مجلدات الكاش", items: Binding(get: { m.profile.cacheFolderNames.sorted() }, set: { m.profile.cacheFolderNames = Set($0) }))
                        }
                    case .schedule:
                        Panel {
                            if m.profile.schedule.isEmpty { Text("لا توجد صفوف بعد.").foregroundStyle(.secondary) }
                            ForEach(m.profile.schedule) { e in
                                HStack {
                                    Text(m.profile.monthNames[e.month - 1]).frame(width: 80, alignment: .leading)
                                    Text(e.city).font(FO.body.weight(.semibold)); Text(e.initiative).foregroundStyle(.secondary); Spacer()
                                    Button(role: .destructive) { m.profile.schedule.removeAll { $0.id == e.id } } label: { Image(systemName: "trash") }
                                }
                            }
                            Divider()
                            HStack {
                                Picker("", selection: $newMonth) { ForEach(1...12, id: \.self) { Text(m.profile.monthNames[$0 - 1]).tag($0) } }.labelsHidden().frame(width: 110)
                                TextField("المدينة", text: $newCity); TextField("المبادرة", text: $newInit)
                                Button("إضافة") { guard !newCity.isEmpty else { return }; m.profile.schedule.append(ScheduleEntry(month: newMonth, city: newCity, initiative: newInit)); newCity = ""; newInit = "" }.buttonStyle(.brand)
                            }
                        }
                    case .general:
                        Panel(title: "المساعد الذكي") {
                            Toggle("افحص الأقراص ونبّهني بالمجلدات غير المرتبة", isOn: $ai.scoutEnabled)
                            Picker("نبّهني بالبرامج غير المستخدمة بعد", selection: $ai.unusedDays) { Text("90 يوماً").tag(90); Text("180 يوماً").tag(180); Text("سنة").tag(365) }
                        }
                        Panel(title: "الذاكرة المؤقتة") {
                            HStack {
                                Text("معاينات الصور والفيديو: " + ByteCountFormatter.string(fromByteCount: m.cacheSize, countStyle: .file))
                                Spacer()
                                Button("مسح المعاينات المؤقتة") { m.clearCache() }
                            }
                        }
                        Panel { Button("عرض رسالة الترحيب") { ai.showWelcome = true } }
                    }
                }.padding(.horizontal, 16).padding(.bottom, 12)
            }
            Divider()
            FooterBar {
                Text("تُحفظ داخل المشروع نفسه فتنتقل مع القرص").font(FO.small).foregroundStyle(.secondary)
            } trailing: {
                Button { m.saveProfile() } label: { Label("حفظ الإعدادات", systemImage: "checkmark") }.buttonStyle(.brand).controlSize(.large)
            }
        }
    }
}

struct ListEditor: View {
    let title: String
    @Binding var items: [String]
    @State private var text = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(FO.body.weight(.semibold))
            Text(items.joined(separator: "، ")).font(FO.small).foregroundStyle(.secondary).textSelection(.enabled)
            HStack { TextField("إضافة", text: $text); Button("إضافة") { let t = text.trimmingCharacters(in: .whitespaces); if !t.isEmpty { items.append(t); text = "" } } }
        }
    }
}

typealias Card = Panel
