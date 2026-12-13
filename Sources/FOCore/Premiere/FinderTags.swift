import Foundation

/// Finder colour tags. Stored as the standard `com.apple.metadata:_kMDItemUserTags` attribute, so the colour
/// shows in Finder, Spotlight and the Premiere media browser — without moving or renaming the file.
public enum FinderTag: String, Codable, CaseIterable, Sendable, Identifiable {
    case red, orange, yellow, green, blue, purple, gray
    public var id: String { rawValue }
    var colorIndex: Int { switch self { case .gray: return 1; case .green: return 2; case .purple: return 3; case .blue: return 4; case .yellow: return 5; case .red: return 6; case .orange: return 7 } }
    var systemName: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    public var title: String {
        switch self {
        case .red: return "أحمر"; case .orange: return "برتقالي"; case .yellow: return "أصفر"; case .green: return "أخضر"
        case .blue: return "أزرق"; case .purple: return "بنفسجي"; case .gray: return "رمادي"
        }
    }
}

public enum FinderTags {
    static let attr = "com.apple.metadata:_kMDItemUserTags"

    public static func rawValue(_ path: String) -> Data? {
        let n = getxattr(path, attr, nil, 0, 0, XATTR_NOFOLLOW)
        guard n > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: n)
        let r = getxattr(path, attr, &buf, n, 0, XATTR_NOFOLLOW)
        return r > 0 ? Data(buf.prefix(r)) : nil
    }

    static func entries(_ raw: Data?) -> [String] {
        guard let raw, let a = try? PropertyListSerialization.propertyList(from: raw, options: [], format: nil) as? [String] else { return [] }
        return a
    }

    /// Tag names currently on the file ("Red", "Green"…), without colour suffixes.
    public static func names(_ path: String) -> [String] {
        entries(rawValue(path)).map { $0.split(separator: "\n").first.map(String.init) ?? $0 }
    }

    /// Adds the colour tag (keeping any tags the user already has). Returns the previous raw value so it can be restored.
    @discardableResult
    public static func add(_ tag: FinderTag, to path: String) throws -> Data? {
        let previous = rawValue(path)
        var list = entries(previous)
        let mine = "\(tag.systemName)\n\(tag.colorIndex)"
        if !list.contains(mine) { list.append(mine) }
        try write(try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0), to: path)
        return previous
    }

    /// Restores a value returned by `add` (nil = the file had no tags at all).
    public static func restore(_ raw: Data?, on path: String) throws {
        if let raw { try write(raw, to: path) }
        else if removexattr(path, attr, XATTR_NOFOLLOW) != 0 && errno != ENOATTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func write(_ data: Data, to path: String) throws {
        let r = data.withUnsafeBytes { setxattr(path, attr, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
        if r != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
