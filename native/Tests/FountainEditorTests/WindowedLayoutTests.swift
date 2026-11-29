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
            var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0, off = 0
            c.layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
                let o = c.contentStorage.offset(from: docStart, to: f.rangeInElement.location)
                if o > end { return false }
                top = min(top, f.layoutFragmentFrame.minY)
                bottom = max(bottom, f.layoutFragmentFrame.maxY)
                if let e = expected[o], abs(e - Double(f.layoutFragmentFrame.minY)) > 4 { off += 1; if off == 1 { print("WINDOWED-DELTA page \(page) line \(c.lineIndex(containing: o)) got \(f.layoutFragmentFrame.minY) fresh \(e) clipY \(clip.bounds.minY) frameH \(c.textView.frame.height) freshFrameH \(fresh.textView.frame.height)") }
                }
                return true
            }
            let atEnd = bottom >= c.textView.frame.height - c.textView.textContainerOrigin.y - 300
            if !c.viewportCoversVisible(top: top, bottom: bottom, visTop: visTop, visBottom: visBottom, atEnd: atEnd) || off > 0 {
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
        c.layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
            if c.contentStorage.offset(from: docStart, to: f.rangeInElement.location) > end { return false }
            top = min(top, f.layoutFragmentFrame.minY)
            bottom = max(bottom, f.layoutFragmentFrame.maxY)
            return true
        }
        let atEnd = bottom >= c.textView.frame.height - c.textView.textContainerOrigin.y - 300
        print("OPEN-AT-PAGE \(page): visible \(Int(visTop))...\(Int(visBottom)) laid out \(Int(top))...\(Int(bottom))")
        #expect(c.viewportCoversVisible(top: top, bottom: bottom, visTop: visTop, visBottom: visBottom, atEnd: atEnd), "page \(page): the fragments shown do not cover the visible rectangle")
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
}
