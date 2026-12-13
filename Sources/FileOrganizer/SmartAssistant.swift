import SwiftUI
import AppKit
import UserNotifications
import FOCore

/// Background helper: notices messy media folders on connected disks and apps left unused,
/// and asks the user — it never changes anything by itself.
@MainActor
final class SmartAssistant: ObservableObject {
    @Published var findings: [ScoutFinding] = []
    @Published var newFindings: [ScoutFinding] = []       // shown in the prompt
    @Published var scanning = false
    @Published var unresponsive: [String] = []
    @Published var staleApps: [AppInfo] = []
    @Published var allApps: [AppInfo] = []
    @Published var appsLoading = false
    @Published var showWelcome = !UserDefaults.standard.bool(forKey: "welcomeShown")

    @AppStorage("scoutEnabled") var scoutEnabled = true
    @AppStorage("unusedDays") var unusedDays = 90
    @AppStorage("scoutIgnored") private var ignoredRaw = ""
    /// Folders already shown in the prompt: they stay on the home page but do not pop up again.
    @AppStorage("scoutAnnounced") private var announcedRaw = ""
    @AppStorage("lastAppsNotice") private var lastAppsNotice = 0.0

    private var mountObserver: NSObjectProtocol?
    var ignored: Set<String> { Set(ignoredRaw.split(separator: "\n").map(String.init)) }

    func start(structureNames: Set<String>) {
        guard mountObserver == nil else { return }
        mountObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            Task { @MainActor in self?.scan(volumes: [url], structureNames: structureNames, announce: true) }
        }
        if scoutEnabled { scan(volumes: DriveScout.connectedVolumes(), structureNames: structureNames, announce: true) }
        Task { try? await Task.sleep(nanoseconds: 4_000_000_000); self.loadApps(notify: true) }
    }

    func scan(volumes: [URL], structureNames: Set<String>, announce: Bool) {
        guard scoutEnabled, !volumes.isEmpty else { return }
        scanning = true
        var opts = DriveScout.Options(); opts.ignored = ignored
        let o = opts
        Task.detached(priority: .utility) { [assistant = self] in
            let r = DriveScout.scanAll(volumes, structureNames: structureNames, options: o)
            let result = r.findings, stuck = r.unresponsive
            await MainActor.run {
                let `self` = assistant
                let announced = Set(self.announcedRaw.split(separator: "\n").map(String.init))
                let fresh = result.filter { !announced.contains($0.path) }
                self.findings = (self.findings.filter { f in !volumes.contains { f.path.hasPrefix($0.path) } } + result).sorted { $0.bytes > $1.bytes }
                self.scanning = false
                self.unresponsive = stuck
                if announce && !fresh.isEmpty {
                    self.newFindings = fresh
                    self.announcedRaw = (announced.union(fresh.map { $0.path })).sorted().joined(separator: "\n")
                    self.notify(title: "مجلدات تحتاج ترتيباً", body: "وجد FO \(fresh.count) مجلداً فيه مشاريع وملفات فيديو وصوت غير مرتبة. هل ترتّبها؟")
                }
            }
        }
    }

    func ignore(_ f: ScoutFinding) {
        var s = ignored; s.insert(f.path); ignoredRaw = s.sorted().joined(separator: "\n")
        findings.removeAll { $0.path == f.path }; newFindings.removeAll { $0.path == f.path }
    }

    func loadApps(notify: Bool) {
        appsLoading = true
        let days = unusedDays
        Task.detached(priority: .utility) { [assistant = self] in
            let all = AppUsage.installedApps()
            let stale = AppUsage.stale(all, days: days)
            await MainActor.run {
                let `self` = assistant
                self.allApps = all; self.staleApps = stale; self.appsLoading = false
                // at most one reminder a week
                if notify && !stale.isEmpty && Date().timeIntervalSince1970 - self.lastAppsNotice > 7 * 86400 {
                    self.lastAppsNotice = Date().timeIntervalSince1970
                    let size = ByteCountFormatter.string(fromByteCount: stale.reduce(0) { $0 + $1.size }, countStyle: .file)
                    let adobe = stale.filter { $0.isAdobe }.count
                    self.notify(title: "برامج لم تُستخدم منذ \(days) يوماً",
                                body: "\(stale.count) برنامج (\(size))" + (adobe > 0 ? "، منها \(adobe) من أدوبي" : "") + ". إزالتها توفّر مساحة، ويمكن تنزيلها لاحقاً.")
                }
            }
        }
    }

    func notify(title: String, body: String) {
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let n = UNMutableNotificationContent(); n.title = title; n.body = body
            c.add(UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil))
        }
    }

    func finishWelcome() { UserDefaults.standard.set(true, forKey: "welcomeShown"); showWelcome = false }
}

// MARK: - welcome (first launch)

struct WelcomeView: View {
    let onNext: () -> Void
    var signature: NSImage? {
        Bundle.main.url(forResource: "signature", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("FO").font(.system(size: 20, weight: .heavy)).foregroundStyle(Brand.ink).frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: 10).fill(LinearGradient(colors: [Brand.yellow, Brand.yellowDeep], startPoint: .top, endPoint: .bottom)))
                Text("يا أهلًا").font(.largeTitle.bold())
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("شغلكم وتعبكم يستاهل الاهتمام، وعشان كذا سويت لكم FO: يرتّب ملفاتكم، ويأرشف أعمالكم، وينظّف أجهزتكم.")
                Text("يشتغل بدون إنترنت، وملفاتكم تبقى عندكم ولا ينرفع منها شيء.")
                Text("الله يوفّقكم، ومن نجاح لنجاح.")
            }
            .font(.title3).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("يحيى العيدروس").font(.title3.bold())
                Group {
                    if let img = signature { Image(nsImage: img).resizable().scaledToFit() }
                    else {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4])).foregroundStyle(.secondary)
                            .overlay(Text("مكان التوقيع").font(FO.small).foregroundStyle(.secondary))
                    }
                }.frame(width: 220, height: 70, alignment: .leading)
                Text(ReportPDF.developerLine).font(FO.small).foregroundStyle(.secondary)
            }
            HStack { Spacer(); Button("التالي", action: onNext).buttonStyle(.brand).controlSize(.large).keyboardShortcut(.defaultAction) }
        }
        .padding(28).frame(width: 600)
        .environment(\.layoutDirection, .rightToLeft)
    }
}
