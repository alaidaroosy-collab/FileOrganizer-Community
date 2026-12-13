import Foundation
import AppKit

public struct VolumeTrashStatus: Identifiable, Sendable {
    public var id: String { mountPoint }
    public var mountPoint: String
    public var fileSystem: String
    public var noOwners: Bool
    public var atRisk: Bool          // exFAT/FAT/NTFS mounted with noowners → "Empty Trash" silently fails
    public var stuckItems: [String]  // items in the unified Trash that physically live on this disk
    /// true only when the disk is at risk: on a normal disk these items simply wait for 'Empty Trash'
    public var isStuck: Bool { atRisk && !stuckItems.isEmpty }
    public var cleanCommand: String? // the exact command for the user to run (never executed by the app)
}

/// Detects the silent "Empty Trash" failure on exFAT/FAT/NTFS disks, on any Mac, without knowing disk names.
/// Read-only: it lists what is stuck and prints the command — deleting is always the user's decision.
public enum ExternalTrash {
    public static let riskyFS: Set<String> = ["exfat", "msdos", "ntfs", "ufsd_ntfs", "tuxera_ntfs"]

    public static func mountedVolumes() -> [(path: String, fs: String, noOwners: Bool)] {
        var ptr: UnsafeMutablePointer<statfs>?
        let n = getmntinfo(&ptr, MNT_NOWAIT)
        guard n > 0, let list = ptr else { return [] }
        var out: [(String, String, Bool)] = []
        for i in 0..<Int(n) {
            var s = list[i]
            let path = withUnsafePointer(to: &s.f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
            let fs = withUnsafePointer(to: &s.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) } }
            guard path.hasPrefix("/Volumes/") else { continue }                    // external / user volumes only
            out.append((path, fs, (s.f_flags & UInt32(MNT_IGNORE_OWNERSHIP)) != 0))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    /// Items currently in the unified Trash (read through Finder, which is allowed to see every disk's trash).
    public static func trashItemsViaFinder() -> (items: [String], error: String?) {
        let src = """
        tell application "Finder"
            set outLines to {}
            set n to count of items of trash
            repeat with idx from 1 to n
                try
                    set end of outLines to POSIX path of ((item idx of trash) as alias)
                end try
            end repeat
            set AppleScript's text item delimiters to linefeed
            return outLines as text
        end tell
        """
        var err: NSDictionary?
        guard let s = NSAppleScript(source: src) else { return ([], "تعذّر تجهيز الطلب") }
        let r = s.executeAndReturnError(&err)
        if let e = err { return ([], (e[NSAppleScript.errorMessage] as? String) ?? "رفض الوصول إلى Finder — اسمح للبرنامج من الإعدادات ‹الخصوصية والأمان ← الأتمتة›") }
        return ((r.stringValue ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }, nil)
    }

    public static func check() -> (volumes: [VolumeTrashStatus], finderError: String?) {
        let vols = mountedVolumes()
        let (trash, err) = trashItemsViaFinder()
        let uid = getuid()
        var out: [VolumeTrashStatus] = []
        for v in vols {
            let risky = riskyFS.contains(v.fs.lowercased()) && v.noOwners
            let stuck = trash.filter { $0.nfc.hasPrefix((v.path + "/").nfc) }
            let cmd = (risky && !stuck.isEmpty) ? "sudo rm -rf \"\(v.path)/.Trashes/\(uid)\"/*" : nil
            out.append(VolumeTrashStatus(mountPoint: v.path, fileSystem: v.fs, noOwners: v.noOwners, atRisk: risky, stuckItems: stuck, cleanCommand: cmd))
        }
        return (out, err)
    }
}

public enum TrashPurgeResult: Sendable, Equatable {
    case done
    case cancelled                  // the user closed the password window
    case needsFullDiskAccess        // macOS privacy protection blocked the deletion
    case refused(String)            // our own safety checks said no
    case failed(String)
}

public extension ExternalTrash {
    /// The only folder this app may ever purge: `<mount point>/.Trashes/<uid>` on an at-risk disk.
    static func purgeTarget(for v: VolumeTrashStatus) -> String? {
        guard v.atRisk, v.mountPoint.hasPrefix("/Volumes/"), !v.mountPoint.contains("/../") else { return nil }
        let t = v.mountPoint + "/.Trashes/\(getuid())"
        guard mountedVolumes().contains(where: { $0.path == v.mountPoint }) else { return nil }
        return t
    }

    /// Permanently deletes the contents of that disk's trash folder. macOS shows its own password window
    /// (the app never sees the password). `find -mindepth 1 -delete` only ever touches what is inside the folder.
    static func purge(_ v: VolumeTrashStatus) -> TrashPurgeResult {
        guard let target = purgeTarget(for: v) else { return .refused("القرص ليس من النوع المعرّض أو لم يعد موجوداً") }
        let q = "'" + target.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let shell = "test -d \(q) && /usr/bin/find \(q) -mindepth 1 -delete"
        let script = "do shell script \"\(shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges with prompt \"FileOrganizer يحتاج كلمة المرور لحذف محتوى سلة القرص «\((v.mountPoint as NSString).lastPathComponent)» نهائياً.\""
        var err: NSDictionary?
        _ = NSAppleScript(source: script)?.executeAndReturnError(&err)
        guard let e = err else { return .done }
        let code = (e[NSAppleScript.errorNumber] as? Int) ?? 0
        let msg = (e[NSAppleScript.errorMessage] as? String) ?? ""
        if code == -128 { return .cancelled }
        if msg.localizedCaseInsensitiveContains("Operation not permitted") { return .needsFullDiskAccess }
        return .failed(msg)
    }
}
