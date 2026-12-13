import Foundation

public struct CurationSummary: Sendable {
    public var unit: String
    public var considered: Int
    public var kept: Int
    public var similar: Int
    public var lowQuality: Int
    public var overLimit: Int
}

public struct CurationResult {
    public var removals: [Removal] = []
    public var kept: [String: [String]] = [:]          // unit -> kept relPaths
    public var summaries: [CurationSummary] = []
    public var rawChecked = 0
    public var rawMatched = 0
}

/// Picks a small, varied, well-framed set of photos per unit and proposes everything else for the
/// review folder. It never decides alone: every proposal carries a reason and can be unticked.
public final class PhotoCurator {
    let root: URL
    let profile: Profile
    let classifier: Classifier
    public var rawMatchDistance: Float = 0.40
    static let rawExts: Set<String> = ["arw", "cr2", "cr3", "nef", "dng", "raf", "orf", "rw2"]
    static let stillExts: Set<String> = ["jpg", "jpeg", "heic"]

    public init(root: URL, profile: Profile) { self.root = root; self.profile = profile; self.classifier = Classifier(profile: profile) }

    public func curate(entries: [FileEntry], excluded: Set<String>, progress: ((String, Int, Int) -> Void)? = nil, cancel: (() -> Bool)? = nil) -> CurationResult {
        var result = CurationResult()
        let live = entries.filter { !excluded.contains($0.relPath) }
        let photos = live.filter { PhotoCurator.stillExts.contains($0.ext) && classifier.classify($0).category == .photo }
        let raws = live.filter { PhotoCurator.rawExts.contains($0.ext) }

        // features for everything we look at, in parallel
        let targets = photos + raws
        var feats: [String: PhotoFeatures] = [:]
        let lock = NSLock(); var done = 0
        DispatchQueue.concurrentPerform(iterations: targets.count) { i in
            if cancel?() == true { return }
            let e = targets[i]
            if let f = PhotoAnalyzer.analyze(root.appendingPathComponent(e.relPath), withFaces: PhotoCurator.stillExts.contains(e.ext)) {
                lock.lock(); feats[e.relPath] = f; done += 1; let d = done; lock.unlock()
                if d % 20 == 0 { progress?("تحليل الصور", d, targets.count) }
            }
        }

        // ---- per unit selection
        let byUnit = Dictionary(grouping: photos, by: { unit(of: $0.relPath) })
        for (unit, list) in byUnit.sorted(by: { $0.key < $1.key }) {
            var shots: [String: FileEntry] = [:]
            var s = CurationSummary(unit: unit, considered: list.count, kept: 0, similar: 0, lowQuality: 0, overLimit: 0)
            for e in list {
                let k = shotKey(e)
                if let cur = shots[k] {
                    let better = priority(e) > priority(cur)
                    let loser = better ? cur : e
                    result.removals.append(Removal(source: loser.relPath, reason: .similarPhoto, note: "نسخة أخرى من نفس اللقطة: \(better ? e.name : cur.name)", partner: (better ? e : cur).relPath))
                    s.similar += 1
                    if better { shots[k] = e }
                } else { shots[k] = e }
            }
            let cand = shots.values.filter { feats[$0.relPath] != nil }
            let median = cand.map { feats[$0.relPath]!.sharpness }.sorted().dropFirst(cand.count / 2).first ?? 1
            var ok: [FileEntry] = []
            for e in cand {
                let f = feats[e.relPath]!
                if f.sharpness < 0.25 * median || f.meanLuma < 35 || f.meanLuma > 225 || f.clipped > 0.35 {
                    result.removals.append(Removal(source: e.relPath, reason: .lowQualityPhoto, note: "ضبابية أو تعريض غير سليم")); s.lowQuality += 1
                } else { ok.append(e) }
            }
            func score(_ e: FileEntry) -> Double {
                let f = feats[e.relPath]!
                let sharp = min(f.sharpness / (2 * max(median, 1)), 1)
                let expo = max(0, 1 - min(abs(f.meanLuma - 125) / 125, 1) * 0.8 - f.clipped)
                return 0.40 * sharp + 0.20 * expo + 0.30 * f.composition + 0.10 * min(Double(min(f.width, f.height)) / 800, 1)
            }
            var chosen: [FileEntry] = []
            for e in ok.sorted(by: { score($0) > score($1) }) {
                if chosen.count >= profile.maxPhotosPerUnit {
                    result.removals.append(Removal(source: e.relPath, reason: .exceedsPhotoLimit, note: "فائضة عن \(profile.maxPhotosPerUnit) صورة")); s.overLimit += 1; continue
                }
                if let twin = chosen.first(where: { c in PhotoAnalyzer.sameScene(feats[c.relPath]!, feats[e.relPath]!, maxDistance: profile.similarPhotoDistance) }) {
                    result.removals.append(Removal(source: e.relPath, reason: .similarPhoto, note: "مشابهة بصرياً لـ \(twin.name)", partner: twin.relPath)); s.similar += 1; continue
                }
                chosen.append(e)
            }
            s.kept = chosen.count
            result.kept[unit] = chosen.map { $0.relPath }
            result.summaries.append(s)
        }

        // ---- RAW that has a JPEG of the same shot
        var stills: [String: [FileEntry]] = [:]
        for e in photos { stills[unit(of: e.relPath) + "|" + shotKey(e), default: []].append(e) }
        for r in raws {
            result.rawChecked += 1
            let key = unit(of: r.relPath) + "|" + shotKey(r)
            guard let js = stills[key], !js.isEmpty else { continue }
            var matched: FileEntry?; var dist: Float = 9
            if let rf = feats[r.relPath] {
                for j in js { if let jf = feats[j.relPath], let d = PhotoAnalyzer.distance(rf, jf), d < dist, PhotoAnalyzer.colorSimilarity(rf, jf) >= 0.6 { dist = d; matched = j } }
            }
            if let m = matched, dist < rawMatchDistance {
                result.rawMatched += 1
                result.removals.append(Removal(source: r.relPath, reason: .rawWithJpeg, note: "لها JPG مطابق بصرياً (مسافة \(String(format: "%.2f", dist)))", partner: m.relPath))
            } else if !profile.requireVisualMatchForRawRemoval, let m = js.first {
                result.removals.append(Removal(source: r.relPath, reason: .rawWithJpeg, note: "JPG بنفس الاسم (بلا تطابق بصري)", partner: m.relPath, enabledByDefault: false))
            }
        }
        return result
    }

    // MARK: helpers
    func unit(of path: String) -> String { profile.unitDepth >= 1 && path.split(separator: "/").count > 1 ? String(path.split(separator: "/")[0]) : "" }

    /// "الطائف - المبادرة - DSC0001 (2)" → "dsc0001": the camera number identifies the shot.
    func shotKey(_ e: FileEntry) -> String {
        var s = e.stem
        if let r = s.range(of: " - ", options: .backwards) { s = String(s[r.upperBound...]) }
        s = s.replacingOccurrences(of: "\\s*\\(\\d+\\)$", with: "", options: .regularExpression)
        return s.lowerNFC
    }
    func priority(_ e: FileEntry) -> (Int, Date) { (e.relPath.contains("بعد التعديل") || e.relPath.lowercased().contains("edited") ? 1 : 0, e.modified) }
}

func > (a: (Int, Date), b: (Int, Date)) -> Bool { a.0 != b.0 ? a.0 > b.0 : a.1 > b.1 }
