import Foundation

/// One `<Media>` definition inside a Premiere project.
public struct PremiereMedia: Codable, Hashable, Sendable {
    public var uid: String
    public var filePath: String?
    public var actualPath: String?
    public var relativePath: String?
    public var title: String?
    /// `CCFileModTime` in microseconds since 1970 — Premiere's record of the file's modification time.
    public var modTimeMicros: Int64?
    /// True when a clip on any sequence timeline (including nested sequences) points at this media.
    public var usedOnTimeline: Bool

    /// The path Premiere will try first.
    public var path: String? { (actualPath?.isEmpty == false ? actualPath : nil) ?? filePath }
    public var modDate: Date? { modTimeMicros.map { Date(timeIntervalSince1970: Double($0) / 1_000_000) } }
}

public struct PremiereProjectInfo: Sendable {
    public var url: URL
    public var media: [PremiereMedia]
    public var trackItems: Int
    public var sequences: Int
    public var filePaths: [String] { media.compactMap { $0.path } }
}

public enum PremiereProject {
    public static func readXML(_ url: URL) throws -> Data {
        try Gzip.decompress(Data(contentsOf: url))
    }

    public static func writeXML(_ xml: Data, to url: URL) throws {
        try Gzip.compress(xml).write(to: url, options: .atomic)
    }

    /// Parses the project and marks which media are really used on a timeline.
    ///
    /// Every top-level object has an `ObjectID`/`ObjectUID`; children point at others with `ObjectRef`/`ObjectURef`.
    /// Starting from every `*ClipTrackItem` (a clip placed on a track) and following references reaches
    /// SubClip → VideoClip/AudioClip → *MediaSource → Media, and through nested sequences as well.
    public static func analyze(url: URL) throws -> PremiereProjectInfo {
        let xml = try readXML(url)
        let p = Parser()
        let parser = XMLParser(data: xml)
        parser.delegate = p
        guard parser.parse() else { throw GzipError.corrupt("XML غير سليم: \(parser.parserError?.localizedDescription ?? "")") }

        var seen = Set<String>()
        var stack = p.tags.filter { $0.value.hasSuffix("ClipTrackItem") }.map { $0.key }
        let trackItems = stack.count
        while let k = stack.popLast() {
            guard !seen.contains(k) else { continue }
            seen.insert(k)
            for r in p.edges[k] ?? [] where !seen.contains(r) { stack.append(r) }
        }
        var media: [PremiereMedia] = []
        for (uid, var m) in p.media where (m.filePath?.isEmpty == false || m.actualPath?.isEmpty == false) {
            m.usedOnTimeline = seen.contains(uid)
            media.append(m)
        }
        media.sort { ($0.path ?? "") < ($1.path ?? "") }
        return PremiereProjectInfo(url: url, media: media, trackItems: trackItems, sequences: p.tags.values.filter { $0 == "Sequence" }.count)
    }

    final class Parser: NSObject, XMLParserDelegate {
        var depth = 0
        var current: String?
        var tags: [String: String] = [:]
        var edges: [String: [String]] = [:]
        var media: [String: PremiereMedia] = [:]
        var mediaUID: String?
        var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            depth += 1
            text = ""
            if depth == 2 {
                if let id = a["ObjectID"] ?? a["ObjectUID"] {
                    current = id
                    tags[id] = name
                    if name == "Media", let uid = a["ObjectUID"] {
                        mediaUID = uid
                        media[uid] = PremiereMedia(uid: uid, usedOnTimeline: false)
                    }
                }
            } else if depth > 2, let c = current, let r = a["ObjectRef"] ?? a["ObjectURef"] {
                edges[c, default: []].append(r)
            }
        }
        func parser(_ parser: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if depth == 3, let uid = mediaUID {
                switch name {
                case "FilePath": media[uid]?.filePath = text
                case "ActualMediaFilePath": media[uid]?.actualPath = text
                case "RelativePath": media[uid]?.relativePath = text
                case "Title": media[uid]?.title = text
                case "CCFileModTime": media[uid]?.modTimeMicros = Int64(text)
                default: break
                }
            }
            if depth == 2 { current = nil; mediaUID = nil }
            depth -= 1
        }
    }
}

