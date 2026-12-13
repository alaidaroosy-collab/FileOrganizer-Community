import Foundation
import AppKit
import ImageIO
import QuickLookThumbnailing
import AVFoundation
import CryptoKit

/// Thumbnails for any file the system can preview (JPEG, RAW, video…). Cached on disk and reused.
public final class Thumbnailer: @unchecked Sendable {
    public static let shared = Thumbnailer()
    private let mgr = TempManager.shared

    public func cachedURL(for url: URL, maxSide: CGFloat) -> URL {
        let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let key = "\(url.path)|\(attrs[.size] ?? 0)|\((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(Int(maxSide))"
        let h = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return mgr.thumbsDir.appendingPathComponent(h + ".jpg")
    }

    /// Synchronous (blocks the calling background thread, never call from the main thread).
    public func image(for url: URL, maxSide: CGFloat = 320) -> CGImage? {
        let cache = cachedURL(for: url, maxSide: maxSide)
        if let src = CGImageSourceCreateWithURL(cache as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) { return img }
        var result: CGImage? = fromImageIO(url, maxSide) ?? fromVideo(url, maxSide)
        if result == nil { result = fromQuickLook(url, maxSide) }
        if let r = result { write(r, to: cache) }
        return result
    }

    private func fromImageIO(_ url: URL, _ side: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    private func fromVideo(_ url: URL, _ side: CGFloat) -> CGImage? {
        let ext = url.pathExtension.lowercased()
        guard ["mp4", "mov", "m4v", "mxf", "mts", "m2ts", "avi"].contains(ext) else { return nil }
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: side, height: side)
        let sem = DispatchSemaphore(value: 0)
        var out: CGImage?
        let t = CMTime(seconds: 2, preferredTimescale: 600)
        gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: t)]) { _, img, _, _, _ in out = img; sem.signal() }
        _ = sem.wait(timeout: .now() + 20)
        return out
    }

    private func fromQuickLook(_ url: URL, _ side: CGFloat) -> CGImage? {
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: 1, representationTypes: .thumbnail)
        let sem = DispatchSemaphore(value: 0)
        var out: CGImage?
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in out = rep?.cgImage; sem.signal() }
        _ = sem.wait(timeout: .now() + 20)
        return out
    }

    private func write(_ img: CGImage, to url: URL) {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        CGImageDestinationFinalize(d)
    }
}
