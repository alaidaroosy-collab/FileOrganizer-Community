import XCTest
@testable import FOCore

final class ConsolidationTests: XCTestCase {
    var tmp: URL!, proj: URL!, outside: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent("fo-cons-\(UUID().uuidString)")
        proj = tmp.appendingPathComponent("مشروع إعلان")
        outside = tmp.appendingPathComponent("Downloads")
        try fm.createDirectory(at: proj, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: tmp) }

    func file(_ u: URL, _ bytes: Int = 2000, seed: UInt8 = 1) throws {
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(($0 * 31 + Int(seed)) & 0xff) }).write(to: u)
    }
    func png(_ u: URL, alpha: Bool, colors: Int) throws {
        let w = 80, h = 60
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if !alpha { ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
        for i in 0..<colors { ctx.setFillColor(CGColor(red: CGFloat(i % 16) / 15, green: CGFloat((i / 16) % 16) / 15, blue: CGFloat((i * 5 / 3) % 16) / 15, alpha: 1)); ctx.fill(CGRect(x: 10 + (i % 60), y: 10 + (i / 60) % 40, width: 1, height: 1)) }
        let d = CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, ctx.makeImage()!, nil); CGImageDestinationFinalize(d)
    }
    func mtimeMicros(_ u: URL) -> Int64 { Int64(((try? fm.attributesOfItem(atPath: u.path)[.modificationDate] as? Date)!.timeIntervalSince1970 * 1_000_000).rounded()) }

    /// Minimal but structurally faithful Premiere project: Media ← MediaSource ← Clip ← SubClip ← ClipTrackItem.
    func makeProject(at u: URL, media: [(URL, Bool)], relBase: URL) throws {
        var objs = ""; var id = 100; var items = ""
        for (i, (m, used)) in media.enumerated() {
            let uid = "0000000\(i)-aaaa-bbbb-cccc-00000000000\(i)"
            let rel = PremiereRelinker.relativePath(from: relBase.path, to: m.path)
            let mt = fm.fileExists(atPath: m.path) ? mtimeMicros(m) : 0
            objs += """
            \t<Media ObjectUID="\(uid)" ClassID="7a5c103e" Version="30">
            \t\t<RelativePath>\(PremiereRelinker.escape(rel))</RelativePath>
            \t\t<CCFileModTime>\(mt)</CCFileModTime>
            \t\t<ActualMediaFilePath>\(PremiereRelinker.escape(m.path))</ActualMediaFilePath>
            \t\t<FilePath>\(PremiereRelinker.escape(m.path))</FilePath>
            \t\t<Title>\(m.lastPathComponent)</Title>
            \t</Media>
            \t<VideoMediaSource ObjectID="\(id)"><MediaSource><Media ObjectURef="\(uid)"/></MediaSource></VideoMediaSource>
            \t<VideoClip ObjectID="\(id + 1)"><Clip><Source ObjectRef="\(id)"/></Clip></VideoClip>
            \t<MasterClip ObjectUID="m\(i)"><Clips><Clip ObjectRef="\(id + 1)"/></Clips></MasterClip>
            \t<ClipProjectItem ObjectUID="p\(i)"><MasterClip ObjectURef="m\(i)"/></ClipProjectItem>

            """
            if used {
                objs += "\t<SubClip ObjectID=\"\(id + 2)\"><Clip ObjectRef=\"\(id + 1)\"/><MasterClip ObjectURef=\"m\(i)\"/></SubClip>\n"
                objs += "\t<VideoClipTrackItem ObjectID=\"\(id + 3)\"><ClipTrackItem><SubClip ObjectRef=\"\(id + 2)\"/></ClipTrackItem></VideoClipTrackItem>\n"
                items += "<TrackItem ObjectRef=\"\(id + 3)\"/>"
            }
            id += 10
        }
        objs += "\t<VideoClipTrack ObjectID=\"9000\"><Items>\(items)</Items></VideoClipTrack>\n\t<Sequence ObjectUID=\"seq1\"><Track ObjectRef=\"9000\"/></Sequence>\n"
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" ?>\n<PremiereData Version=\"3\">\n\t<Project ObjectRef=\"1\"/>\n\t<Project ObjectID=\"1\" ClassID=\"x\" Version=\"45\"><RootProjectItem ObjectURef=\"root\"/></Project>\n" + objs + "</PremiereData>\n"
        try PremiereProject.writeXML(Data(xml.utf8), to: u)
    }

    func testGzipRoundTripIsReadableByGzipTool() throws {
        let u = tmp.appendingPathComponent("a.prproj")
        let text = String(repeating: "<x>مرحبا</x>\n", count: 20000)
        try PremiereProject.writeXML(Data(text.utf8), to: u)
        XCTAssertEqual(String(data: try PremiereProject.readXML(u), encoding: .utf8), text)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip"); p.arguments = ["-t", u.path]
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "system gzip accepts our output")
    }

    func testFullConsolidationRelinksAndUndoRestores() throws {
        // messy folder
        let used1 = proj.appendingPathComponent("C0001.MP4"), used2 = proj.appendingPathComponent("خام/يوم 2/C0002.MP4")
        let unused = proj.appendingPathComponent("خام/C0003.MP4"), notImported = proj.appendingPathComponent("C0004.MP4")
        let render = proj.appendingPathComponent("الإعلان النهائي.mp4")
        let music = proj.appendingPathComponent("music.wav")
        let logo = proj.appendingPathComponent("logo شعار.png"), photo = proj.appendingPathComponent("frame.png")
        let external = outside.appendingPathComponent("stock clip.mov")
        try file(used1, seed: 1); try file(used2, seed: 2); try file(unused, seed: 3); try file(notImported, seed: 4)
        try file(render, seed: 5); try file(music, seed: 6); try file(external, 5000, seed: 7)
        try file(proj.appendingPathComponent("C0001M01.XML"), 300, seed: 8)
        try png(logo, alpha: true, colors: 5); try png(photo, alpha: false, colors: 300)
        try fm.createDirectory(at: proj.appendingPathComponent("مجلد قديم فارغ/فرعي"), withIntermediateDirectories: true)
        // a file the project lost: referenced at an old path, now renamed inside the folder
        let renamed = proj.appendingPathComponent("قديم/الطائف - مبادرة - C0009.MP4")
        try file(renamed, seed: 9)
        let lostRef = URL(fileURLWithPath: "/Volumes/قرص قديم/C0009.MP4")
        let project = proj.appendingPathComponent("الإعلان.prproj")
        try makeProject(at: project, media: [(used1, true), (used2, true), (unused, false), (external, true), (music, true), (logo, true), (photo, false)], relBase: proj)
        // patch the lost reference in with the renamed file's mtime so the locator can match it
        var xml = String(data: try PremiereProject.readXML(project), encoding: .utf8)!
        xml = xml.replacingOccurrences(of: "</PremiereData>", with: """
        \t<Media ObjectUID="lost-0000-0000-0000-000000000009"><RelativePath>x</RelativePath><CCFileModTime>\(mtimeMicros(renamed))</CCFileModTime><ActualMediaFilePath>\(lostRef.path)</ActualMediaFilePath><FilePath>\(lostRef.path)</FilePath></Media>
        </PremiereData>
        """)
        try PremiereProject.writeXML(Data(xml.utf8), to: project)
        let snapshot = try tree()

        let plan = try Consolidator(folder: proj, profile: Profile()).plan()
        func dest(_ u: URL) -> String? { plan.items.first { $0.source == u.standardizedFileURL.path }?.destination.replacingOccurrences(of: proj.path + "/", with: "") }
        XCTAssertEqual(dest(used1), "01 - فيديو/01 - مستخدمة/خام - C/C0001.MP4")
        XCTAssertEqual(dest(used2), "01 - فيديو/01 - مستخدمة/خام - C/يوم 2/C0002.MP4".nfc, "camera group on top, nested day folder kept, the meaningless «خام» wrapper dropped")
        XCTAssertEqual(dest(unused), "01 - فيديو/02 - غير مستخدمة/خام - C/C0003.MP4".nfc)
        XCTAssertEqual(dest(notImported), "01 - فيديو/02 - غير مستخدمة/خام - C/C0004.MP4")
        XCTAssertEqual(dest(render), "05 - الرندر/الإعلان النهائي.mp4".nfc)
        XCTAssertEqual(dest(music), "03 - صوت/music.wav")
        XCTAssertEqual(dest(logo), "02 - صور/01 - شعارات/logo شعار.png".nfc)
        XCTAssertEqual(dest(photo), "02 - صور/02 - صور كاملة/frame.png".nfc)
        XCTAssertEqual(dest(project), "04 - مشروع/الإعلان.prproj".nfc)
        XCTAssertEqual(plan.items.first { $0.source == external.path }?.action, .copy, "outside files are copied, never moved")
        XCTAssertEqual(dest(renamed), "01 - فيديو/02 - غير مستخدمة/خام - C/قديم/الطائف - مبادرة - C0009.MP4".nfc, "lost file found by name + mtime; an already-renamed file still groups by its camera")
        XCTAssertTrue(plan.missing.isEmpty, "\(plan.missing)")

        let ex = ConsolidationExecutor(plan: plan)
        XCTAssertEqual(ex.preflight(), [])
        let r = try ex.apply()
        XCTAssertTrue(r.ok, "\(r.problems)")
        XCTAssertTrue(fm.fileExists(atPath: external.path), "original outside file untouched")

        // the rewritten project points at files that exist, relative paths too
        let newProj = proj.appendingPathComponent("04 - مشروع/الإعلان.prproj")
        let info = try PremiereProject.analyze(url: newProj)
        XCTAssertEqual(info.media.count, 8)
        XCTAssertEqual(info.media.filter { $0.usedOnTimeline }.count, 5, "timeline untouched")
        for m in info.media {
            XCTAssertTrue(fm.fileExists(atPath: m.path!), "offline after relink: \(m.path!)")
            XCTAssertTrue(m.path!.hasPrefix(proj.path), "everything lives inside the project folder: \(m.path!)")
            if let rel = m.relativePath, rel != "x" {
                let abs = URL(fileURLWithPath: rel, relativeTo: newProj.deletingLastPathComponent()).standardizedFileURL.path
                XCTAssertEqual(abs, m.path!, "relative path consistent")
            }
        }
        XCTAssertTrue(fm.fileExists(atPath: proj.appendingPathComponent("01 - فيديو/01 - مستخدمة/خام - C/C0001M01.XML").path), "sidecar follows its clip")
        XCTAssertFalse(fm.fileExists(atPath: proj.appendingPathComponent("مجلد قديم فارغ").path), "empty leftovers removed")
        XCTAssertFalse(fm.fileExists(atPath: proj.appendingPathComponent("خام").path), "emptied folders removed")
        XCTAssertTrue(fm.fileExists(atPath: proj.appendingPathComponent("03 - صوت").path))

        // running again is a no-op
        let again = try Consolidator(folder: proj, profile: Profile()).plan()
        XCTAssertEqual(again.items.count, 0, "\(again.items.map { $0.source })")

        // undo restores the exact original tree and the original project bytes
        let u = ConsolidationExecutor.undo(journalDir: r.journalDir!)
        XCTAssertTrue(u.problems.isEmpty, "\(u.problems)")
        XCTAssertEqual(try tree(), snapshot)
        XCTAssertTrue(fm.fileExists(atPath: proj.appendingPathComponent("مجلد قديم فارغ/فرعي").path), "undo recreates removed empty folders")
        XCTAssertFalse(fm.fileExists(atPath: proj.appendingPathComponent("05 - الرندر").path), "undo removes the folders it created")
    }

    func testConsolidationFollowsCustomStructure() throws {
        let clip = proj.appendingPathComponent("C0001.MP4"), raw = proj.appendingPathComponent("C0002.MP4")
        try file(clip, seed: 1); try file(raw, seed: 2)
        let project = proj.appendingPathComponent("p.prproj")
        try makeProject(at: project, media: [(clip, true), (raw, false)], relBase: proj)
        var prof = Profile(); prof.structure = StructureTemplate.suggestions[2]   // montage template
        let plan = try Consolidator(folder: proj, profile: prof).plan()
        func dest(_ u: URL) -> String? { plan.items.first { $0.source == u.path }?.destination.replacingOccurrences(of: proj.path + "/", with: "") }
        XCTAssertEqual(dest(clip), "02 - مستخدم في المونتاج/خام - C/C0001.MP4")
        XCTAssertEqual(dest(raw), "01 - خام/خام - C/C0002.MP4")
        XCTAssertEqual(dest(project), "05 - مشروع/p.prproj")
        let r = try ConsolidationExecutor(plan: plan).apply()
        XCTAssertTrue(r.ok, "\(r.problems)")
        let info = try PremiereProject.analyze(url: proj.appendingPathComponent("05 - مشروع/p.prproj"))
        XCTAssertTrue(info.media.allSatisfy { fm.fileExists(atPath: $0.path!) })
    }

    func testCameraKeys() {
        XCTAssertEqual(CameraGroup.key(stem: "C0816"), "C"); XCTAssertEqual(CameraGroup.key(stem: "life2-0292"), "life2")
        XCTAssertEqual(CameraGroup.key(stem: "zve20265"), "zve"); XCTAssertEqual(CameraGroup.key(stem: "DJI_0012"), "DJI")
        XCTAssertEqual(CameraGroup.key(stem: "V3_20250315_0001"), "V3"); XCTAssertEqual(CameraGroup.key(stem: "C0001M01"), "C", "sidecar follows its clip")
        XCTAssertEqual(CameraGroup.key(stem: "CLIP_Sub_22"), "CLIP"); XCTAssertEqual(CameraGroup.key(stem: "C0001 (2)"), "C")
        XCTAssertNil(CameraGroup.key(stem: "برومو نهائي")); XCTAssertNil(CameraGroup.key(stem: "final"))
        XCTAssertTrue(RawWrapper.matches("01 - الخام")); XCTAssertTrue(RawWrapper.matches("Footage")); XCTAssertFalse(RawWrapper.matches("day 1"))
    }

    func testUnusedFootageOptionsTagRenameAndUndo() throws {
        let used = proj.appendingPathComponent("خام/C0001.MP4"), cam2 = proj.appendingPathComponent("خام/life2-0292.MP4")
        let unused = proj.appendingPathComponent("خام/يوم 2/C0003.MP4"), imported = proj.appendingPathComponent("C0004.MP4")
        try file(used, seed: 1); try file(cam2, seed: 2); try file(unused, seed: 3); try file(imported, seed: 4)
        try file(proj.appendingPathComponent("خام/يوم 2/C0003M01.XML"), 300, seed: 5)
        let project = proj.appendingPathComponent("p.prproj")
        try makeProject(at: project, media: [(used, true), (cam2, true), (imported, false)], relBase: proj)
        let snapshot = try tree()
        var o = ConsolidationOptions(); o.separateUnusedFolder = false; o.unusedTag = .red; o.usedTag = .green; o.markUnusedInName = true
        let plan = try Consolidator(folder: proj, profile: Profile(), options: o).plan()
        func dest(_ u: URL) -> String? { plan.items.first { $0.source == u.path }?.destination.replacingOccurrences(of: proj.path + "/", with: "") }
        XCTAssertEqual(dest(used), "01 - فيديو/01 - مستخدمة/خام - C/C0001.MP4")
        XCTAssertEqual(dest(cam2), "01 - فيديو/01 - مستخدمة/خام - life2/life2-0292.MP4", "another camera → its own folder")
        XCTAssertEqual(dest(unused), "01 - فيديو/01 - مستخدمة/خام - C/يوم 2/C0003 - غير مستخدم.MP4".nfc, "same folder, marked in the name, sub-folder kept")
        XCTAssertEqual(dest(imported), "01 - فيديو/01 - مستخدمة/خام - C/C0004 - غير مستخدم.MP4", "imported but not on the timeline = unused")
        XCTAssertEqual(plan.items.first { $0.source.hasSuffix("C0003M01.XML") }?.destination.replacingOccurrences(of: proj.path + "/", with: ""),
                       "01 - فيديو/01 - مستخدمة/خام - C/يوم 2/C0003M01.XML".nfc, "sidecar follows its clip")
        let r = try ConsolidationExecutor(plan: plan).apply()
        XCTAssertTrue(r.ok, "\(r.problems)")
        let newUsed = proj.appendingPathComponent(dest(used)!), newUnused = proj.appendingPathComponent(dest(unused)!)
        XCTAssertTrue(FinderTags.names(newUsed.path).contains("Green")); XCTAssertTrue(FinderTags.names(newUnused.path).contains("Red"))
        let info = try PremiereProject.analyze(url: proj.appendingPathComponent("04 - مشروع/p.prproj"))
        XCTAssertTrue(info.media.allSatisfy { fm.fileExists(atPath: $0.path!) }, "renamed 'imported' clip is relinked in the project")
        XCTAssertEqual(info.media.filter { $0.usedOnTimeline }.count, 2, "timeline untouched")
        // second run changes nothing
        let again = try Consolidator(folder: proj, profile: Profile(), options: o).plan()
        XCTAssertEqual(again.items.count, 0, "\(again.items.map { $0.source + " -> " + $0.destination })")
        // undo: names, places and tags all back
        let u = ConsolidationExecutor.undo(journalDir: r.journalDir!)
        XCTAssertTrue(u.problems.isEmpty, "\(u.problems)")
        XCTAssertEqual(try tree(), snapshot)
        XCTAssertEqual(FinderTags.names(used.path), [], "tag removed by undo")
    }

    func testIndependentProjectIsNotAbsorbedAndItsProjectFollowsSharedFiles() throws {
        let shared = proj.appendingPathComponent("خام/C0001.MP4"), own = proj.appendingPathComponent("خام/C0002.MP4")
        let unitClip = proj.appendingPathComponent("القهوة/خام/C0900.MP4")
        try file(shared, seed: 1); try file(own, seed: 2); try file(unitClip, seed: 9)
        try fm.createDirectory(at: proj.appendingPathComponent("مشروع"), withIntermediateDirectories: true)
        try fm.createDirectory(at: proj.appendingPathComponent("القهوة/مشروع"), withIntermediateDirectories: true)
        try makeProject(at: proj.appendingPathComponent("مشروع/main.prproj"), media: [(shared, true), (own, true)], relBase: proj.appendingPathComponent("مشروع"))
        let unitProj = proj.appendingPathComponent("القهوة/مشروع/coffee.prproj")
        try makeProject(at: unitProj, media: [(unitClip, true), (shared, true)], relBase: unitProj.deletingLastPathComponent())   // the coffee job also uses a shared clip
        let units = ProjectUnits.detect(in: proj, structureNames: StructureTemplate.standard.allNames)
        XCTAssertEqual(units.map { $0.lastPathComponent }, ["القهوة"], "category folders (خام/مشروع) are not projects")

        var o = ConsolidationOptions(); o.excludedSubfolders = units.map { $0.path }; o.relatedRoots = [proj.path]
        let plan = try Consolidator(folder: proj, profile: Profile(), options: o).plan()
        XCTAssertFalse(plan.items.contains { $0.source.contains("/القهوة/") }, "the other job's files are not touched | excluded=\(o.excludedSubfolders) | root=\(proj.path) | sample=\(plan.items.first { $0.source.contains("القهوة") }?.source ?? "-")")
        XCTAssertEqual(plan.projects.filter { $0.external == true }.count, 1, "the other project follows the shared file")
        XCTAssertEqual(plan.untouchedUnits?.count, 1)
        let r = try ConsolidationExecutor(plan: plan).apply()
        XCTAssertTrue(r.ok, "\(r.problems)")
        XCTAssertTrue(fm.fileExists(atPath: unitClip.path), "its own footage stays exactly where it was")
        let other = try PremiereProject.analyze(url: unitProj)
        XCTAssertTrue(other.media.allSatisfy { fm.fileExists(atPath: $0.path!) }, "the other project opens with nothing offline")
        XCTAssertTrue(other.media.contains { $0.path!.contains("01 - فيديو") }, "…and now points at the moved shared clip")
        XCTAssertEqual(other.media.filter { $0.usedOnTimeline }.count, 2)
    }

    func testPermanentDeleteRemovesForRealAndCannotBeUndone() throws {
        let root = tmp.appendingPathComponent("del"), a = root.appendingPathComponent("مدينة/C0001.MP4")
        try file(a, 3000, seed: 1); try file(root.appendingPathComponent("مدينة/C0001 copy.MP4"), 3000, seed: 1)   // identical bytes
        var prof = Profile(); prof.deletionPolicy = .delete
        let scan = Scanner.scan(root: root, profile: prof)
        let plan = Planner(root: root, reviewRoot: tmp.appendingPathComponent("rv"), profile: prof)
            .build(PlannerInput(entries: scan.entries, duplicates: DuplicateFinder.find(root: root, entries: scan.entries)))
        let del = plan.operations.filter { $0.kind == .delete }
        XCTAssertEqual(del.count, 1); XCTAssertEqual(del[0].reason, .exactDuplicate)
        let ex = Executor(root: root, reviewRoot: tmp.appendingPathComponent("rv"))
        XCTAssertEqual(ex.preflight(plan: plan), [])
        let res = try ex.apply(plan: plan, store: ProjectStore(root: root))
        XCTAssertTrue(res.failed.isEmpty); XCTAssertTrue(res.verification!.ok, "\(res.verification!.problems)")
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent(del[0].source).path))
        XCTAssertFalse(fm.fileExists(atPath: tmp.appendingPathComponent("rv").path), "nothing is copied anywhere — that is how space is freed")
        let u = ex.undo(journalDir: res.journalDir!)
        XCTAssertTrue(u.problems.contains { $0.contains("نهائياً" ) }, "undo says honestly that a deleted file cannot come back")
    }

    func testPremiereCachePolicyAndProtectedRecordings() throws {
        let clip = proj.appendingPathComponent("C0001.MP4")
        try file(clip, seed: 1)
        try file(proj.appendingPathComponent("Adobe Premiere Pro (Beta) Audio Previews/a.cfa"), 500, seed: 2)
        try file(proj.appendingPathComponent("Adobe Premiere Pro (Beta) Video Previews/x.mov"), 800, seed: 3)
        try file(proj.appendingPathComponent("Adobe Premiere Pro (Beta) Captured and Generated/Voice 1.wav"), 900, seed: 4)   // a real voice-over
        try makeProject(at: proj.appendingPathComponent("p.prproj"), media: [(clip, true)], relBase: proj)

        var keep = ConsolidationOptions(); keep.premiereCache = .keep
        let kp = try Consolidator(folder: proj, profile: Profile(), options: keep).plan()
        XCTAssertEqual(kp.items.filter { $0.category == "ملف Premiere مؤقت" && $0.action == .move }.count, 2, "keep = moved to the temp folder, nothing removed")
        XCTAssertFalse(kp.items.contains { $0.action == .delete || $0.action == .trash })

        var del = ConsolidationOptions(); del.premiereCache = .delete
        let plan = try Consolidator(folder: proj, profile: Profile(), options: del).plan()
        XCTAssertEqual(plan.items.filter { $0.action == .delete }.count, 2, "previews & peak files are removable")
        let voice = plan.items.first { $0.source.hasSuffix("Voice 1.wav") }
        XCTAssertNotNil(voice); XCTAssertEqual(voice?.action, .move, "recordings are NEVER treated as cache")
        XCTAssertTrue(voice!.destination.contains("04 - مشروع"), "kept with the project")
        let r = try ConsolidationExecutor(plan: plan).apply()
        XCTAssertTrue(r.ok, "\(r.problems)"); XCTAssertEqual(r.removed, 2)
        XCTAssertFalse(fm.fileExists(atPath: proj.appendingPathComponent("Adobe Premiere Pro (Beta) Audio Previews").path), "emptied folder removed")
        XCTAssertTrue(fm.fileExists(atPath: proj.appendingPathComponent(voice!.destination.replacingOccurrences(of: proj.path + "/", with: "")).path))
        let u = ConsolidationExecutor.undo(journalDir: r.journalDir!)
        XCTAssertEqual(u.problems.filter { $0.contains("نهائياً") }.count, 2, "undo says honestly which files were deleted for good")
        XCTAssertTrue(fm.fileExists(atPath: clip.path), "everything else is back")
    }

    func xmlEscape(_ path: String) -> String {
        "file://localhost" + path.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "/").union(.alphanumerics).union(CharacterSet(charactersIn: "-_.~")))!
    }

    func testEditorXMLDecidesWhatIsUsed() throws {
        let a = proj.appendingPathComponent("خام/C0001.MP4"), b = proj.appendingPathComponent("خام/C0002.MP4")
        let vo = proj.appendingPathComponent("صوت/تعليق صوتي.wav"), logo = proj.appendingPathComponent("شعار.png")
        try file(a, seed: 1); try file(b, seed: 2); try file(vo, seed: 3); try png(logo, alpha: true, colors: 4)
        let phantom = proj.appendingPathComponent("خام/C0999.MP4")                       // used in the sequence but not on the disk
        try fm.createDirectory(at: proj.appendingPathComponent("مشروع"), withIntermediateDirectories: true)
        // the PROJECT says clip A is the used one …
        try makeProject(at: proj.appendingPathComponent("مشروع/p.prproj"), media: [(a, true), (b, false)], relBase: proj.appendingPathComponent("مشروع"))
        // … but the editor's XML says B, the voice-over, the logo (and a missing clip) are used
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?><xmeml version="4"><sequence><media><video><track>
        <clipitem><file id="f1"><name>C0002.MP4</name><pathurl>\(xmlEscape(b.path))</pathurl></file></clipitem>
        <clipitem><file id="f1"/></clipitem>
        <clipitem><file id="f2"><pathurl>\(xmlEscape(logo.path))</pathurl></file></clipitem>
        <clipitem><file id="f3"><pathurl>\(xmlEscape(phantom.path))</pathurl></file></clipitem>
        </track></video><audio><track><clipitem><file id="f4"><pathurl>\(xmlEscape(vo.path))</pathurl></file></clipitem></track></audio></media></sequence></xmeml>
        """
        let xmlURL = tmp.appendingPathComponent("timeline.xml"); try xml.write(to: xmlURL, atomically: true, encoding: .utf8)
        let parsed = try FCPXML.parse([xmlURL])
        XCTAssertEqual(parsed.count, 4, "the repeated <file id=f1/> is not a new file")
        XCTAssertEqual(Set(parsed.map { $0.kind }), [.video, .audio, .image])
        XCTAssertEqual(parsed.filter { !$0.exists }.map { $0.name }, ["C0999.MP4"])
        XCTAssertEqual(parsed.first { $0.name == "تعليق صوتي.wav".nfc || $0.kind == .audio }?.exists, true, "Arabic percent-encoded path decodes")
        XCTAssertThrowsError(try FCPXML.parse([try { let u = tmp.appendingPathComponent("no.xml"); try "<a/>".write(to: u, atomically: true, encoding: .utf8); return u }()]))

        var o = ConsolidationOptions(); o.timelineXMLs = [xmlURL.path]
        let plan = try Consolidator(folder: proj, profile: Profile(), options: o).plan()
        func dest(_ u: URL) -> String? { plan.items.first { $0.source == u.path }?.destination.replacingOccurrences(of: proj.path + "/", with: "") }
        XCTAssertEqual(dest(b), "01 - فيديو/01 - مستخدمة/خام - C/C0002.MP4", "used because the editor's XML says so — even though the project only imported it")
        XCTAssertEqual(dest(a), "01 - فيديو/02 - غير مستخدمة/خام - C/C0001.MP4", "on the project's timeline but NOT in the XML → unused (XML is the authority)")
        XCTAssertEqual(plan.items.first { $0.source == vo.path }?.usage, .usedOnTimeline)
        XCTAssertEqual(dest(logo), "02 - صور/01 - شعارات/شعار.png")
        XCTAssertTrue(plan.missing.contains { $0.referencedPath == phantom.path && $0.project == "XML المونتير" }, "missing used media is set aside, never guessed")
        XCTAssertTrue(plan.warnings.first?.contains("XML المونتير: 4") == true, "\(plan.warnings.first ?? "")")
    }

    func testImageClassifier() throws {
        let a = tmp.appendingPathComponent("brand.png"); try png(a, alpha: true, colors: 6)
        let b = tmp.appendingPathComponent("person cut.png"); try png(b, alpha: true, colors: 400)
        let c = tmp.appendingPathComponent("firefly_beach.png"); try png(c, alpha: false, colors: 300)
        let d = tmp.appendingPathComponent("dubai_street.png"); try png(d, alpha: false, colors: 300)
        XCTAssertEqual(ImageClassifier.classify(a).kind, .logo)
        XCTAssertEqual(ImageClassifier.classify(b).kind, .cutout)
        XCTAssertEqual(ImageClassifier.classify(c).kind, .ai)
        XCTAssertEqual(ImageClassifier.classify(d).kind, .fullFrame, "'ai' inside a word is not AI")
    }

    /// relative path → SHA-256 for every file (excluding our own journal folder).
    func tree() throws -> [String: String] {
        var out: [String: String] = [:]
        for base in [proj!, outside!] {
            let en = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey])!
            for case let u as URL in en {
                if u.lastPathComponent == ".fileorganizer" { en.skipDescendants(); continue }
                guard (try u.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true, u.lastPathComponent != ".DS_Store" else { continue }
                out[u.path.replacingOccurrences(of: tmp.path, with: "")] = try Hasher.sha256(of: u)
            }
        }
        return out
    }
}
