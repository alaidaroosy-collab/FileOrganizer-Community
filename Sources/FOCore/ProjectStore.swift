import Foundation

/// Everything the tool persists lives in a hidden `.fileorganizer` folder *inside the media root*,
/// so profile, plans and undo journals travel with the disk between devices.
public struct ProjectStore {
    public let root: URL
    public init(root: URL) { self.root = root }
    public var dir: URL { root.appendingPathComponent(".fileorganizer", isDirectory: true) }
    public var profileURL: URL { dir.appendingPathComponent("profile.json") }
    public var journalsDir: URL { dir.appendingPathComponent("journals", isDirectory: true) }
    public var reportsDir: URL { dir.appendingPathComponent("reports", isDirectory: true) }

    public func loadProfile() -> Profile {
        (try? Profile.load(from: profileURL)) ?? Profile.default
    }
    public func saveProfile(_ p: Profile) throws { try p.save(to: profileURL) }

    public func journals() -> [URL] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: journalsDir, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.hasDirectoryPath }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
