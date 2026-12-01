import AppKit
import FountainAppModel
import FountainCore
import FountainStore
import Foundation
import Testing
@testable import FountainEditor
@testable import FountainStudio

/// Plan step 3a through real NSDocuments: the scripts of one project share ONE `ProjectSession` (sheets, undo, write,
/// index). Every test works on a project built in a unique temporary directory and closes its documents.
@MainActor
@Suite(.serialized) struct ProjectSessionTests {
    static let type = FountainDocument.fountainType
    static let mainText = "INT. CAFE - DAY\n\nJULIE\nHi.\n\nEXT. STREET - NIGHT\n\nMARC\nRun.\n"
    static let spinText = "INT. CAFE - NIGHT\n\nJULIE\nAgain.\n\nINT. ROOF - DAY\n\nLUC\nUp.\n"

    struct Project {
        var root: URL
        var layout: ProjectLayout
        var main: URL
        var spin: URL
        var bibleFile: URL { layout.bibleFile }
    }

    /// `root/P.fountainproject`, `root/Main story/main.fountain`, `root/Spin-off/spin.fountain`.
    static func makeProject(_ dir: URL, manifestName: String = "The Last Signal") throws -> Project {
        let root = dir.appendingPathComponent("P", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let layout = try ProjectStore.create(in: root, name: manifestName, io: StoreIO())
        let main = root.appendingPathComponent("Main story/main.fountain")
        let spin = root.appendingPathComponent("Spin-off/spin.fountain")
        for (url, text) in [(main, mainText), (spin, spinText)] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return Project(root: root, layout: layout, main: main, spin: spin)
    }

    static func open(_ url: URL) async throws -> FountainDocument {
        let doc = try FountainDocument(contentsOf: url, ofType: type)
        await doc.session.analyzeNow(doc.controller.lex)
        return doc
    }

    static func settle() { DocumentTests.settle() }

    // MARK: One session, one bible, one write

    @Test func twoDocumentsShareOneSessionAndAnEditInOneIsInTheOther() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        try DocumentCompanionTests.seedCompanions(for: p.main)   // an older companion bible beside script A
        let companionBible = CompanionLayout(script: p.main).bibleFile
        let before = try Data(contentsOf: companionBible)
        let a = try await Self.open(p.main), b = try await Self.open(p.spin)
        defer { a.close(); b.close() }

        let project = try #require(a.projectSession)
        #expect(b.projectSession === project, "one session for one project")
        #expect(a.projectPath == "Main story/main.fountain" && b.projectPath == "Spin-off/spin.fountain")
        #expect(a.session.projectName == "The Last Signal")
        // The companion's bible is ignored (3b: the Bible view offers the merge, a banner, instead of a status message), the
        // project's is used.
        #expect(a.session.bible.entries.isEmpty)
        #expect(a.session.companionBibleSheets == 1)
        #expect(b.session.companionBibleSheets == 0)

        let id = try #require(a.createBibleEntry(kind: .character, name: "julie"))
        #expect(b.session.bible.entries.map(\.name) == ["JULIE"], "visible in the other window at once")
        #expect(a.session.bible.entries.first?.id == id)
        #expect(!a.isDocumentEdited && !b.isDocumentEdited, "a bible edit does not mark any script edited")
        #expect(!a.session.isEdited && !b.session.isEdited)
        #expect(project.hasPendingChanges && !FileManager.default.fileExists(atPath: p.bibleFile.path))

        try project.flush()
        let onDisk = try BibleFile(decoding: String(decoding: try Data(contentsOf: p.bibleFile), as: UTF8.self))
        #expect(onDisk.entries.map(\.name) == ["JULIE"], "ONE bible.json in the project")
        #expect(try Data(contentsOf: companionBible) == before, "the companion bible is untouched")
        #expect(!FileManager.default.fileExists(atPath: CompanionLayout(script: p.spin).bibleFile.path), "none appears beside the other script")
        #expect(!a.isDocumentEdited && !b.isDocumentEdited)
        #expect(!project.hasPendingChanges)
    }

