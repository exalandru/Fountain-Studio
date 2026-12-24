import AppKit
import FountainAppModel
import FountainCore
import FountainStore
import Foundation
import Testing
@testable import FountainEditor
@testable import FountainStudio

/// Plan step 5 through real documents: the peek of a member script (resolver over the project's bible, card from the
/// index, timing, the popover path while the inspector is open, Esc), nothing on a loose script, "Open in Bible", and the
/// Context tab's model. No document window is shown (a visible one would join the tab group `TabTests` counts): the
/// editor is put in a plain window of its own where a popover needs one. Every document is closed (`defer`).
@MainActor
@Suite(.serialized) struct PeekStudioTests {
    static let mainText = """
        INT. RADIO REPAIR SHOP - NIGHT

        The light counts. Mara holds still.

        MARA
        The light. It's counting.

        JONAS
        It's a broken streetlight, Mara.

        """
    static let spinText = """
        EXT. CITY STREET - DAWN

        MARA
        Day nine. They're still not counting.

        INT. RADIO REPAIR SHOP - DAY

        MARA
        I need you to listen to something.

        JONAS
        I fix radios, Mara. Not ghosts.

        """

    struct Fixture {
        var dir: URL
        var main: URL
        var spin: URL
    }

    static func makeProject() throws -> Fixture {
        let dir = try DocumentTests.scratch()
        let root = dir.appendingPathComponent("P", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try ProjectStore.create(in: root, name: "The Last Signal", io: StoreIO())
        let main = root.appendingPathComponent("The Last Signal.fountain")
        let spin = root.appendingPathComponent("Spin-off/Static - Ep. 1.fountain")
        try FileManager.default.createDirectory(at: spin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(mainText.utf8).write(to: main)
        try Data(spinText.utf8).write(to: spin)
        // The main story is the older file: the spin-off's lines come first.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: main.path)
        return Fixture(dir: dir, main: main, spin: spin)
    }

    static func offset(of needle: String, in doc: FountainDocument) -> Int {
        (doc.controller.text as NSString).range(of: needle).location
    }

    @Test func aCommandClickOnALooseScriptShowsNothingAndSaysNothing() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("loose.fountain")
        try Data(Self.spinText.utf8).write(to: url)
        let (doc, wc) = try await ProjectNavigationStudioTests.open(url)
        defer { doc.close() }
        #expect(!doc.session.isProjectMember)
        let cue = Self.offset(of: "MARA", in: doc)
        #expect(doc.controller.peekResolver?(cue) == nil, "no bible (Q2): the ⌘-click is AppKit's own")
        #expect(!wc.peek(at: cue))
        #expect(!doc.controller.peekIsShown && doc.session.statusMessage == nil)
        // Its Context tab has no model (the tab shows the Bible's \"lives in a project\" state).
        wc.context.update(from: doc.session)
        #expect(wc.context.model == nil)
    }

    @Test func aMemberPeeksFromTheIndexInAPopoverWhileTheInspectorIsOpenAndEscClosesIt() async throws {
        let f = try Self.makeProject(); defer { try? FileManager.default.removeItem(at: f.dir) }
        let (doc, wc) = try await ProjectNavigationStudioTests.open(f.spin)
        defer { doc.close() }
        let project = try #require(doc.projectSession)
        let mara = try #require(doc.createBibleEntry(kind: .character, name: "MARA"))
        doc.setBibleField(mara, field: "role", text: "Courier turned streamer · 30s · lead")
        _ = try #require(doc.createBibleEntry(kind: .location, name: "RADIO REPAIR SHOP"))
        await project.reindexNow()

        // The resolver: the cue, a name in dialogue, a heading; nothing on a plain word.
        let resolver = try #require(doc.controller.peekResolver)
        #expect(resolver(Self.offset(of: "MARA", in: doc))?.id == mara)
        #expect(resolver(Self.offset(of: "Mara. Not", in: doc) + 2)?.id == mara)
        #expect(resolver(Self.offset(of: "INT. RADIO", in: doc))?.id != nil)
        #expect(resolver(Self.offset(of: "ghosts", in: doc)) == nil)

        // The editor in a plain window (a popover needs one); the inspector is open: no room on the desk.
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1300, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.contentView = wc.editorHost
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        await doc.controller.layOutWholeDocument()
        doc.session.showInspector = true
        doc.controller.notesBesideThePage = !doc.session.showInspector  // what the shell does (`ShellRoot`)
        #expect(!doc.controller.peekFitsOnDeskNow)

        #expect(wc.peek(at: Self.offset(of: "MARA", in: doc)))
        #expect(doc.controller.peekIsShown && !doc.controller.peekIsOnDesk && doc.controller.peekPopover?.isShown == true)
        let cost = try #require(wc.lastPeekModelTime)
        #expect(cost < .milliseconds(16), "instant: \(cost)")
        let card = try #require(PeekModel.card(for: mara, bible: doc.session.bible, index: doc.session.bibleIndex))
        #expect(card.subtitle == "Courier turned streamer · 30s · lead")
        #expect(card.appearances.map(\.name) == ["The Last Signal", "Static - Ep. 1"])
        #expect(card.quotes.first?.text == "Day nine. They're still not counting.", "the spin-off is the most recent script")
        #expect(card.lastSeen?.script == "Static - Ep. 1" && card.lastSeen?.number == "2")

        // Esc in the window closes it first.
        #expect(wc.escapePressed())
        #expect(!doc.controller.peekIsShown)
        #expect(!wc.escapePressed(), "nothing else to close")
    }

    @Test func openInBibleShowsTheSheetSelected() async throws {
        let f = try Self.makeProject(); defer { try? FileManager.default.removeItem(at: f.dir) }
        let (doc, wc) = try await ProjectNavigationStudioTests.open(f.main)
        defer { doc.close() }
        let shop = try #require(doc.createBibleEntry(kind: .location, name: "RADIO REPAIR SHOP"))
        wc.openBibleSheet(shop)
        #expect(doc.session.view == .bible && doc.session.bibleTab == .locations && doc.session.bibleSelection == shop)
        #expect(doc.session.showSheetInspector && !doc.session.showInspector)
    }

    @Test func theContextTabOfAMemberFollowsTheCaretScene() async throws {
        let f = try Self.makeProject(); defer { try? FileManager.default.removeItem(at: f.dir) }
        let (doc, wc) = try await ProjectNavigationStudioTests.open(f.spin)
        defer { doc.close() }
        let project = try #require(doc.projectSession)
        _ = try #require(doc.createBibleEntry(kind: .character, name: "MARA"))
        _ = try #require(doc.createBibleEntry(kind: .character, name: "JONAS"))
        await project.reindexNow()
        let scenes = doc.session.analysis.scenes
        doc.session.caretMoved(to: scenes[1].offset + 5)
        wc.context.update(from: doc.session)
        let model = try #require(wc.context.model)
        #expect(model.scene.number == "2")
        #expect(model.people.map(\.name) == ["MARA", "JONAS"])
        #expect(model.people[0].lastElsewhere?.script == "The Last Signal", "the other script")
        #expect(model.people[1].line?.text == "It's a broken streetlight, Mara.")
        let builds = wc.context.builds
        doc.session.caretMoved(to: scenes[1].offset + 9)
        wc.context.update(from: doc.session)
        #expect(wc.context.builds == builds, "same scene: nothing rebuilt")
    }
}
