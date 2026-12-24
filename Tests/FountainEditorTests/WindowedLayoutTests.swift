import AppKit
import FountainCore
@testable import FountainEditor
import Testing

/// In a real, ordered-front window: after the scroll to a page, the fragments TextKit shows cover
/// the visible rectangle and sit where a fresh layout puts them.
@MainActor @Suite struct WindowedLayoutTests {
    @Test(arguments: [0, 3, 12, 40, 100000])
    func fragmentsCoverTheVisibleRectOnEveryPageOfALongScript(catchUpSlicesBefore: Int) async throws {
        let c = makeEditor(try EditorFixtures.text("generated-120pages")) { $0.showNotes = false }
        c.planDelay = .milliseconds(10)
        let window = EditorWindow.make(controller: c, size: NSSize(width: 1100, height: 900), title: "windowed")
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        await c.waitForPlan()
        // The catch-up stopped after a given number of slices: every state it can be in when the user acts.
        c.catchUpTask?.cancel()
        c.catchUpTask = nil
        for _ in 0..<catchUpSlicesBefore where c.layoutValidOffset < c.textStorage.length { c.catchUpSlice() }
        window.displayIfNeeded()
        let fresh = makeEditor(c.text) { $0.showNotes = false }
        fresh.computePlanNow()
        fresh.layoutManager.ensureLayout(for: fresh.contentStorage.documentRange)
        var expected: [Int: Double] = [:]
        let fs = fresh.contentStorage.documentRange.location
        fresh.layoutManager.enumerateTextLayoutFragments(from: fs, options: [.ensuresLayout]) { f in
            expected[fresh.contentStorage.offset(from: fs, to: f.rangeInElement.location)] = Double(f.layoutFragmentFrame.minY)
            return true
        }
        let clip = c.scrollView.contentView
        let docStart = c.contentStorage.documentRange.location
        let m = c.metrics
        let last = c.plan.pageCount - 1
        var failures: [String] = []
        for page in [1, 70, 137, 138, 139, last] {
            let y = max(0, m.pageTop(page) - m.deskTop)
            clip.setBoundsOrigin(NSPoint(x: 0, y: y))
            c.scrollView.reflectScrolledClipView(clip)
            window.displayIfNeeded()
            guard let range = c.layoutManager.textViewportLayoutController.viewportRange else { failures.append("page \(page): no viewport"); continue }
            let end = c.contentStorage.offset(from: docStart, to: range.endLocation)
            let visTop = clip.bounds.minY - c.textView.textContainerOrigin.y
            let visBottom = visTop + clip.bounds.height
            var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
            var firstBottom: CGFloat?, off = 0
            c.layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
                let o = c.contentStorage.offset(from: docStart, to: f.rangeInElement.location)
                if o > end { return false }
                top = min(top, f.layoutFragmentFrame.minY)
                if firstBottom == nil { firstBottom = f.layoutFragmentFrame.maxY }
                bottom = max(bottom, f.layoutFragmentFrame.maxY)
                if let e = expected[o], abs(e - Double(f.layoutFragmentFrame.minY)) > 4 { off += 1; if off == 1 { print("WINDOWED-DELTA page \(page) line \(c.lineIndex(containing: o)) got \(f.layoutFragmentFrame.minY) fresh \(e) clipY \(clip.bounds.minY) frameH \(c.textView.frame.height) freshFrameH \(fresh.textView.frame.height)") }
                }
                return true
            }
            let atEnd = bottom >= c.textView.frame.height - c.textView.textContainerOrigin.y - 300
            if !c.viewportCoversVisible(top: top, firstBottom: firstBottom ?? 0, bottom: bottom, visTop: visTop, visBottom: visBottom, atEnd: atEnd) || off > 0 {
                failures.append("page \(page): visible \(Int(visTop))...\(Int(visBottom)), laid out \(Int(top))...\(Int(bottom)), \(off) fragments off their fresh position")
            }
        }
        for f in failures { print("WINDOWED \(f)") }
        #expect(failures.isEmpty)
    }

    /// The demo's own open path (`--editor-demo file page=N`): window ordered front, plan awaited, scroll to the page.
    @Test(arguments: [1, 70, 137, 138, 139, 140])
    func openingAtAPageShowsTheFragmentsOfThatPage(_ page: Int) async throws {
        EditorFixtures.registerFonts()
        let file = EditorFixtures.root.appendingPathComponent("generated-120pages.fountain")
        let demo = try EditorDemo(file: file, state: ["notes": "off"])
        defer { demo.window.close() }
        await demo.show(state: ["page": String(page), "notes": "off"])
        let c = demo.controller
        let clip = c.scrollView.contentView
        let docStart = c.contentStorage.documentRange.location
        let range = try #require(c.layoutManager.textViewportLayoutController.viewportRange)
        let end = c.contentStorage.offset(from: docStart, to: range.endLocation)
        let visTop = clip.bounds.minY - c.textView.textContainerOrigin.y
        let visBottom = visTop + clip.bounds.height
        var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
        var firstBottom: CGFloat?
        c.layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
            if c.contentStorage.offset(from: docStart, to: f.rangeInElement.location) > end { return false }
            top = min(top, f.layoutFragmentFrame.minY)
            if firstBottom == nil { firstBottom = f.layoutFragmentFrame.maxY }
            bottom = max(bottom, f.layoutFragmentFrame.maxY)
            return true
        }
        let atEnd = bottom >= c.textView.frame.height - c.textView.textContainerOrigin.y - 300
        print("OPEN-AT-PAGE \(page): visible \(Int(visTop))...\(Int(visBottom)) laid out \(Int(top))...\(Int(bottom))")
        #expect(c.viewportCoversVisible(top: top, firstBottom: firstBottom ?? 0, bottom: bottom, visTop: visTop, visBottom: visBottom, atEnd: atEnd), "page \(page): the fragments shown do not cover the visible rectangle")
        #expect(c.counters.nestedViewportPasses == 0 && c.counters.layoutDiscontinuities == 0, "page \(page): in-order layout disturbed: nested \(c.counters.nestedViewportPasses) discontinuities \(c.counters.layoutDiscontinuities)")
    }

    /// A window of the last pages: nothing the user sees is at an estimated position (full-fixture variant
    /// of the page checks above, on the last page of the document).
    @Test func lastPageOfTheScriptIsCovered() async throws {
        let c = makeEditor(try EditorFixtures.text("generated-120pages")) { $0.showNotes = false }
        let window = EditorWindow.make(controller: c, size: NSSize(width: 1100, height: 900), title: "last")
        defer { window.close() }
        await c.layOutWholeDocument()
        window.makeKeyAndOrderFront(nil)
        let clip = c.scrollView.contentView
        let y = max(0, c.metrics.pageTop(c.plan.pageCount - 1) - c.metrics.deskTop)
        clip.setBoundsOrigin(NSPoint(x: 0, y: y))
        c.scrollView.reflectScrolledClipView(clip)
        window.displayIfNeeded()
        let range = try #require(c.layoutManager.textViewportLayoutController.viewportRange)
        let docStart = c.contentStorage.documentRange.location
        var bottom: CGFloat = 0
        var count = 0
        c.layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
            if c.contentStorage.offset(from: docStart, to: f.rangeInElement.location) > c.contentStorage.offset(from: docStart, to: range.endLocation) { return false }
            bottom = max(bottom, f.layoutFragmentFrame.maxY)
            count += 1
            return true
        }
        #expect(count > 10)
        #expect(bottom > c.textView.frame.height - c.textView.textContainerOrigin.y - 600, "the last fragments are shown, not an earlier stretch")
    }

    /// A real-shaped script (hidden sections / synopses, doubled blank lines, adjacent centered lines, speeches split
    /// across sheets): in a real window, opening and scrolling sheet by sheet and jumping around never shows two
    /// rows drawn over each other (the owner's script did, no fixture did).
    // (Notes are never laid out in the page, D13: with Notes on or off the rows are the same.)
    @Test(arguments: ["off", "on"], ["realistic-script", "notes-script"])
    func realisticScriptShowsNoOverprintedRows(_ notes: String, _ script: String) async throws {
        EditorFixtures.registerFonts()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("fs-realistic-\(UUID().uuidString).fountain")
        try namedScript(script).write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let demo = try EditorDemo(file: file, state: ["notes": notes])
        defer { demo.window.close() }
        await demo.show(state: ["notes": notes])
        let c = demo.controller
        let pages = c.plan.pageCount
        #expect(pages > 15)
        var failures: [String] = []
        for page in Array(1...pages) + [pages / 2, 2, pages - 1, 5, 6, 4] {
            demo.scrollToPage(page)
            c.textView.layoutSubtreeIfNeeded()
            c.layoutManager.textViewportLayoutController.layoutViewport()
            demo.window.displayIfNeeded()
            let clip = c.scrollView.contentView
            let visTop = clip.bounds.minY - c.textView.textContainerOrigin.y
            let visBottom = visTop + clip.bounds.height
            guard let range = c.layoutManager.textViewportLayoutController.viewportRange else { continue }
            let docStart = c.contentStorage.documentRange.location
            let end = c.contentStorage.offset(from: docStart, to: range.endLocation)
            var rows: [(top: CGFloat, bottom: CGFloat)] = []
            c.layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
                if c.contentStorage.offset(from: docStart, to: f.rangeInElement.location) > end { return false }
                let shifts = (f as? PagedFragment)?.lineShifts() ?? [CGFloat](repeating: 0, count: f.textLineFragments.count)
                for (i, l) in f.textLineFragments.enumerated() {
                    let text = (l.attributedString.string as NSString).substring(with: l.characterRange)
                    guard l.typographicBounds.height > 1, !text.allSatisfy({ $0.isWhitespace || $0.isNewline }) else { continue }
                    let top = f.layoutFragmentFrame.minY + l.typographicBounds.minY + shifts[i]
                    if top + l.typographicBounds.height > visTop, top < visBottom { rows.append((top, top + l.typographicBounds.height)) }
                }
                return true
            }
            rows.sort { $0.top < $1.top }
            let bad = zip(rows, rows.dropFirst()).filter { $1.top < $0.bottom - 0.5 }.count
            if bad > 0 { failures.append("page \(page): \(bad) overlapping row pairs") }
        }
        #expect(failures.isEmpty, "\(script) notes \(notes): \(failures.prefix(5))")
        #expect(c.counters.nestedViewportPasses == 0 && c.counters.layoutDiscontinuities == 0, "in-order layout disturbed: nested \(c.counters.nestedViewportPasses) discontinuities \(c.counters.layoutDiscontinuities)")
    }

    /// The owner's capture: at rest, with the sheet fitting the editor area, a sideways scroller whose knob spans the whole
    /// track was visible. The document view must never be wider than the clip when the (magnified) sheet fits, whatever
    /// sequence of widths the window went through (a sidebar opening is a width change of the editor area).
    @Test(arguments: [1.0, 1.25])
    func sheetThatFitsNeverGetsASidewaysScroller(_ zoom: Double) async throws {
        EditorFixtures.registerFonts()
        let c = makeEditor(try EditorFixtures.text("generated-120pages")) { $0.showNotes = false }
        c.options.zoom = zoom
        let window = EditorWindow.make(controller: c, size: NSSize(width: 1100, height: 900), title: "fit")
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        await c.waitForPlan()
        let sheet = c.metrics.pageWidth + 32
        var failures: [String] = []
        func check(_ label: String, width: CGFloat) {
            window.setContentSize(NSSize(width: width, height: 900))
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            let clip = c.scrollView.contentView.bounds.width
            let doc = c.scrollView.documentView?.frame.width ?? 0
            let fits = sheet <= clip + 0.5
            if fits, doc > clip + 0.01 || c.scrollView.hasHorizontalScroller {
                failures.append("\(label) w\(Int(width)): doc \(doc) clip \(clip) scroller \(c.scrollView.hasHorizontalScroller)")
            }
            if !fits, !c.scrollView.hasHorizontalScroller { failures.append("\(label) w\(Int(width)): needs a scroller (sheet \(sheet), clip \(clip))") }
        }
        let minFit = (sheet * zoom).rounded(.up) + 2
        for w in [1100, 1440, 800, 600, 1000, 1440, 900, 1300].map(CGFloat.init) { check("seq", width: max(w, 300)) }
        for w in [minFit - 3, minFit + 1, minFit + 40, minFit - 1, minFit] { check("edge", width: w) }
        // Zoom steps taken while the window is open: back to the tested zoom from every other step, at several widths.
        for other in [0.75, 1.5, 2.0, 1.25, 1.0] where other != zoom {
            for w in [1100, 1440].map(CGFloat.init) {
                window.setContentSize(NSSize(width: w, height: 900))
                c.options.zoom = other
                window.displayIfNeeded()
                c.options.zoom = zoom
                check("zoom \(other)->\(zoom)", width: w)
            }
        }
        // The scroller style flips at run time (a mouse after a trackpad): the legacy vertical scroller takes 15 pt of the clip.
        c.scrollView.scrollerStyle = .legacy
        for w in ([minFit + 5, minFit + 20, minFit + 100, minFit - 10, minFit + 14, 1440] as [CGFloat]) { check("legacy", width: w) }
        c.scrollView.scrollerStyle = .overlay
        for w in ([minFit + 5, minFit + 20, minFit + 100] as [CGFloat]) { check("overlay again", width: w) }
        // Whatever left the document view wider than the clip or the scroller on while the sheet fits (a clip change AppKit
        // did not announce), the next layout of the scroll view puts it right.
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.displayIfNeeded()
        c.scrollView.hasHorizontalScroller = true
        c.textView.setFrameSize(NSSize(width: c.scrollView.contentView.bounds.width + 39, height: c.textView.frame.height))
        c.scrollView.tile()
        check("after a missed clip change", width: 1440)
        #expect(failures.isEmpty, "zoom \(zoom): \(failures)")
    }

    /// Zoom of the desk magnifies the scroll view: at 75 % and 200 % every page of a long script still lays out in order
    /// (no two rows over each other, the fragments cover the visible rectangle in magnified coordinates) and the printed
    /// pages (pagination) are the same as at 100 %.
    /// The small window is a laptop's: magnified, it is shorter than a title sheet's spacing and than the blank part of the last sheet.
    @Test(arguments: [0.75, 2.0], ["1100x900", "1024x668"])
    func zoomedDeskShowsNoOverprintAndNoBlankArea(_ zoom: Double, size: String) async throws {
        EditorFixtures.registerFonts()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("fs-zoom-\(UUID().uuidString).fountain")
        try namedScript("realistic-script").write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let demo = try EditorDemo(file: file, state: ["size": size])
        defer { demo.window.close() }
        await demo.show(state: [:])
        let c = demo.controller
        let pages = c.plan.pageCount
        c.options.zoom = zoom
        c.textView.layoutSubtreeIfNeeded()
        #expect(abs(c.scrollView.magnification - zoom) < 0.0001)
        #expect(c.plan.pageCount == pages, "zoom never changes the pagination")
        var failures: [String] = []
        for page in Array(1...pages) + [pages / 2, 2, pages - 1] {
            demo.scrollToPage(page)
            c.textView.layoutSubtreeIfNeeded()
            c.layoutManager.textViewportLayoutController.layoutViewport()
            demo.window.displayIfNeeded()
            let clip = c.scrollView.contentView
            let visTop = clip.bounds.minY - c.textView.textContainerOrigin.y
            let visBottom = visTop + clip.bounds.height
            guard let range = c.layoutManager.textViewportLayoutController.viewportRange else { failures.append("page \(page): no viewport"); continue }
            let docStart = c.contentStorage.documentRange.location
            let end = c.contentStorage.offset(from: docStart, to: range.endLocation)
            var rows: [(top: CGFloat, bottom: CGFloat)] = []
            var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
            var firstBottom: CGFloat?
            c.layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
                if c.contentStorage.offset(from: docStart, to: f.rangeInElement.location) > end { return false }
                top = min(top, f.layoutFragmentFrame.minY)
                if firstBottom == nil { firstBottom = f.layoutFragmentFrame.maxY }
                bottom = max(bottom, f.layoutFragmentFrame.maxY)
                let shifts = (f as? PagedFragment)?.lineShifts() ?? [CGFloat](repeating: 0, count: f.textLineFragments.count)
                for (i, l) in f.textLineFragments.enumerated() {
                    let text = (l.attributedString.string as NSString).substring(with: l.characterRange)
                    guard l.typographicBounds.height > 1, !text.allSatisfy({ $0.isWhitespace || $0.isNewline }) else { continue }
                    let rowTop = f.layoutFragmentFrame.minY + l.typographicBounds.minY + shifts[i]
                    if rowTop + l.typographicBounds.height > visTop, rowTop < visBottom { rows.append((rowTop, rowTop + l.typographicBounds.height)) }
                }
                return true
            }
            rows.sort { $0.top < $1.top }
            let bad = zip(rows, rows.dropFirst()).filter { $1.top < $0.bottom - 0.5 }.count
            if bad > 0 { failures.append("page \(page): \(bad) overlapping row pairs") }
            // At the end of the document the visible rectangle (taller when zoomed out) runs past the last line.
            let atEnd = end >= c.textStorage.length - 1
            if !c.viewportCoversVisible(top: top, firstBottom: firstBottom ?? 0, bottom: bottom, visTop: visTop, visBottom: visBottom, atEnd: atEnd) {
                failures.append("page \(page): fragments do not cover the visible rectangle")
            }
        }
        #expect(failures.isEmpty, "zoom \(zoom): \(failures.prefix(5))")
    }

    /// The owner's report: scrolling is laggy on the last page. Stepping through the last three sheets down to the bottom, into
    /// the elastic bounce past it and back must never lay the document out again from the top (the checkpoint test took
    /// fragments TextKit had dropped for moved ones, and a last sheet that is only partly filled was never "the end"), and every
    /// step shows the fragments a fresh layout puts there, without two rows over each other.
    @Test(arguments: ["partly-filled-last-sheet/last sheets/10", "full-last-sheet/last sheets/40", "partly-filled-last-sheet/middle/40", "partly-filled-last-sheet/last sheets/10/small"])
    func scrollingThroughTheLastSheetsNeverLaysTheDocumentOutAgain(_ scenario: String) async throws {
        let parts = scenario.split(separator: "/").map(String.init)
        let (variant, region, stepSize) = (parts[0], parts[1], CGFloat(Double(parts[2])!))
        var text = try EditorFixtures.text("generated-120pages")
        if variant == "partly-filled-last-sheet" {
            // Cut after an action paragraph so the last sheet is about a third full.
            let cut = (text as NSString).range(of: "\n\n", options: [], range: NSRange(location: text.utf16.count * 7 / 10, length: 400)).location
            text = (text as NSString).substring(to: cut + 2)
        }
        let c = makeEditor(text) { $0.showNotes = false }
        let window = EditorWindow.make(controller: c, size: parts.count > 3 ? NSSize(width: 1024, height: 668) : NSSize(width: 1100, height: 900), title: "last sheets")
        defer { window.close() }
        await c.layOutWholeDocument()
        window.makeKeyAndOrderFront(nil)
        await c.waitForPlan()
        while c.layoutValidOffset < c.textStorage.length { c.catchUpSlice() }
        let fresh = makeEditor(text) { $0.showNotes = false }
        fresh.computePlanNow()
        fresh.layoutManager.ensureLayout(for: fresh.contentStorage.documentRange)
        var expected: [Int: Double] = [:]
        let fs = fresh.contentStorage.documentRange.location
        fresh.layoutManager.enumerateTextLayoutFragments(from: fs, options: [.ensuresLayout]) { f in
            expected[fresh.contentStorage.offset(from: fs, to: f.rangeInElement.location)] = Double(f.layoutFragmentFrame.minY)
            return true
        }
        let clip = c.scrollView.contentView
        let docStart = c.contentStorage.documentRange.location
        let maxY = max(0, c.textView.frame.height - clip.bounds.height)
        let sheet = c.metrics.pageTop(1) - c.metrics.pageTop(0)
        var ys: [CGFloat] = []
        let first = region == "middle" ? maxY / 2 : maxY - 3 * sheet
        let last = region == "middle" ? maxY / 2 + 3 * sheet : maxY + 60
        var y = first
        while y < last { ys.append(y); y += stepSize }
        let path = ys + ys.reversed()
        clip.setBoundsOrigin(NSPoint(x: 0, y: path[0]))
        c.scrollView.reflectScrolledClipView(clip)
        window.displayIfNeeded()
        while c.layoutValidOffset < c.textStorage.length { c.catchUpSlice() }
        c.resetCounters()
        var failures: [String] = []
        var checkedFragments = 0
        for (n, y) in path.enumerated() {
            clip.setBoundsOrigin(NSPoint(x: 0, y: y))
            c.scrollView.reflectScrolledClipView(clip)
            window.displayIfNeeded()
            EditorBench.turn()
            // (Let the other tests of the suite use the main actor: their plan waits have a deadline.)
            if n % 4 == 3 { try? await Task.sleep(for: .milliseconds(3)) }
            guard let range = c.layoutManager.textViewportLayoutController.viewportRange else { failures.append("step \(n): no viewport"); continue }
            let end = c.contentStorage.offset(from: docStart, to: range.endLocation)
            let visTop = clip.bounds.minY - c.textView.textContainerOrigin.y
            let visBottom = visTop + clip.bounds.height
            var rows: [(top: CGFloat, bottom: CGFloat)] = []
            var off = 0
            c.layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
                let o = c.contentStorage.offset(from: docStart, to: f.rangeInElement.location)
                if o > end { return false }
                checkedFragments += 1
                if let e = expected[o], abs(e - Double(f.layoutFragmentFrame.minY)) > 4 { off += 1 }
                let shifts = (f as? PagedFragment)?.lineShifts() ?? [CGFloat](repeating: 0, count: f.textLineFragments.count)
                for (i, l) in f.textLineFragments.enumerated() {
                    let text = (l.attributedString.string as NSString).substring(with: l.characterRange)
                    guard l.typographicBounds.height > 1, !text.allSatisfy({ $0.isWhitespace || $0.isNewline }) else { continue }
                    let top = f.layoutFragmentFrame.minY + l.typographicBounds.minY + shifts[i]
                    if top + l.typographicBounds.height > visTop, top < visBottom { rows.append((top, top + l.typographicBounds.height)) }
                }
                return true
            }
            rows.sort { $0.top < $1.top }
            let overlaps = zip(rows, rows.dropFirst()).filter { $1.top < $0.bottom - 0.5 }.count
            if off > 0 || overlaps > 0 { failures.append("step \(n) at \(Int(y)): \(off) fragments off their fresh position, \(overlaps) overlapping rows") }
        }
        print("LAST-SHEETS \(region) \(variant) step \(Int(stepSize)): \(path.count) steps, \(checkedFragments) fragments checked; tail invalidations \(c.counters.tailInvalidations), layout extensions \(c.counters.layoutExtensions), viewport repasses \(c.counters.viewportRepasses)")
        #expect(failures.isEmpty, "\(failures.prefix(5))")
        if region == "middle" {
            // TextKit re-bases a few fragments of the visible rectangle at some places of the middle of the script (caught by the
            // check against the in-order layout, which re-lays the text out once there): a handful of times, never per step.
            #expect(c.counters.tailInvalidations * 50 < path.count, "the document was laid out again again and again while scrolling: tail invalidations \(c.counters.tailInvalidations) in \(path.count) steps")
        } else {
            #expect(c.counters.tailInvalidations == 0 && c.counters.layoutExtensions == 0, "the document was laid out again while scrolling: tail invalidations \(c.counters.tailInvalidations), layout extensions \(c.counters.layoutExtensions)")
            #expect(c.counters.viewportRepasses == 0, "viewport passes repeated while scrolling: \(c.counters.viewportRepasses)")
        }
        #expect(c.counters.nestedViewportPasses == 0, "nested viewport passes")
        // (The middle's re-layout at those spots counts one discontinuity: the chunk after the pass that moved the fragments.)
        if region != "middle" { #expect(c.counters.layoutDiscontinuities == 0, "in-order layout disturbed") }
    }
}
