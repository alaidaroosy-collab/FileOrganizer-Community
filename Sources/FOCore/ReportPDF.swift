import Foundation
import AppKit
import CoreGraphics

public struct ReportCard {
    public var left: URL?
    public var right: URL?
    public var leftName: String
    public var rightName: String
    public var leftPath: String
    public var rightPath: String
    public var leftTag: String
    public var rightTag: String
    public var note: String
}

/// Finds where a file lives *now*: original place, its planned/applied destination, or the review folder.
public struct LocationResolver {
    let root: URL, review: URL
    let moves: [String: (URL)]   // lowerNFC(source) -> destination URL
    public init(root: URL, review: URL, plan: Plan) {
        self.root = root; self.review = review
        var m: [String: URL] = [:]
        for op in plan.operations where op.kind != .trash {
            m[op.source.lowerNFC] = op.kind == .quarantine ? review.appendingPathComponent(op.destination) : root.appendingPathComponent(op.destination)
        }
        self.moves = m
    }
    public func url(for rel: String) -> URL? {
        let fm = FileManager.default
        let a = root.appendingPathComponent(rel)
        if fm.fileExists(atPath: a.path) { return a }
        if let b = moves[rel.lowerNFC], fm.fileExists(atPath: b.path) { return b }
        return nil
    }
}

public struct ReportInput {
    public var title: String
    public var root: URL
    public var review: URL
    public var plan: Plan
    public var verification: VerificationReport?
    public var applied: Bool
    public var space: SpaceReport?
    public init(title: String, root: URL, review: URL, plan: Plan, verification: VerificationReport? = nil, applied: Bool = false, space: SpaceReport? = nil) {
        self.title = title; self.root = root; self.review = review; self.plan = plan; self.verification = verification; self.applied = applied; self.space = space
    }
}

open class ReportPDF {
    let input: ReportInput
    let resolver: LocationResolver
    var ctx: CGContext!
    var page = 0
    var y: CGFloat = 0
    let W: CGFloat = 595, H: CGFloat = 842, M: CGFloat = 32
    public var progress: ((String, Int, Int) -> Void)?
    public var maxCardsPerSection = 400

    public init(input: ReportInput) {
        self.input = input
        self.resolver = LocationResolver(root: input.root, review: input.review, plan: input.plan)
    }

    // MARK: entry point

