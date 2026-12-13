import Foundation
import AppKit
import ImageIO
import Vision

public struct PhotoFeatures {
    public var sharpness: Double          // variance of the Laplacian on an 800 px grayscale copy
    public var meanLuma: Double           // 0...255
    public var clipped: Double            // fraction of crushed/blown pixels
    public var faces: [CGRect]            // Vision normalised rects (origin bottom-left)
    public var width: Int
    public var height: Int
    public var print: VNFeaturePrintObservation?
    public var colorHist: [Float] = []   // 4x4x4 RGB histogram, sums to 1

    /// 0...1 – faces not cut by the frame and placed on a sensible composition point; neutral 0.5 without faces.
    public var composition: Double {
        guard !faces.isEmpty else { return 0.5 }
        var cut = 0
        for f in faces where f.minX < 0.01 || f.minY < 0.01 || f.maxX > 0.99 || f.maxY > 0.99 { cut += 1 }
        let cx = faces.map { $0.midX }.reduce(0, +) / Double(faces.count)
        let cy = 1 - faces.map { $0.midY }.reduce(0, +) / Double(faces.count)
        var best = 9.0
        for tx in [1.0 / 3, 0.5, 2.0 / 3] { for ty in [1.0 / 3, 0.5] { best = min(best, hypot(cx - tx, cy - ty)) } }
        let area = min(faces.map { $0.width * $0.height }.reduce(0, +) * 12, 1)
        let score = max(0, 1 - best * 1.6) * 0.6 + area * 0.4 - 0.5 * Double(cut) / Double(faces.count)
        return max(0, min(1, score))
    }
}

public enum PhotoAnalyzer {
    /// Decodes a downsampled copy (works for JPEG/HEIC and camera RAW through ImageIO).
    public static func load(_ url: URL, maxSide: CGFloat = 800) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxSide]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    public static func analyze(_ url: URL, withFaces: Bool = true) -> PhotoFeatures? {
        guard let img = load(url) else { return nil }
        let w = img.width, h = img.height
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        guard ok, w > 2, h > 2 else { return nil }
        var sum = 0.0, sumSq = 0.0, n = 0.0
        var clip = 0, total = 0, mean = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let c = Int(pixels[y * w + x])
                let lap = Double(4 * c - Int(pixels[y * w + x - 1]) - Int(pixels[y * w + x + 1]) - Int(pixels[(y - 1) * w + x]) - Int(pixels[(y + 1) * w + x]))
                sum += lap; sumSq += lap * lap; n += 1
                mean += Double(c); total += 1
                if c < 8 || c > 247 { clip += 1 }
            }
        }
        let variance = sumSq / n - (sum / n) * (sum / n)
        var f = PhotoFeatures(sharpness: variance, meanLuma: mean / Double(total), clipped: Double(clip) / Double(total), faces: [], width: w, height: h, print: nil)

        f.colorHist = colorHistogram(img)
        let handler = VNImageRequestHandler(cgImage: img, options: [:])
        let fp = VNGenerateImageFeaturePrintRequest()
        var reqs: [VNRequest] = [fp]
        let fr = VNDetectFaceRectanglesRequest()
        if withFaces { reqs.append(fr) }
        try? handler.perform(reqs)
        f.print = fp.results?.first as? VNFeaturePrintObservation
        if withFaces { f.faces = (fr.results ?? []).map { $0.boundingBox } }
        return f
    }

    static func colorHistogram(_ img: CGImage) -> [Float] {
        let w = 48, h = 32
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            c.interpolationQuality = .medium
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        guard ok else { return [] }
        var hist = [Float](repeating: 0, count: 64)
        for i in 0..<(w * h) { hist[Int(px[i * 4] >> 6) * 16 + Int(px[i * 4 + 1] >> 6) * 4 + Int(px[i * 4 + 2] >> 6)] += 1 }
        let t = Float(w * h)
        return hist.map { $0 / t }
    }

    /// Bhattacharyya coefficient of the two colour histograms: 1 = identical palette, ~0 = unrelated.
    public static func colorSimilarity(_ a: PhotoFeatures, _ b: PhotoFeatures) -> Float {
        guard a.colorHist.count == 64, b.colorHist.count == 64 else { return 0 }
        var s: Float = 0
        for i in 0..<64 { s += (a.colorHist[i] * b.colorHist[i]).squareRoot() }
        return s
    }

    /// "Same scene": Vision content distance AND colour palette must both agree. Requiring both makes
    /// a false positive (proposing a *different* photo for removal) much less likely.
    public static func sameScene(_ a: PhotoFeatures, _ b: PhotoFeatures, maxDistance: Float, minColor: Float = 0.80) -> Bool {
        guard let d = distance(a, b) else { return false }
        return d < maxDistance && colorSimilarity(a, b) >= minColor
    }

    public static func distance(_ a: PhotoFeatures, _ b: PhotoFeatures) -> Float? {
        guard let pa = a.print, let pb = b.print else { return nil }
        var d: Float = 0
        return (try? pa.computeDistance(&d, to: pb)) != nil ? d : nil
    }
}
