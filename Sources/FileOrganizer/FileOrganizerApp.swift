import SwiftUI

@main
struct FileOrganizerApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var assistant = SmartAssistant()
    var body: some Scene {
        WindowGroup("FileOrganizer (FO) — فرز وتنظيف الملفات") {
            ContentView()
                .environmentObject(model)
                .environmentObject(assistant)
                .environment(\.layoutDirection, .rightToLeft)
                .tint(Brand.accent)
                .frame(minWidth: 1060, minHeight: 680)
                .alert("تنبيه", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                    Button("حسناً", role: .cancel) {}
                } message: { Text(model.errorMessage ?? "") }
        }
        .windowResizability(.contentMinSize)
    }
}
