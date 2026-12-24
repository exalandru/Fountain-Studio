import AppKit
import FountainAppModel
import FountainCore
@testable import FountainEditor
import Foundation
import Testing
@testable import FountainStudio

/// I2 through the real NSDocument read / write path, and external-edit reload.
@MainActor
@Suite struct DocumentTests {
    static var fixturesURL: URL {
        Bundle.module.resourceURL!.appendingPathComponent("Fixtures")
    }

    static var fixtureNames: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: fixturesURL, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "fountain" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    /// NSDocument counts an undo group's change on the next run loop turn.
    static func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }

    static func scratch() throws -> URL {
        // Every document these tests open lives in a directory that is removed when its test ends, often with a change
        // still pending. A timer-driven autosave of such a document would fail ("the file doesn't exist") and the
        // error would be shown in a modal alert, which freezes the test process. Tests that want an autosave call it.
        NSDocumentController.shared.autosavingDelay = 86_400
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fs-doc-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func thereAreFixturesIncludingTheHardOnes() {
        let names = Self.fixtureNames
        for n in ["crlf", "bom", "nfd", "no-trailing-newline", "empty", "complet", "generated-120pages", "astral"] {
            #expect(names.contains(n), "missing fixture \(n)")
        }
    }

    @Test func hardFixturesReallyAreHard() throws {
        func bytes(_ n: String) throws -> [UInt8] { Array(try Data(contentsOf: Self.fixturesURL.appendingPathComponent(n + ".fountain"))) }
        #expect(try bytes("crlf").contains(13))
        #expect(try Array(bytes("bom").prefix(3)) == [0xEF, 0xBB, 0xBF])
        #expect(try String(decoding: bytes("nfd"), as: UTF8.self).unicodeScalars.contains { $0.value == 0x301 })
        #expect(try bytes("no-trailing-newline").last != 10)
    }

    @Test func readThenDataIsByteIdenticalOnEveryFixture() throws {
        for name in Self.fixtureNames {
            let data = try Data(contentsOf: Self.fixturesURL.appendingPathComponent(name + ".fountain"))
            let doc = FountainDocument()
            try doc.read(from: data, ofType: FountainDocument.fountainType)
            #expect(try doc.data(ofType: FountainDocument.fountainType) == data, "\(name): bytes changed")
            #expect(!doc.isDocumentEdited, "\(name): edited without an edit")
        }
    }

    @Test func openSaveWithoutEditsLeavesTheFileIdenticalOnDisk() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in Self.fixtureNames {
            let url = dir.appendingPathComponent(name + ".fountain")
            let original = try Data(contentsOf: Self.fixturesURL.appendingPathComponent(name + ".fountain"))
            try original.write(to: url)
            let doc = try FountainDocument(contentsOf: url, ofType: FountainDocument.fountainType)
            try doc.writeSafely(to: url, ofType: FountainDocument.fountainType, for: .saveOperation)
            #expect(try Data(contentsOf: url) == original, "\(name): the saved file differs")
        }
    }

    @Test func anEditMakesTheDocumentEditedAndWritesOnlyTheEdit() throws {
        let data = try Data(contentsOf: Self.fixturesURL.appendingPathComponent("crlf.fountain"))
        let doc = FountainDocument()
        try doc.read(from: data, ofType: FountainDocument.fountainType)
        // (The fixture opens with a title block: its source lines are folded until the caret is put in them.)
        doc.controller.editTitlePage()
        doc.controller.setSelection(NSRange(location: 0, length: 0))
        doc.controller.type("X")
        Self.settle()
        #expect(doc.isDocumentEdited)
        #expect(doc.session.isEdited)
        let out = try doc.data(ofType: FountainDocument.fountainType)
        #expect(out == Data("X".utf8) + data)
        // Undo returns to the original bytes.
        doc.controller.undoManager.undo()
        #expect(try doc.data(ofType: FountainDocument.fountainType) == data)
    }

    @Test func invalidUTF8IsRefusedNotRewritten() throws {
        let doc = FountainDocument()
        let bad = Data([0x49, 0x4E, 0x54, 0x2E, 0xFF, 0xFE, 0x0A])
        #expect(throws: DocumentError.self) { try doc.read(from: bad, ofType: FountainDocument.fountainType) }
    }

    // MARK: External edits

    @Test func anUneditedDocumentReloadsWhenTheFileChanges() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.fountain")
        try Data("INT. A - DAY\n\nOne.\n".utf8).write(to: url)
        let doc = try FountainDocument(contentsOf: url, ofType: FountainDocument.fountainType)
        var asked = false
        doc.confirmReload = { _ in asked = true; return false }
        let changed = Data("INT. B - NIGHT\r\n\r\nTwo.\r\n".utf8)
        try changed.write(to: url)
        doc.handleExternalChange()
        #expect(doc.controller.text == String(decoding: changed, as: UTF8.self))
        #expect(!asked && !doc.isDocumentEdited)
        #expect(try doc.data(ofType: FountainDocument.fountainType) == changed)
    }

    @Test func anEditedDocumentAsksAndKeepsOrReloads() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("b.fountain")
        try Data("INT. A - DAY\n\nOne.\n".utf8).write(to: url)
        let doc = try FountainDocument(contentsOf: url, ofType: FountainDocument.fountainType)
        doc.controller.editTitlePage()
        doc.controller.type("MINE ")
        Self.settle()
        #expect(doc.isDocumentEdited)
        var asks = 0
        var answer = false
        doc.confirmReload = { _ in asks += 1; return answer }
        let theirs = Data("EXT. C - DAY\n\nThree.\n".utf8)
        try theirs.write(to: url)
        doc.handleExternalChange()
        #expect(asks == 1)
        #expect(doc.controller.text.hasPrefix("MINE "), "keeping must not touch the text")
        #expect(doc.isDocumentEdited)
        // The same disk version is not offered twice.
        doc.handleExternalChange()
        #expect(asks == 1)
        // A newer disk version is, and "reload" replaces the text and clears the edited state.
        answer = true
        try Data("EXT. D - DAY\n\nFour.\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        doc.handleExternalChange()
        #expect(asks == 2)
        #expect(doc.controller.text == "EXT. D - DAY\n\nFour.\n")
        #expect(!doc.isDocumentEdited)
    }

    @Test func theFilePresenterCallbackReachesTheSameLogic() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("c.fountain")
        try Data("INT. A - DAY\n".utf8).write(to: url)
        let doc = try FountainDocument(contentsOf: url, ofType: FountainDocument.fountainType)
        try Data("INT. Z - DAY\n".utf8).write(to: url)
        doc.presentedItemDidChange()
        for _ in 0..<50 where doc.controller.text != "INT. Z - DAY\n" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(doc.controller.text == "INT. Z - DAY\n")
    }

    @Test func aChangeThatEqualsTheHeldTextDoesNothing() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("d.fountain")
        try Data("INT. A - DAY\n".utf8).write(to: url)
        let doc = try FountainDocument(contentsOf: url, ofType: FountainDocument.fountainType)
        doc.confirmReload = { _ in Issue.record("must not ask"); return false }
        try Data("INT. A - DAY\n".utf8).write(to: url)
        doc.handleExternalChange()
        #expect(doc.controller.text == "INT. A - DAY\n")
    }

    // MARK: Navigator click = scroll to the scene and put the caret there

    @Test func goingToASceneMovesTheCaretAndScrollsItIntoView() async throws {
        let data = try Data(contentsOf: Self.fixturesURL.appendingPathComponent("generated-120pages.fountain"))
        let doc = FountainDocument()
        try doc.read(from: data, ofType: FountainDocument.fountainType)
        doc.makeWindowControllers()
        let wc = try #require(doc.shellWindowController)
        let window = try #require(wc.window)
        window.contentView?.layoutSubtreeIfNeeded()
        await doc.controller.layOutWholeDocument()
        window.orderFront(nil)
        await doc.session.analyzeNow(doc.controller.lex)
        defer { window.close() }
        let scenes = doc.session.analysis.scenes
        #expect(scenes.count > 200)
        for index in [0, 120, scenes.count - 1, 40] {
            wc.goTo(offset: scenes[index].offset)
            #expect(doc.controller.textView.selectedRange() == NSRange(location: scenes[index].offset, length: 0))
            let y = try #require(doc.controller.caretYInWindowContent, "no caret rectangle for scene \(index)")
            let clipHeight = doc.controller.scrollView.contentView.bounds.height
            #expect(y >= 0 && y <= clipHeight, "scene \(index): caret at \(y) of \(clipHeight) is not visible")
            // The model follows the caret.
            doc.session.caretMoved(to: doc.controller.textView.selectedRange().location)
            #expect(doc.session.currentSceneIndex == index)
        }
    }
}