    open func write(to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: W, height: H)
        let meta = [kCGPDFContextTitle: input.title, kCGPDFContextCreator: "FileOrganizer"] as CFDictionary
        guard let consumer = CGDataConsumer(url: url as CFURL), let c = CGContext(consumer: consumer, mediaBox: &box, meta) else {
            throw NSError(domain: "Report", code: 1, userInfo: [NSLocalizedDescriptionKey: "تعذّر إنشاء ملف PDF"])
        }
        ctx = c
        let ops = input.plan.operations.filter { $0.enabled }
        newPage()
        cover(ops)
        let dups = ops.filter { $0.reason == .exactDuplicate }
        section("الملفات المكررة تماماً (SHA-256)", "أيمن: المُحتفَظ به · أيسر: المنقول للمراجعة", cards(for: dups, keepTag: "يُحتفظ به", moveTag: "للمراجعة"))
        let photos = ops.filter { [.similarPhoto, .lowQualityPhoto, .exceedsPhotoLimit].contains($0.reason) }
        section("صور متشابهة أو ضعيفة أو فائضة", "الأيمن: الصورة المعتمدة (إن وُجدت) · الأيسر: المنقولة للمراجعة", cards(for: photos, keepTag: "معتمدة", moveTag: "للمراجعة"))
        let raws = ops.filter { $0.reason == .rawWithJpeg }
        section("ملفات RAW لها JPG مطابق", "الأيمن: JPG المتبقي · الأيسر: RAW المنقول", cards(for: raws, keepTag: "JPG المتبقي", moveTag: "RAW"))
        if let v = input.verification { verification(v) }
        endPage()
        ctx.closePDF()
    }

    // MARK: pages

    func newPage() {
        if page > 0 { endPage() }
        page += 1
        ctx.beginPDFPage(nil)
        y = H - M
    }
    public static let developerLine = "Developer / YAHYA ALAIDAROUS"
    public static let developerEmail = "github.com/alaidaroosy-collab/FileOrganizer-Community"

    /// Footer on every page: yellow rule, developer credit + email, page number.
    func endPage() {
        ctx.setFillColor(NSColor(srgbRed: 0.98, green: 0.70, blue: 0.05, alpha: 1).cgColor)
        ctx.fill(CGRect(x: M, y: 30, width: W - 2 * M, height: 1.2))
        gfx {
            text(ReportPDF.developerLine + "  ·  " + ReportPDF.developerEmail, CGRect(x: M, y: 14, width: W - 2 * M, height: 12), size: 7.5, color: .darkGray, align: .left)
            text("FileOrganizer (FO)", CGRect(x: M, y: 14, width: W - 2 * M, height: 12), size: 7.5, bold: true, color: .darkGray, align: .center)
            text("صفحة \(page)", CGRect(x: M, y: 14, width: W - 2 * M, height: 12), size: 7.5, color: .gray, align: .right)
        }
        ctx.endPDFPage()
    }
    func ensure(_ h: CGFloat) { if y - h < M + 22 { newPage() } }

    func gfx(_ body: () -> Void) {
        let g = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = g
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    @discardableResult
    func text(_ s: String, _ rect: CGRect, size: CGFloat = 10, bold: Bool = false, color: NSColor = .black, align: NSTextAlignment = .right) -> CGFloat {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.baseWritingDirection = .rightToLeft
        p.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size),
            .foregroundColor: color, .paragraphStyle: p,
        ]
        let a = NSAttributedString(string: s, attributes: attrs)
        a.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        return a.boundingRect(with: CGSize(width: rect.width, height: 10000), options: [.usesLineFragmentOrigin]).height
    }

    func heading(_ s: String, sub: String? = nil) {
        ensure(46)
        gfx {
            text(s, CGRect(x: M, y: y - 20, width: W - 2 * M, height: 20), size: 15, bold: true)
            if let sub = sub { text(sub, CGRect(x: M, y: y - 36, width: W - 2 * M, height: 14), size: 9, color: .darkGray) }
        }
        ctx.setStrokeColor(NSColor.lightGray.cgColor); ctx.setLineWidth(0.6)
        ctx.move(to: CGPoint(x: M, y: y - (sub == nil ? 24 : 40))); ctx.addLine(to: CGPoint(x: W - M, y: y - (sub == nil ? 24 : 40))); ctx.strokePath()
        y -= sub == nil ? 32 : 48
    }

    func cover(_ ops: [FileOperation]) {
        gfx {
            text(input.title, CGRect(x: M, y: y - 34, width: W - 2 * M, height: 34), size: 24, bold: true)
            text(input.applied ? "تقرير ما بعد التنفيذ" : "تقرير معاينة قبل التنفيذ (لم يُغيَّر أي ملف)", CGRect(x: M, y: y - 56, width: W - 2 * M, height: 16), size: 11, color: .darkGray)
            text(DateFormatter.localizedString(from: Date(), dateStyle: .long, timeStyle: .short), CGRect(x: M, y: y - 74, width: W - 2 * M, height: 14), size: 9, color: .gray)
            text("المجلد: \(input.root.path)", CGRect(x: M, y: y - 90, width: W - 2 * M, height: 14), size: 8, color: .gray)
        }
        y -= 110
        var rows: [(String, Int, Int64)] = []
        let names: [(OperationReason, String)] = [
            (.sortIntoCategory, "نقل إلى مجلد الفئة"), (.rename, "نقل مع إعادة تسمية"), (.nameCollision, "تعارض اسم (لاحقة)"),
            (.exactDuplicate, "مكرر تماماً"), (.similarPhoto, "صورة متشابهة"), (.lowQualityPhoto, "صورة ضعيفة الجودة"), (.exceedsPhotoLimit, "صورة فائضة عن الحد"),
            (.rawWithJpeg, "RAW لها JPG"), (.olderProjectVersion, "نسخة مشروع أقدم"), (.corruptProject, "مشروع تالف"), (.cacheFile, "كاش/مؤقت"), (.olderRender, "مُرندَر أقدم"),
        ]
        for (r, n) in names {
            let l = ops.filter { $0.reason == r }
            if !l.isEmpty { rows.append((n, l.count, l.reduce(0) { $0 + $1.size })) }
        }
        heading("الملخص")
        for r in rows {
            ensure(18)
            gfx {
                text(r.0, CGRect(x: W / 2, y: y - 14, width: W / 2 - M, height: 14), size: 10)
                text("\(r.1) ملف", CGRect(x: M + 90, y: y - 14, width: 100, height: 14), size: 10, bold: true, align: .left)
                text(ByteCountFormatter.string(fromByteCount: r.2, countStyle: .file), CGRect(x: M, y: y - 14, width: 90, height: 14), size: 9, color: .darkGray, align: .left)
            }
            y -= 17
        }
        y -= 6
        spaceBlock(ops)
    }

    // MARK: cards

    func cards(for ops: [FileOperation], keepTag: String, moveTag: String) -> [ReportCard] {
        ops.prefix(maxCardsPerSection).map { op in
            let moved = op.kind == .quarantine ? input.review.appendingPathComponent(op.destination) : resolver.url(for: op.source)
            let moved2 = FileManager.default.fileExists(atPath: moved?.path ?? "") ? moved : resolver.url(for: op.source)
            let keep = op.partner.flatMap { resolver.url(for: $0) }
            return ReportCard(left: keep, right: moved2,
                              leftName: keep?.lastPathComponent ?? "—", rightName: (op.source as NSString).lastPathComponent,
                              leftPath: op.partner ?? "—", rightPath: op.source, leftTag: keepTag, rightTag: moveTag, note: op.note)
        }
    }

    func section(_ title: String, _ sub: String, _ cs: [ReportCard]) {
        guard !cs.isEmpty else { return }
        newPage()
        heading("\(title) (\(cs.count))", sub: sub)
        for (i, c) in cs.enumerated() {
            let h: CGFloat = 232
            ensure(h)
            card(c, top: y, height: h, index: i + 1)
            y -= h + 6
            if i % 10 == 0 { progress?(title, i, cs.count) }
        }
    }

    /// The 6-cell grid: [image][image] / [name][name] / [path][path]
    func card(_ c: ReportCard, top: CGFloat, height: CGFloat, index: Int) {
        let cw = (W - 2 * M - 6) / 2
        let imgH: CGFloat = 130, nameH: CGFloat = 34, pathH: CGFloat = 50
        // right column is displayed first (RTL): keep on the right, moved on the left
        let cells: [(CGFloat, URL?, String, String, String)] = [
            (M + cw + 6, c.left, c.leftName, c.leftPath, c.leftTag),
            (M, c.right, c.rightName, c.rightPath, c.rightTag),
        ]
        ctx.setStrokeColor(NSColor.separatorColor.cgColor); ctx.setLineWidth(0.5)
        for (x, url, name, path, tag) in cells {
            let imgRect = CGRect(x: x, y: top - 14 - imgH, width: cw, height: imgH)
            let nameRect = CGRect(x: x, y: imgRect.minY - nameH, width: cw, height: nameH)
            let pathRect = CGRect(x: x, y: nameRect.minY - pathH, width: cw, height: pathH)
            ctx.setStrokeColor(NSColor(calibratedWhite: 0.72, alpha: 1).cgColor); ctx.setLineWidth(0.5)
            for r in [imgRect, nameRect, pathRect] { ctx.stroke(r) }
            if let u = url, let img = Thumbnailer.shared.image(for: u, maxSide: 360) {
                let s = min(imgRect.width / CGFloat(img.width), imgRect.height / CGFloat(img.height))
                let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
                ctx.draw(img, in: CGRect(x: imgRect.midX - w / 2, y: imgRect.midY - h / 2, width: w, height: h))
            } else {
                gfx { text("لا معاينة", imgRect.insetBy(dx: 4, dy: imgRect.height / 2 - 6), size: 9, color: .gray, align: .center) }
            }
            gfx {
                text(name, nameRect.insetBy(dx: 4, dy: 3), size: 8.5, bold: true)
                text(path, pathRect.insetBy(dx: 4, dy: 3), size: 7, color: .darkGray)
                text(tag, CGRect(x: x + 4, y: imgRect.maxY + 1, width: cw - 8, height: 12), size: 8, bold: true, color: NSColor(calibratedRed: 0.1, green: 0.4, blue: 0.7, alpha: 1))
            }
        }
        gfx { text("\(index). \(c.note)", CGRect(x: M, y: top - 12, width: W - 2 * M, height: 11), size: 7.5, color: .gray, align: .left) }
    }

    // MARK: tables

    func table(_ title: String, _ ops: [FileOperation]) {
        guard !ops.isEmpty else { return }
        newPage()
        heading("\(title) (\(ops.count))")
        for op in ops {
            let name = (op.source as NSString).lastPathComponent
            ensure(28)
            gfx {
                text(name, CGRect(x: M, y: y - 12, width: W - 2 * M, height: 12), size: 8.5, bold: true)
                text(op.source + (op.note.isEmpty ? "" : "  —  " + op.note), CGRect(x: M, y: y - 24, width: W - 2 * M, height: 12), size: 7, color: .darkGray)
            }
            y -= 27
        }
    }

    func list(_ title: String, _ items: [String]) {
        newPage(); heading(title)
        for s in items.prefix(300) { ensure(14); gfx { text(s, CGRect(x: M, y: y - 12, width: W - 2 * M, height: 12), size: 8) }; y -= 13 }
    }

    /// Space: what this run frees at once, what only moves, and (after the run) the measured difference on the disk.
    func spaceBlock(_ ops: [FileOperation]) {
        heading("المساحة")
        func line(_ t: String, _ v: String, bold: Bool = false, color: NSColor = .black) {
            ensure(20)
            gfx {
                text(t, CGRect(x: W / 2 - 60, y: y - 16, width: W / 2 - M + 60, height: 16), size: 11.5, bold: bold, color: color)
                text(v, CGRect(x: M, y: y - 16, width: W / 2 - M - 70, height: 16), size: 11.5, bold: true, color: color, align: .left)
            }
            y -= 20
        }
        if let sp = input.space {
            line("القرص «\(sp.volumeName)» — المساحة الحرة قبل", SpaceReport.bytes(sp.freeBefore))
            line("المساحة الحرة بعد", SpaceReport.bytes(sp.freeAfter))
            line("الفرق المقيس على القرص", (sp.measuredGain >= 0 ? "+" : "−") + SpaceReport.bytes(abs(sp.measuredGain)), bold: true, color: sp.measuredGain > 0 ? NSColor(srgbRed: 0.1, green: 0.5, blue: 0.25, alpha: 1) : .black)
            if sp.deletedBytes > 0 { line("حُذف نهائياً (تحرّرت مساحته)", SpaceReport.bytes(sp.deletedBytes)) }
            if sp.trashedBytes > 0 { line("في سلة المحذوفات (يتحرر عند إفراغها)", SpaceReport.bytes(sp.trashedBytes)) }
            if sp.reviewBytes > 0 { line("في مجلد المراجعة (يتحرر عند حذفه من هناك)", SpaceReport.bytes(sp.reviewBytes)) }
        } else {
            func sum(_ k: OperationKind) -> Int64 { ops.filter { $0.kind == k }.reduce(0) { $0 + $1.size } }
            if sum(.delete) > 0 { line("سيُحذف نهائياً (يتحرر فوراً)", SpaceReport.bytes(sum(.delete)), bold: true, color: NSColor(srgbRed: 0.7, green: 0.15, blue: 0.1, alpha: 1)) }
            if sum(.trash) > 0 { line("سيُنقل إلى السلة", SpaceReport.bytes(sum(.trash))) }
            if sum(.quarantine) > 0 { line("سيُنقل إلى المراجعة (لا يتحرر حتى تحذفه)", SpaceReport.bytes(sum(.quarantine))) }
        }
        y -= 6
    }

    func verification(_ v: VerificationReport) {
        newPage(); heading("التدقيق بعد التنفيذ")
        let lines = [v.ok ? "النتيجة: سليم — لم يُفقد أي ملف" : "النتيجة: توجد ملاحظات تحتاج مراجعة",
                     "عدد الملفات قبل: \(v.before.files) — بعد: \(v.after.files)"] + v.problems.prefix(12)
        for l in lines { ensure(18); gfx { text(l, CGRect(x: M, y: y - 16, width: W - 2 * M, height: 16), size: 11.5, color: l.hasPrefix("النتيجة: توجد") ? .red : .black) }; y -= 20 }
    }
}