    @Test func aLooseScriptHasNoSession() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("loose.fountain")
        try Data(Self.mainText.utf8).write(to: url)
        let doc = try await Self.open(url)
        defer { doc.close() }
        #expect(doc.projectSession == nil && doc.session.projectName == nil && doc.session.projectIndex == nil)
        // 3b (Q2): a loose script has no bible: the edit that used to be an edit of the document is refused.
        #expect(doc.createBibleEntry(kind: .character, name: "JULIE") == nil)
        #expect(!doc.isDocumentEdited && doc.session.bible.entries.isEmpty)
    }

    @Test func portraitsGoToTheProjectsBibleFolderAndUndoBringsThemBack() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main), b = try await Self.open(p.spin)
        defer { a.close(); b.close() }
        let project = try #require(a.projectSession)
        let id = try #require(a.createBibleEntry(kind: .character, name: "JULIE"))
        DocumentBibleTests.step()
        let portrait = try DocumentBibleTests.portrait()
        a.storeBiblePortrait(id, portrait)
        DocumentBibleTests.step()
        let name = try #require(b.session.bible.entries.first?.image)
        #expect(b.bibleImageData(name) == portrait.data, "readable from the other window before any write")
        try project.flush()
        #expect(try Data(contentsOf: p.layout.bibleFolder.appendingPathComponent(name)) == portrait.data)
        #expect(!FileManager.default.fileExists(atPath: CompanionLayout(script: p.main).bibleFolder.path))

        a.removeBiblePortrait(id)
        DocumentBibleTests.step()
        try project.flush()
        #expect(!FileManager.default.fileExists(atPath: p.layout.bibleFolder.appendingPathComponent(name).path))
        project.undoManager.undo()
        Self.settle()
        #expect(b.session.bible.entries.first?.image == name)
        try project.flush()
        #expect(try Data(contentsOf: p.layout.bibleFolder.appendingPathComponent(name)) == portrait.data)
    }

    // MARK: Undo follows the view (D-C)

    @Test func undoFollowsTheViewAndTheBibleStepIsTheProjects() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main), b = try await Self.open(p.spin)
        defer { a.close(); b.close() }
        a.makeWindowControllers()
        let wc = try #require(a.shellWindowController)
        let window = try #require(wc.window)
        let project = try #require(a.projectSession)

        // Script view: the editor's manager; typing undoes without touching the bible.
        #expect(a.session.view == .script)
        #expect(wc.windowWillReturnUndoManager(window) === a.controller.undoManager)
        let id = try #require(a.createBibleEntry(kind: .character, name: "JULIE"))
        Self.settle()
        a.controller.type("\n\nZED\nHey.\n")
        Self.settle()
        #expect(a.controller.text.contains("ZED"))
        wc.windowWillReturnUndoManager(window)?.undo()
        Self.settle()
        #expect(!a.controller.text.contains("ZED"), "undo in Script view undid the typing")
        #expect(a.session.bible.entries.map(\.id) == [id] && b.session.bible.entries.map(\.id) == [id], "…and never the sheet")

        // Bible view: the project's manager, through the window and the responder chain.
        a.session.view = .bible
        Self.settle()
        #expect(wc.windowWillReturnUndoManager(window) === project.undoManager)
        #expect(window.undoManager === project.undoManager)
        #expect(window.firstResponder?.undoManager === project.undoManager, "the first responder reaches the project's manager")
        a.setBibleField(id, field: "role", text: "Lead")
        Self.settle()
        #expect(b.session.bible.entries.first?.fields["role"] == "Lead")
        #expect(project.undoManager.undoActionName == Loc.string("bible.undo.field"))
        // The standard Undo menu item takes its title from the manager the window returns.
        let item = NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        #expect(window.validateMenuItem(item))
        #expect(item.title.contains(Loc.string("bible.undo.field")), "the Edit menu title follows the view: \(item.title)")

        window.undoManager?.undo()
        Self.settle()
        #expect(a.session.bible.entries.first?.fields["role"] == nil && b.session.bible.entries.first?.fields["role"] == nil)
        window.undoManager?.undo()
        Self.settle()
        #expect(a.session.bible.entries.isEmpty && b.session.bible.entries.isEmpty, "undo reverts the sheet in both windows")

        // Back to Script: the editor's manager again.
        a.session.view = .script
        Self.settle()
        #expect(wc.windowWillReturnUndoManager(window) === a.controller.undoManager)
        a.close()
    }

    // MARK: The index

    @Test func aClosedScriptsScenesAppearAndLeaveWhenTheFileNoLongerHasTheCue() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        // A version of the main script holds the cue LUC: it must never count.
        let versions = CompanionLayout(script: p.main).folder.appendingPathComponent("versions", isDirectory: true)
        try FileManager.default.createDirectory(at: versions, withIntermediateDirectories: true)
        try Data("INT. VAULT - DAY\n\nVERSIONGHOST\nBoo.\n".utf8).write(to: versions.appendingPathComponent("v1.fountain"))
        let a = try await Self.open(p.main)   // the spin-off stays CLOSED
        defer { a.close() }
        let project = try #require(a.projectSession)
        await project.reindexNow()
        let index = a.session.bibleIndex
        #expect(index.scripts.map(\.path) == ["Main story/main.fountain", "Spin-off/spin.fountain"], "membership order, no versions/ file")
        #expect(index.scripts.map(\.name) == ["main", "spin"])
        #expect(index.scripts.map(\.collection) == ["Main story", "Spin-off"])

        let julie = BibleEntry(id: "bib-j", kind: .character, name: "JULIE")
        var groups = BibleModel.appearances(of: julie, in: index)
        #expect(groups.map(\.path) == ["Main story/main.fountain", "Spin-off/spin.fountain"])
        #expect(groups[1].appearances.map(\.number) == ["1"], "a scene of the closed script")
        #expect(BibleModel.suggestions(BibleFile(), index, kind: .character) == ["JULIE", "MARC", "LUC"])
        #expect(!BibleModel.suggestions(BibleFile(), index, kind: .character).contains("VERSIONGHOST"))

        // The file on disk no longer has the cue: after a rescan the group is gone.
        try Data("INT. CAFE - NIGHT\n\nANNA\nAgain.\n".utf8).write(to: p.spin)
        await project.reindexNow()
        groups = BibleModel.appearances(of: julie, in: a.session.bibleIndex)
        #expect(groups.map(\.path) == ["Main story/main.fountain"])
        #expect(BibleModel.suggestions(BibleFile(), a.session.bibleIndex, kind: .character) == ["JULIE", "MARC", "ANNA"])
    }

    @Test func anOpenDocumentsUnsavedEditShowsInTheSuggestionsOfEveryWindow() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main), b = try await Self.open(p.spin)
        defer { a.close(); b.close() }
        let project = try #require(a.projectSession)
        #expect(!BibleModel.suggestions(BibleFile(), b.session.bibleIndex, kind: .character).contains("ZED"))
        a.controller.type("\n\nZED\nHey.\n")
        await a.session.analyzeNow(a.controller.lex)
        await project.reindexNow(rescan: false)
        #expect(a.isDocumentEdited, "unsaved")
        #expect(try Data(contentsOf: p.main) == Data(Self.mainText.utf8), "the file on disk is untouched")
        #expect(BibleModel.suggestions(BibleFile(), a.session.bibleIndex, kind: .character).contains("ZED"))
        #expect(BibleModel.suggestions(BibleFile(), b.session.bibleIndex, kind: .character).contains("ZED"), "the OTHER window sees the live text")
    }

    @Test func theIndexReusesUnchangedFilesAndReadsChangedOnes() throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let first = ProjectIndexer.build(root: p.layout.root, membership: nil, live: [:], cache: ProjectIndexCache())
        #expect(first.index.scripts.count == 2 && first.cache.entries.count == 2)
        // A marker put into the cache comes back only when the cache is what answered.
        var tampered = first.cache
        tampered.entries["Spin-off/spin.fountain"]?.analysis.title = "FROM CACHE"
        let reused = ProjectIndexer.build(root: p.layout.root, membership: first.membership, live: [:], cache: tampered)
        #expect(reused.index.script(at: "Spin-off/spin.fountain")?.analysis.title == "FROM CACHE")
        try Data((Self.spinText + "\nEXT. PIER - DAY\n\nANNA\nHi.\n").utf8).write(to: p.spin)
        let changed = ProjectIndexer.build(root: p.layout.root, membership: first.membership, live: [:], cache: tampered)
        #expect(changed.index.script(at: "Spin-off/spin.fountain")?.analysis.title != "FROM CACHE", "size/date changed: read again")
        #expect(changed.index.script(at: "Spin-off/spin.fountain")?.analysis.scenes.count == 3)
        // A live analysis wins over the file.
        let live = ScriptAnalysis(text: "INT. LIVE - DAY\n\nLIVEONE\nHi.\n")
        let withLive = ProjectIndexer.build(root: p.layout.root, membership: nil, live: ["Main story/main.fountain": live], cache: ProjectIndexCache())
        #expect(withLive.index.script(at: "Main story/main.fountain")?.analysis.characters.map(\.name) == ["LIVEONE"])
        #expect(withLive.cache.entries["Main story/main.fountain"] == nil, "live analyses are not cached")
    }

    @Test func aChangeOutsideTheCompanionAndProjectFoldersRescansTheScripts() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main)
        defer { a.close() }
        let project = try #require(a.projectSession)
        await project.reindexNow()
        try await Task.sleep(for: .milliseconds(300))
        let builds = project.indexBuilds
        // Inside `.fountainstudio` and `.fountainproject`: not a script change.
        project.rootChanged(CompanionLayout(script: p.main).folder.appendingPathComponent("versions/v1.fountain"))
        project.rootChanged(p.layout.folder.appendingPathComponent("bible.json"))
        try await Task.sleep(for: .milliseconds(900))
        #expect(project.indexBuilds == builds, "no rescan for those")
        // A new script appears below the root: rescanned (debounced), and it joins the index.
        let added = p.root.appendingPathComponent("Spin-off/new.fountain")
        try Data("INT. PIER - DAY\n\nANNA\nHi.\n".utf8).write(to: added)
        project.rootChanged(added)
        for _ in 0..<40 where project.indexBuilds == builds { try await Task.sleep(for: .milliseconds(100)) }
        #expect(project.indexBuilds == builds + 1)
        #expect(a.session.bibleIndex.scripts.map(\.path).contains("Spin-off/new.fountain"))
    }

    @Test func aSceneOfAnotherScriptOpensThatScriptAndRevealsItAndOneOfThisScriptJustGoesThere() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main)
        a.makeWindowControllers()
        let wc = try #require(a.shellWindowController)
        let project = try #require(a.projectSession)
        await project.reindexNow()
        var opened: [URL] = []
        var other: FountainDocument?
        wc.openDocument = { url, done in
            opened.append(url)
            let doc = try? FountainDocument(contentsOf: url, ofType: Self.type)
            doc?.makeWindowControllers()
            other = doc
            done(doc, nil)
        }
        defer { a.close(); other?.close() }
        let scene = try #require(project.index.script(at: "Spin-off/spin.fountain")?.analysis.scenes.last)
        #expect(scene.offset > 0)
        wc.openScene(inScript: "Spin-off/spin.fountain", offset: scene.offset)
        for _ in 0..<40 where other?.controller.textView.selectedRange().location != scene.offset { try await Task.sleep(for: .milliseconds(50)) }
        #expect(opened.map(\.lastPathComponent) == ["spin.fountain"])
        #expect(other?.projectSession === project, "the opened script joins the same session")
        #expect(other?.controller.textView.selectedRange().location == scene.offset, "and its caret is on the scene")

        // A scene of the window's own script: no open, the caret goes there.
        let own = try #require(a.session.analysis.scenes.last)
        wc.openScene(inScript: try #require(a.projectPath), offset: own.offset)
        #expect(opened.count == 1)
        #expect(a.controller.textView.selectedRange().location == own.offset)
    }

    // MARK: External edits

    @Test func anOutsideEditWithNothingPendingReloadsEveryWindow() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main), b = try await Self.open(p.spin)
        defer { a.close(); b.close() }
        let project = try #require(a.projectSession)
        project.confirmReload = { _ in Issue.record("must not ask when nothing is pending"); return false }
        project.handleExternalChange()
        #expect(project.reloads == 0, "nothing changed on disk")
        let outside = BibleFile(entries: [BibleEntry(id: "bib-x", kind: .character, name: "OUTSIDER", updatedAt: 1)])
        try Data(outside.encoded().utf8).write(to: p.bibleFile)
        project.handleExternalChange()
        #expect(project.reloads == 1)
        #expect(a.session.bible.entries.map(\.name) == ["OUTSIDER"] && b.session.bible.entries.map(\.name) == ["OUTSIDER"])
        #expect(a.session.statusMessage == Loc.string("project.reloaded"))
    }

    @Test func anOutsideEditWithAPendingChangeAsksOncePerDiskVersion() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main), b = try await Self.open(p.spin)
        defer { a.close(); b.close() }
        let project = try #require(a.projectSession)
        _ = a.createBibleEntry(kind: .character, name: "MINE")
        var asked = 0
        var answer = false
        project.confirmReload = { _ in asked += 1; return answer }
        func outside(_ name: String) throws {
            let file = BibleFile(entries: [BibleEntry(id: "bib-x", kind: .character, name: name, updatedAt: 1)])
            try Data(file.encoded().utf8).write(to: p.bibleFile)
        }
        try outside("THEIRS")
        project.handleExternalChange()
        project.handleExternalChange()
        project.handleExternalChange()
        #expect(asked == 1, "once for one disk version")
        #expect(a.session.bible.entries.map(\.name) == ["MINE"] && project.hasPendingChanges, "Keep mine keeps the pending change")
        try outside("THEIRS TOO")
        answer = true
        project.handleExternalChange()
        #expect(asked == 2, "a new disk version asks again")
        #expect(a.session.bible.entries.map(\.name) == ["THEIRS TOO"] && b.session.bible.entries.map(\.name) == ["THEIRS TOO"])
        #expect(!project.hasPendingChanges && !project.undoManager.canUndo, "the recorded steps of the replaced file are gone")
    }

    // MARK: Writes

    @Test func theLastDocumentClosingWritesWhatIsPending() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main), b = try await Self.open(p.spin)
        let project = try #require(a.projectSession)
        #expect(a.createBibleEntry(kind: .character, name: "JULIE") != nil)
        a.close()
        #expect(project.hasPendingChanges && !FileManager.default.fileExists(atPath: p.bibleFile.path), "another window still holds the project")
        #expect(b.session.projectName != nil)
        b.close()
        let onDisk = try BibleFile(decoding: String(decoding: try Data(contentsOf: p.bibleFile), as: UTF8.self))
        #expect(onDisk.entries.map(\.name) == ["JULIE"])
        #expect(!ProjectSession.live.contains { $0 === project }, "the session goes with its last document")
        #expect(b.session.projectIndex == nil && b.projectSession == nil)
    }

    @Test func quitFlushesEverySessionAndReportsAFailureInsteadOfSwallowingIt() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main)
        defer { a.close() }
        let project = try #require(a.projectSession)
        #expect(a.createBibleEntry(kind: .character, name: "JULIE") != nil)
        project.storeIO = StoreIO(hook: { _, _ in .fail(StoreFault("disk full")) })
        let failures = ProjectSession.flushAll()
        #expect(failures.count == 1 && failures[0].session === project)
        #expect(ProjectSession.describe(failures[0].error).contains("disk full") && project.hasPendingChanges, "nothing is lost")
        #expect(!FileManager.default.fileExists(atPath: p.bibleFile.path))
        project.storeIO = StoreIO()
        #expect(ProjectSession.flushAll().isEmpty)
        #expect(FileManager.default.fileExists(atPath: p.bibleFile.path) && !project.hasPendingChanges)
        #expect(ProjectSession.flushAll().isEmpty, "nothing pending: no disk access, no failure")
    }

    @Test func anExplicitSaveOfAnyDocumentWritesTheProjectAfterItsOwnSave() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main), b = try await Self.open(p.spin)
        defer { a.close(); b.close() }
        let project = try #require(a.projectSession)
        project.autosaveSeconds = { 0 }
        #expect(a.createBibleEntry(kind: .character, name: "JULIE") != nil)
        Self.settle()
        #expect(!FileManager.default.fileExists(atPath: p.bibleFile.path), "0 = only on the explicit events")
        // The OTHER document saves explicitly (⌘S): the project follows.
        b.controller.type("\n\nEXT. PIER - DAY\n")
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            b.save(to: p.spin, ofType: Self.type, for: .saveOperation) { _ in done.resume() }
        }
        #expect(FileManager.default.fileExists(atPath: p.bibleFile.path) && !project.hasPendingChanges)
    }

    @Test func theTimedWriteFollowsTheAutosavePreference() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main)
        defer { a.close() }
        let project = try #require(a.projectSession)
        project.autosaveSeconds = { 1 }
        #expect(a.createBibleEntry(kind: .character, name: "JULIE") != nil)
        #expect(!FileManager.default.fileExists(atPath: p.bibleFile.path))
        for _ in 0..<40 where project.hasPendingChanges { try await Task.sleep(for: .milliseconds(100)) }
        #expect(FileManager.default.fileExists(atPath: p.bibleFile.path) && !project.hasPendingChanges)
    }

    // MARK: Newer format, membership changes

    @Test func aNewerFormatProjectIsReadOnlyInEveryWindow() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        try FileManager.default.createDirectory(at: p.layout.folder, withIntermediateDirectories: true)
        try Data(#"{"format":2}"#.utf8).write(to: p.bibleFile)
        let a = try await Self.open(p.main), b = try await Self.open(p.spin)
        defer { a.close(); b.close() }
        #expect(a.session.bibleReadOnly && b.session.bibleReadOnly && !a.isBibleEditable)
        #expect(a.createBibleEntry(kind: .character, name: "JULIE") == nil)
        #expect(a.session.bible.entries.isEmpty && b.session.bible.entries.isEmpty)
        #expect(a.session.statusMessage == Loc.format("project.error.readOnly", 2))
        a.setBiblePortrait("x", from: Data([1]))
        #expect(a.session.statusMessage == Loc.format("project.error.readOnly", 2))
        try a.projectSession?.flush()
        #expect(try Data(contentsOf: p.bibleFile) == Data(#"{"format":2}"#.utf8))
    }

    @Test func aScriptThatLeavesTheProjectGoesBackToItsCompanionBible() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try Self.makeProject(dir)
        let a = try await Self.open(p.main), b = try await Self.open(p.spin)
        defer { a.close(); b.close() }
        let project = try #require(a.projectSession)
        // Where the file is decides: a document whose file URL moves out of the project detaches.
        let outside = dir.appendingPathComponent("outside.fountain")
        try Data(Self.mainText.utf8).write(to: outside)
        a.fileURL = outside
        #expect(a.projectSession == nil && a.session.projectName == nil)
        #expect(project.attachedDocuments.count == 1 && b.projectSession === project)
        #expect(ProjectSession.live.contains { $0 === project })
    }
}
