import Foundation
import AppKit

/// PDF for a consolidation: summary, projects, missing media, then a thumbnail grid per category
/// (image / name / destination) so every placement can be checked by eye.
public final class ConsolidationReport: ReportPDF {
    let cplan: ConsolidationPlan
    let applied: ConsolidationResult?

    public init(plan: ConsolidationPlan, applied: ConsolidationResult? = nil) {
        self.cplan = plan; self.applied = applied
        let root = URL(fileURLWithPath: plan.folder)
        super.init(input: ReportInput(title: "تقرير تجميع المشروع", root: root, review: root, plan: Plan(rootPath: plan.folder, reviewPath: plan.folder)))
    }

    public override func write(to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: W, height: H)
        guard let consumer = CGDataConsumer(url: url as CFURL), let c = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw NSError(domain: "Report", code: 1, userInfo: [NSLocalizedDescriptionKey: "تعذّر إنشاء ملف PDF"])
        }
        ctx = c
        newPage()
        let items = cplan.items.filter { $0.enabled }
        gfx {
            text("تقرير تجميع المشروع", CGRect(x: M, y: y - 34, width: W - 2 * M, height: 34), size: 24, bold: true)
            text(applied == nil ? "معاينة قبل التنفيذ (لم يتغيّر أي ملف)" : (applied!.ok ? "بعد التنفيذ — سليم" : "بعد التنفيذ — توجد ملاحظات"),
                 CGRect(x: M, y: y - 56, width: W - 2 * M, height: 16), size: 11, color: .darkGray)
            text(cplan.folder, CGRect(x: M, y: y - 74, width: W - 2 * M, height: 14), size: 8, color: .gray)
        }
        y -= 92
        heading("الملخص")
        let groups = Dictionary(grouping: items, by: { ($0.action == .copy ? "نسخ من خارج المجلد: " : "") + $0.category })
        for (k, v) in groups.sorted(by: { $0.key < $1.key }) {
            ensure(17)
            gfx {
                text(k, CGRect(x: W / 2 - 40, y: y - 14, width: W / 2 - M + 40, height: 14), size: 10)
                text("\(v.count) ملف", CGRect(x: M + 90, y: y - 14, width: 100, height: 14), size: 10, bold: true, align: .left)
                text(ByteCountFormatter.string(fromByteCount: v.reduce(0) { $0 + $1.size }, countStyle: .file), CGRect(x: M, y: y - 14, width: 90, height: 14), size: 9, color: .darkGray, align: .left)
            }
            y -= 16
        }
        y -= 8
        if let a = applied {
            y -= 6; heading("التدقيق بعد التنفيذ")
            for l in ["نقل \(a.moved) · نسخ \(a.copied) · مشاريع أعيد ربطها \(a.rewritten)", "الملفات قبل \(a.filesBefore) · بعد \(a.filesAfter)"] + a.projectChecks + a.problems {
                ensure(15); gfx { text(l, CGRect(x: M, y: y - 13, width: W - 2 * M, height: 13), size: 9) }; y -= 14
            }
        }
        y -= 4
        heading("المساحة")
        func line(_ t: String, _ v: String, bold: Bool = false) {
            ensure(20)
            gfx { text(t, CGRect(x: W / 2 - 60, y: y - 16, width: W / 2 - M + 60, height: 16), size: 11.5, bold: bold); text(v, CGRect(x: M, y: y - 16, width: W / 2 - M - 70, height: 16), size: 11.5, bold: true, align: .left) }
            y -= 20
        }
        if let sp = applied?.space {
            line("المساحة الحرة قبل", SpaceReport.bytes(sp.freeBefore)); line("المساحة الحرة بعد", SpaceReport.bytes(sp.freeAfter))
            line("الفرق المقيس على القرص", (sp.measuredGain >= 0 ? "+" : "−") + SpaceReport.bytes(abs(sp.measuredGain)), bold: true)
            if sp.deletedBytes > 0 { line("حُذف نهائياً", SpaceReport.bytes(sp.deletedBytes)) }
            if sp.trashedBytes > 0 { line("في سلة المحذوفات", SpaceReport.bytes(sp.trashedBytes)) }
            if sp.copiedBytes > 0 { line("استهلكته النسخ من خارج المجلد", SpaceReport.bytes(sp.copiedBytes)) }
        } else {
            let rem = items.filter { $0.action == .delete || $0.action == .trash }.reduce(Int64(0)) { $0 + $1.size }
            line("سيتحرر من الكاش", SpaceReport.bytes(rem)); line("سيستهلكه النسخ من الخارج", SpaceReport.bytes(cplan.copyBytes))
        }
        let order = ["فيديو مستخدم", "فيديو غير مستخدم", "رندر", "صورة"]      // photos & videos only
        for key in order {
            let list = items.filter { $0.category.hasPrefix(key) && !$0.category.contains("مرافق") }
            if !list.isEmpty { grid(title: key, list) }
        }
        endPage()
        ctx.closePDF()
    }

    /// 3 columns: [image] / [name] / [destination]
    func grid(title: String, _ list: [ConsolidationItem]) {
        newPage()
        heading("\(title) (\(list.count))", sub: "الصورة · الاسم · مكانه الجديد")
        let cols = 3, gap: CGFloat = 6
        let cw = (W - 2 * M - gap * CGFloat(cols - 1)) / CGFloat(cols)
        let imgH: CGFloat = 92, nameH: CGFloat = 26, pathH: CGFloat = 34, cardH = imgH + nameH + pathH + 8
        for (i, it) in list.prefix(maxCardsPerSection).enumerated() {
            let col = i % cols
            if col == 0 { ensure(cardH); }
            let x = W - M - CGFloat(col + 1) * cw - CGFloat(col) * gap      // right-to-left
            let top = y
            let imgRect = CGRect(x: x, y: top - imgH, width: cw, height: imgH)
            let nameRect = CGRect(x: x, y: imgRect.minY - nameH, width: cw, height: nameH)
            let pathRect = CGRect(x: x, y: nameRect.minY - pathH, width: cw, height: pathH)
            ctx.setStrokeColor(NSColor(calibratedWhite: 0.72, alpha: 1).cgColor); ctx.setLineWidth(0.5)
            for r in [imgRect, nameRect, pathRect] { ctx.stroke(r) }
            let src = URL(fileURLWithPath: FileManager.default.fileExists(atPath: it.destination) ? it.destination : it.source)
            if let img = Thumbnailer.shared.image(for: src, maxSide: 300) {
                let s = min(imgRect.width / CGFloat(img.width), imgRect.height / CGFloat(img.height))
                let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
                ctx.draw(img, in: CGRect(x: imgRect.midX - w / 2, y: imgRect.midY - h / 2, width: w, height: h))
            } else { gfx { text("لا معاينة", imgRect.insetBy(dx: 4, dy: imgRect.height / 2 - 6), size: 8, color: .gray, align: .center) } }
            gfx {
                text((it.source as NSString).lastPathComponent, nameRect.insetBy(dx: 3, dy: 2), size: 7.5, bold: true, color: it.needsAttention ? .systemOrange : .black)
                text(it.destination.replacingOccurrences(of: cplan.folder + "/", with: ""), pathRect.insetBy(dx: 3, dy: 2), size: 6.5, color: .darkGray)
            }
            if col == cols - 1 || i == min(list.count, maxCardsPerSection) - 1 { y -= cardH }
            if i % 12 == 0 { progress?(title, i, list.count) }
        }
    }
}