/// Window tabs: a second document opens as a tab of the first one's window, never as a window of its own.
@MainActor
@Suite struct TabTests {
    @Test func newDocumentWithADocumentWindowOpenYieldsOneWindowWithTwoTabs() async throws {
        let a = FountainDocument(), b = FountainDocument(), c = FountainDocument()
        defer { [a, b, c].forEach { $0.close() } }
        for (i, d) in [a, b, c].enumerated() {
            d.makeWindowControllers()
            d.showWindows()
            let wc = try #require(d.shellWindowController)
            for _ in 0..<100 where !(wc.window?.isVisible ?? false) { try await Task.sleep(for: .milliseconds(50)) }
            #expect(wc.window?.isVisible == true, "document \(i) window never shown")
            #expect(wc.window?.tabbingMode == .preferred)
        }
        let first = try #require(a.shellWindowController?.window)
        let group = try #require(first.tabbedWindows)
        #expect(group.count == 3, "three documents -> one window with 3 tabs, got \(group.count)")
        #expect(Set(group.map { ObjectIdentifier($0) }) == Set([a, b, c].compactMap { $0.shellWindowController?.window }.map { ObjectIdentifier($0) }))
        // Closing a tab closes only that tab.
        b.shellWindowController?.window?.close()
        #expect(first.tabbedWindows?.count == 2)
        #expect(c.shellWindowController?.window?.isVisible == true)
        #expect(a.shellWindowController?.window?.isVisible == true)
    }
}