/// Rewrites media paths inside a project's XML without touching anything else in the file.
public enum PremiereRelinker {
    public struct Result: Sendable {
        public var xml: Data
        public var mediaBlocks: Int
        public var changed: Int
    }

    /// - Parameters:
    ///   - mapping: referenced path as written in the project → new absolute path.
    ///   - oldProjectDir: folder the project file lived in (to resolve old relative paths).
    ///   - newProjectDir: folder the project file will live in (to write new relative paths).
    public static func rewrite(xml: Data, mapping: [String: String], oldProjectDir: String, newProjectDir: String) throws -> Result {
        guard let s = String(data: xml, encoding: .utf8) else { throw GzipError.corrupt("ترميز غير UTF-8") }
        let ns = s as NSString
        let re = try NSRegularExpression(pattern: "<Media ObjectUID=\"[^\"]+\"[^>]*>.*?</Media>", options: [.dotMatchesLineSeparators])
        let norm = Dictionary(mapping.map { ($0.key.nfc, $0.value) }, uniquingKeysWith: { a, _ in a })
        var out = ""
        out.reserveCapacity(ns.length + 4096)
        var last = 0, blocks = 0, changed = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let block = ns.substring(with: m.range)
            let (nb, did) = rewriteBlock(block, mapping: norm, oldDir: oldProjectDir, newDir: newProjectDir)
            out += nb
            blocks += 1
            if did { changed += 1 }
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return Result(xml: Data(out.utf8), mediaBlocks: blocks, changed: changed)
    }

    static func rewriteBlock(_ block: String, mapping: [String: String], oldDir: String, newDir: String) -> (String, Bool) {
        func value(_ tag: String) -> String? {
            guard let r = block.range(of: "<\(tag)>"), let e = block.range(of: "</\(tag)>", range: r.upperBound..<block.endIndex) else { return nil }
            return unescape(String(block[r.upperBound..<e.lowerBound]))
        }
        let actual = value("ActualMediaFilePath"), file = value("FilePath"), rel = value("RelativePath")
        var newAbs: String?
        for cand in [actual, file].compactMap({ $0 }) where newAbs == nil { newAbs = mapping[cand.nfc] }
        if newAbs == nil, let r = rel {
            let abs = URL(fileURLWithPath: r, relativeTo: URL(fileURLWithPath: oldDir, isDirectory: true)).standardizedFileURL.path
            newAbs = mapping[abs.nfc]
        }
        guard let target = newAbs else {
            // file not moved: only the relative path may need updating if the project moved
            guard oldDir != newDir, let abs = actual ?? file, rel != nil else { return (block, false) }
            return (replace(block, tag: "RelativePath", with: relativePath(from: newDir, to: abs)), true)
        }
        var b = block
        if actual != nil { b = replace(b, tag: "ActualMediaFilePath", with: target) }
        if file != nil { b = replace(b, tag: "FilePath", with: target) }
        if rel != nil { b = replace(b, tag: "RelativePath", with: relativePath(from: newDir, to: target)) }
        return (b, b != block)
    }

    static func replace(_ block: String, tag: String, with v: String) -> String {
        guard let r = block.range(of: "<\(tag)>"), let e = block.range(of: "</\(tag)>", range: r.upperBound..<block.endIndex) else { return block }
        var b = block
        b.replaceSubrange(r.upperBound..<e.lowerBound, with: escape(v))
        return b
    }

    public static func relativePath(from dir: String, to file: String) -> String {
        let a = URL(fileURLWithPath: dir, isDirectory: true).standardizedFileURL.pathComponents
        let b = URL(fileURLWithPath: file).standardizedFileURL.pathComponents
        var i = 0
        while i < a.count && i < b.count && a[i].nfc == b[i].nfc { i += 1 }
        let ups = Array(repeating: "..", count: a.count - i)
        return (ups + b[i...]).joined(separator: "/")
    }

    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
         .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
    }
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
