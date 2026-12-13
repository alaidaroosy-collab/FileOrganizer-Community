import AppKit
import UniformTypeIdentifiers

/// Folder chooser shown as a sheet on the app's own window, so it always appears on the same screen
/// as the app (a free-floating panel can open on another monitor and look like nothing happened).
enum FolderPicker {
    static func choose(message: String, prompt: String = "اختيار", multiple: Bool = false, canCreate: Bool = false, _ done: @escaping ([URL]) -> Void) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false
        p.allowsMultipleSelection = multiple; p.canCreateDirectories = canCreate
        p.message = message; p.prompt = prompt
        if let w = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
            p.beginSheetModal(for: w) { r in if r == .OK { done(p.urls) } }
        } else if p.runModal() == .OK { done(p.urls) }
    }

    static func chooseFiles(message: String, types: [UTType], prompt: String = "إضافة", _ done: @escaping ([URL]) -> Void) {
        let p = NSOpenPanel()
        p.canChooseDirectories = false; p.canChooseFiles = true; p.allowsMultipleSelection = true
        p.allowedContentTypes = types; p.message = message; p.prompt = prompt
        if let w = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
            p.beginSheetModal(for: w) { r in if r == .OK { done(p.urls) } }
        } else if p.runModal() == .OK { done(p.urls) }
    }
}