/// The shell's navigator click goes through `reveal(offset:)`, the same far-jump path as the editor's own scroll
/// (contiguous layout up to the viewport, settle passes): the fragments shown cover the visible rectangle and sit
/// where a fresh layout of the same text puts them.
@MainActor
@Suite struct RevealTests {
    @Test(arguments: [70, 138])
    func revealingASceneAtAPageShowsExactLayout(_ page: Int) async throws {
        let data = try Data(contentsOf: DocumentTests.fixturesURL.appendingPathComponent("generated-120pages.fountain"))
        let doc = FountainDocument()
        try doc.read(from: data, ofType: FountainDocument.fountainType)
        doc.makeWindowControllers()
        let wc = try #require(doc.shellWindowController)
        let window = try #require(wc.window)
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        let c = doc.controller
        await c.layOutWholeDocument()
        window.orderFront(nil)
        await doc.session.analyzeNow(c.lex)
        // The first scene that starts on `page` (pages count from 1; sheet 0 is the title page).
        let scene = try #require(doc.session.analysis.scenes.first { Int($0.page) == page - 1 || Int($0.page) == page })
        wc.goTo(offset: scene.offset)
        window.displayIfNeeded()
        let clip = c.scrollView.contentView
        let visTop = clip.bounds.minY - c.textView.textContainerOrigin.y
        let visBottom = visTop + clip.bounds.height
        let range = try #require(c.layoutManager.textViewportLayoutController.viewportRange)
        let docStart = c.contentStorage.documentRange.location
        let end = c.contentStorage.offset(from: docStart, to: range.endLocation)
        var shown: [Int: CGFloat] = [:]
        var firstBottom: CGFloat?
        var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
        c.layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
            let off = c.contentStorage.offset(from: docStart, to: f.rangeInElement.location)
            if off > end { return false }
            shown[off] = f.layoutFragmentFrame.minY
            top = min(top, f.layoutFragmentFrame.minY)
            if firstBottom == nil { firstBottom = f.layoutFragmentFrame.maxY }
            bottom = max(bottom, f.layoutFragmentFrame.maxY)
            return true
        }
        let atEnd = bottom >= c.textView.frame.height - c.textView.textContainerOrigin.y - 300
        #expect(c.viewportCoversVisible(top: top, firstBottom: firstBottom ?? 0, bottom: bottom, visTop: visTop, visBottom: visBottom, atEnd: atEnd), "page \(page): the fragments shown do not cover the visible rectangle")
        #expect(c.textView.selectedRange() == NSRange(location: scene.offset, length: 0))
        // A fresh layout of the same text, in order from the top.
        let fresh = FountainEditorController(text: c.text, options: c.options)
        fresh.computePlanNow()
        fresh.layoutManager.ensureLayout(for: fresh.contentStorage.documentRange)
        var expected: [Int: CGFloat] = [:]
        let fs = fresh.contentStorage.documentRange.location
        fresh.layoutManager.enumerateTextLayoutFragments(from: fs, options: [.ensuresLayout]) { f in
            expected[fresh.contentStorage.offset(from: fs, to: f.rangeInElement.location)] = f.layoutFragmentFrame.minY
            return true
        }
        var wrong = 0
        var compared = 0
        for (off, y) in shown where y + 1 >= visTop && y <= visBottom {
            guard let e = expected[off] else { continue }
            compared += 1
            if abs(e - y) > 0.5 { wrong += 1 }
        }
        #expect(compared > 10, "page \(page): too few fragments compared (\(compared))")
        #expect(wrong == 0, "page \(page): \(wrong) of \(compared) visible fragments are not where a fresh layout puts them")
    }
}

