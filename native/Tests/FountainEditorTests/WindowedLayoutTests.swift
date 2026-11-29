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
}
