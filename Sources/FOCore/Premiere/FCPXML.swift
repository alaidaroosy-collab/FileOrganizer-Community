import Foundation

public enum TimelineMediaKind: String, Codable, Sendable { case video, audio, image, other }

/// One file referenced by an exported Final Cut Pro XML (Premiere: File ▸ Export ▸ Final Cut Pro XML).
public struct XMLTimelineMedia: Codable, Hashable, Sendable {
    public var path: String
    public var kind: TimelineMediaKind
    public var exists: Bool
    public var name: String { (path as NSString).lastPathComponent }
}

/// Reads the media an editor's XML export actually uses on its sequences — video, audio and stills, including
/// nested sequences. The XML says what is *used*; it is never used to rewrite a project.
public enum FCPXML {
    static let videoExt: Set<String> = ["mp4", "mov", "m4v", "mxf", "mts", "m2ts", "avi", "mkv", "braw", "r3d"]
    static let audioExt: Set<String> = ["wav", "mp3", "aac", "m4a", "aif", "aiff", "flac", "ogg"]
    static let imageExt: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "psd", "psb", "ai", "eps", "svg", "heic", "gif", "webp", "arw", "cr2", "dng"]

    public static func parse(_ urls: [URL]) throws -> [XMLTimelineMedia] {
        var seen = Set<String>(), out: [XMLTimelineMedia] = []
        for u in urls {
            let p = Parser()
            let x = XMLParser(data: try Data(contentsOf: u))
            x.delegate = p
            guard x.parse() else { throw NSError(domain: "FCPXML", code: 1, userInfo: [NSLocalizedDescriptionKey: "ملف XML غير سليم: \(u.lastPathComponent)"]) }
            guard p.sawRoot else { throw NSError(domain: "FCPXML", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(u.lastPathComponent) ليس تصدير Final Cut Pro XML من Premiere"]) }
            for raw in p.paths {
                guard let path = decode(raw), seen.insert(path.nfc).inserted else { continue }
                let e = (path as NSString).pathExtension.lowercased()
                out.append(XMLTimelineMedia(path: path, kind: videoExt.contains(e) ? .video : audioExt.contains(e) ? .audio : imageExt.contains(e) ? .image : .other,
                                            exists: FileManager.default.fileExists(atPath: path)))
            }
        }
        return out
    }

    /// file://localhost/Volumes/My%20Disk/clip.mp4 → /Volumes/My Disk/clip.mp4 (also file:///…, Windows-style drive paths are ignored)
    static func decode(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.lowercased().hasPrefix("file:") else { return t.hasPrefix("/") ? t : nil }
        t = String(t.dropFirst(5))
        if t.hasPrefix("//localhost") { t = String(t.dropFirst(11)) } else if t.hasPrefix("//") { t = String(t.dropFirst(2)); if let i = t.firstIndex(of: "/") { t = String(t[i...]) } }
        guard let d = t.removingPercentEncoding, d.hasPrefix("/") else { return nil }
        return d
    }

    final class Parser: NSObject, XMLParserDelegate {
        var paths: [String] = []
        var text = ""
        var sawRoot = false
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if name == "xmeml" || name == "fcpxml" { sawRoot = true }
            text = ""
        }
        func parser(_ parser: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "pathurl" && !text.isEmpty { paths.append(text) }
        }
    }
}