/// Display options: every row of the popover is a command, mirrored in the session and remembered.
@MainActor
@Suite struct DisplayOptionsTests {
    @Test func commandsChangeTheEditorMirrorTheSessionAndPersist() throws {
        let suite = "display.options"
        let saved = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasPrefix("display.") }
        defer {
            for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix("display.") { UserDefaults.standard.removeObject(forKey: k) }
            for (k, v) in saved { UserDefaults.standard.set(v, forKey: k) }
            _ = suite
        }
        for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix("display.") { UserDefaults.standard.removeObject(forKey: k) }
        let doc = FountainDocument()
        defer { doc.close() }
        doc.makeWindowControllers()
        let wc = try #require(doc.shellWindowController)
        defer { wc.window?.close() }
        // Defaults: margin notes and scene numbers are shown.
        #expect(doc.controller.options.showNotes && doc.controller.options.showSceneNumbers && doc.controller.options.paper == .night)
        wc.perform(.paperWhite)
        wc.perform(.toggleSectionsAndSynopses)
        wc.perform(.toggleNotes)
        wc.perform(.toggleBoneyard)
        wc.perform(.toggleSceneNumbers)
        wc.perform(.typewriterMode)
        let o = doc.controller.options
        #expect(o.paper == .white && o.showSections && o.showSynopses && !o.showNotes && o.showBoneyard && !o.showSceneNumbers && o.typewriter)
        let d = doc.session.display
        #expect(d.paperWhite && d.sectionsAndSynopses && !d.notes && d.boneyard && !d.sceneNumbers && d.typewriter)
        // A new document starts from what was remembered.
        let next = FountainDocument()
        defer { next.close() }
        #expect(next.controller.options.paper == .white && next.controller.options.showSections && next.controller.options.typewriter)
        wc.perform(.paperNight)
        #expect(UserDefaults.standard.string(forKey: "display.paper") == "night")
        // Zoom of the desk: the commands follow the steps (set on the controller only: the command path stores `display.zoom`
        // and tells every window, which would resize the layout of the windowed tests running beside this one).
        #expect(wc.isEnabled(.zoomIn) && wc.isEnabled(.zoomOut) && !wc.isEnabled(.actualSize))
        doc.controller.options.zoom = 2.0
        #expect(!wc.isEnabled(.zoomIn) && wc.isEnabled(.zoomOut) && wc.isEnabled(.actualSize))
        #expect(abs(doc.controller.scrollView.magnification - 2.0) < 0.0001)
        doc.controller.options.zoom = 0.75
        #expect(wc.isEnabled(.zoomIn) && !wc.isEnabled(.zoomOut))
        let pagesAtZoom = doc.controller.plan.pageCount
        doc.controller.options.zoom = 1
        #expect(abs(doc.controller.scrollView.magnification - 1) < 0.0001 && doc.controller.plan.pageCount == pagesAtZoom)
        // Focus is a mode, not remembered.
        wc.perform(.focusMode)
        #expect(doc.session.focusMode && doc.controller.options.focus)
        wc.perform(.focusMode)
        #expect(!doc.session.focusMode)
    }

    @Test func formatCommandsAreOneUndoStepAndAnEmptySelectionSaysSo() throws {
        let doc = FountainDocument()
        defer { doc.close() }
        try doc.read(from: Data("Un mot ici.\n".utf8), ofType: FountainDocument.fountainType)
        doc.makeWindowControllers()
        let wc = try #require(doc.shellWindowController)
        defer { wc.window?.close() }
        let ns = doc.controller.text as NSString
        doc.controller.setSelection(ns.range(of: "mot"))
        wc.perform(.formatItalic)
        #expect(doc.controller.text == "Un *mot* ici.\n")
        #expect(doc.session.litMarks == ["italic"])
        doc.controller.undoManager.undo()
        #expect(doc.controller.text == "Un mot ici.\n")
        doc.controller.setSelection(NSRange(location: 1, length: 0))
        wc.perform(.formatBold)
        #expect(doc.controller.text == "Un mot ici.\n")
        #expect(doc.session.statusMessage == Loc.string("formatting.selectText"))
    }
}
