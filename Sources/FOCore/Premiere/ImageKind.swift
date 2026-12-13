import Foundation
import ImageIO
import CoreGraphics

public enum ImageKind: String, Codable, CaseIterable, Sendable {
    case logo, fullFrame, cutout, ai, design, screenshot

    public var slot: Slot {
        switch self {
        case .logo: return .photoLogo
        case .fullFrame: return .photoFull
        case .cutout: return .photoCutout
        case .ai: return .photoAI
        case .design: return .photoDesign
        case .screenshot: return .photoScreenshot
        }
    }
    public var folder: String {
        switch self {
        case .logo: return "01 - شعارات"
        case .fullFrame: return "02 - صور كاملة"
        case .cutout: return "03 - صور مفرغة PNG"
        case .ai: return "04 - صور AI"
        case .design: return "05 - ملفات تصميم"
        case .screenshot: return "06 - لقطات شاشة"
        }
    }
}

public struct ImageClassification: Sendable {
    public var kind: ImageKind
    public var sure: Bool
    public var why: String
}

/// Classifies an image by name keywords, embedded AI provenance metadata (C2PA / IPTC digital source
/// type), transparency and colour count. Heuristic decisions are flagged `sure = false` for review.
public enum ImageClassifier {
    static let designExt: Set<String> = ["psd", "psb", "ai", "eps", "svg", "indd", "xd", "fig", "sketch"]
    static let logoWords = ["logo", "لوجو", "لوقو", "شعار", "brand", "icon", "أيقونة", "ايقونة", "watermark", "علامة"]
    static let aiWords = ["firefly", "midjourney", "dall-e", "dalle", "dall_e", "openai", "chatgpt", "gemini", "leonardo", "ideogram", "stable diffusion",
                          "stablediffusion", "sdxl", "generated", "مولد", "مولدة", "ذكاء اصطناعي"]
    static let aiTokens: Set<String> = ["ai", "genai", "mj", "sd"]
    static let screenshotWords = ["screenshot", "screen shot", "لقطة شاشة", "cleanshot", "snip"]

    public static func classify(_ url: URL) -> ImageClassification {
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        if designExt.contains(ext) { return .init(kind: .design, sure: true, why: "ملف تصميم .\(ext)") }
        if screenshotWords.contains(where: { name.contains($0) }) { return .init(kind: .screenshot, sure: true, why: "الاسم يدل على لقطة شاشة") }
        if hasAIProvenance(url) { return .init(kind: .ai, sure: true, why: "بيانات المصدر تقول إنها مولَّدة بالذكاء الاصطناعي") }
        let tokens = Set(name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        if aiWords.contains(where: { name.contains($0) }) || !tokens.isDisjoint(with: aiTokens) { return .init(kind: .ai, sure: false, why: "الاسم يوحي بصورة AI") }
        let named = logoWords.contains(where: { name.contains($0) })
        guard let a = alphaStats(url) else { return .init(kind: named ? .logo : .fullFrame, sure: named, why: "تعذّر تحليل الصورة") }
        if a.transparent >= 0.01 {
            if named { return .init(kind: .logo, sure: true, why: "شفافة والاسم شعار") }
            if a.colors <= 48 { return .init(kind: .logo, sure: false, why: "شفافة بألوان قليلة (\(a.colors))") }
            return .init(kind: .cutout, sure: false, why: "شفافة بألوان كثيرة: صورة مفرغة")
        }
        if named { return .init(kind: .logo, sure: false, why: "الاسم شعار لكن بلا شفافية") }
        return .init(kind: .fullFrame, sure: true, why: "صورة كاملة بلا شفافية")
    }

    /// Looks for C2PA manifests or the IPTC "trainedAlgorithmicMedia" digital-source-type in the file.
    static func hasAIProvenance(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 512 * 1024)) ?? Data()
        let markers = ["trainedAlgorithmicMedia", "compositeWithTrainedAlgorithmicMedia", "c2pa.actions", "Adobe Firefly", "DALL-E", "Midjourney"]
        return markers.contains { head.range(of: Data($0.utf8)) != nil }
    }

    /// Fraction of (mostly) transparent pixels and the number of distinct quantised colours among opaque pixels.
    static func alphaStats(_ url: URL) -> (transparent: Double, colors: Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let hasAlpha = (props?[kCGImagePropertyHasAlpha] as? Bool) ?? false
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 96]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let w = img.width, hgt = img.height
        var px = [UInt8](repeating: 0, count: w * hgt * 4)
        let ok = px.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: w, height: hgt, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.clear(CGRect(x: 0, y: 0, width: w, height: hgt)); c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: hgt)); return true
        }
        guard ok else { return nil }
        var transp = 0; var colors = Set<Int>()
        for i in 0..<(w * hgt) {
            let a = px[i * 4 + 3]
            if a < 250 { transp += 1; if a < 30 { continue } }
            colors.insert(Int(px[i * 4] >> 4) << 8 | Int(px[i * 4 + 1] >> 4) << 4 | Int(px[i * 4 + 2] >> 4))
        }
        return (hasAlpha ? Double(transp) / Double(w * hgt) : 0, colors.count)
    }
}
