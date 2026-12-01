import AppKit
import FountainAppModel
import FountainCore
import FountainStore
import Foundation
import Testing
@testable import FountainEditor
@testable import FountainStudio

/// Plan step 4 through real documents and folders: the project popover, "New script in …", "New collection…", the window
/// title, and the Welcome's resolution of recents to projects. Every document is closed (`defer`).
@MainActor
@Suite(.serialized) struct ProjectNavigationStudioTests {
    static let type = FountainDocument.fountainType

    /// The document of `url` with its window controller (no window is shown).
    static func open(_ url: URL) async throws -> (FountainDocument, DocumentWindowController) {
        let doc = try await ProjectSessionTests.open(url)
        doc.makeWindowControllers()
        return (doc, try #require(doc.shellWindowController))
    }

    /// Makes the window open scripts without NSDocumentController: each one becomes a document (no window).
    @MainActor final class Opened {
        var urls: [URL] = []
        var docs: [FountainDocument] = []
        func close() { docs.forEach { $0.close() } }
    }

    static func recordOpens(_ wc: DocumentWindowController) -> Opened {
        let opened = Opened()
        wc.openDocument = { url, done in
            opened.urls.append(url)
            // No window controller: the code under test brings the opened script's window to the front, and a visible test
            // window would join the tab group the TabTests count.
            let doc = try? FountainDocument(contentsOf: url, ofType: type)
            if let doc { opened.docs.append(doc) }
            done(doc, nil)
        }
        return opened
    }

    static func resolved(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    // MARK: New script

    @Test func aNewScriptLandsInItsCollectionOpensAndJoinsTheSessionOfTheProject() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let (a, wc) = try await Self.open(p.main)
        let opened = Self.recordOpens(wc)
        defer { a.close(); opened.close() }
        let project = try #require(a.projectSession)
        await project.reindexNow()

        let url = try wc.createScript(named: "Pilot", in: "Spin-off").get()
        #expect(Self.resolved(url) == Self.resolved(p.root.appendingPathComponent("Spin-off/Pilot.fountain")))
        #expect(try Data(contentsOf: url).isEmpty, "empty, as File > New writes it")
        // Opened through the window's door (a tab of this window: `openDocument` is the same one the Bible's links use) ...
        #expect(opened.urls.map(\.lastPathComponent) == ["Pilot.fountain"])
        let doc = try #require(opened.docs.first)
        // ... and a member of the SAME session, in its collection.
        #expect(doc.projectSession === project)
        #expect(doc.projectPath == "Spin-off/Pilot.fountain")
        await project.reindexNow()
        #expect(project.index.script(at: "Spin-off/Pilot.fountain")?.collection == "Spin-off")
        // The popover lists it, open now, in the collection's group.
        wc.openProjectPopover()
        let model = try #require(a.session.projectPopover)
        let spin = try #require(model.groups.first { $0.collection == "Spin-off" })
        #expect(spin.rows.map(\.name) == ["Pilot", "spin"], "by name")
        #expect(spin.rows.first { $0.name == "Pilot" }?.isOpen == true && spin.rows.first { $0.name == "spin" }?.isOpen == false)
        #expect(model.groups.first { $0.collection == "Main story" }?.rows.first?.isCurrent == true)
    }

    @Test func aNewScriptAtTheRootOfTheProjectIsAMemberOfNoCollection() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let (a, wc) = try await Self.open(p.main)
        let opened = Self.recordOpens(wc)
        defer { a.close(); opened.close() }
        let url = try wc.createScript(named: "Treatment.fountain", in: nil).get()
        #expect(url.deletingLastPathComponent().lastPathComponent == "P" && url.lastPathComponent == "Treatment.fountain")
        let project = try #require(a.projectSession)
        await project.reindexNow()
        #expect(project.index.script(at: "Treatment.fountain")?.collection == nil)
        #expect(opened.docs.first?.projectPath == "Treatment.fountain")
    }

    @Test func anExistingNameIsRefusedAndNothingIsTouched() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let (a, wc) = try await Self.open(p.main)
        let opened = Self.recordOpens(wc)
        defer { a.close(); opened.close() }
        let before = try Data(contentsOf: p.main)
        for name in ["main", "MAIN", "main.fountain"] {
            let result = wc.createScript(named: name, in: "Main story")
            #expect(result.isFailure(.name(.exists)), "\(name)")
        }
        #expect(try Data(contentsOf: p.main) == before, "the existing script is not overwritten")
        #expect(opened.urls.isEmpty, "nothing opens")
        #expect(ProjectFolderOps.entries(in: p.main.deletingLastPathComponent()) == ["main.fountain"])
    }

    @Test func aBadNameOrAMissingFolderCreatesNothing() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let (a, wc) = try await Self.open(p.main)
        let opened = Self.recordOpens(wc)
        defer { a.close(); opened.close() }
        #expect(wc.createScript(named: "a/b", in: "Spin-off").isFailure(.name(.invalid)))
        #expect(wc.createScript(named: "  ", in: "Spin-off").isFailure(.name(.empty)))
        let missing = wc.createScript(named: "x", in: "Nowhere")
        if case .failure(.disk) = missing {} else { Issue.record("a missing collection folder is a disk failure: \(missing)") }
        #expect(!FileManager.default.fileExists(atPath: p.root.appendingPathComponent("Nowhere").path), "no folder is made on the way")
        #expect(ProjectFolderOps.entries(in: p.root.appendingPathComponent("Spin-off")) == ["spin.fountain"])
        #expect(opened.urls.isEmpty)
    }

    @Test func theNamePromptComesBackWithTheReasonAndACancelCreatesNothing() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let (a, wc) = try await Self.open(p.main)
        let opened = Self.recordOpens(wc)
        defer { a.close(); opened.close() }
        var asked: [NamePrompt] = []
        var answers: [String?] = ["main", "Second"]
        wc.askName = { prompt in asked.append(prompt); return answers.removeFirst() }
        wc.newScript(in: "Main story")
        #expect(asked.count == 2)
        #expect(asked[0].error == nil && asked[0].title == Loc.format("project.newScript.title", "Main story"))
        #expect(asked[1].error == ProjectNameError.exists.message, "asked again, with the reason")
        #expect(FileManager.default.fileExists(atPath: p.root.appendingPathComponent("Main story/Second.fountain").path))
        #expect(opened.urls.map(\.lastPathComponent) == ["Second.fountain"])

        asked = []; answers = [nil]
        wc.newScript(in: "Spin-off")
        #expect(asked.count == 1 && ProjectFolderOps.entries(in: p.root.appendingPathComponent("Spin-off")) == ["spin.fountain"])
        #expect(opened.urls.count == 1)
    }

    // MARK: New collection

    @Test func aNewCollectionIsAFolderAndOffersItsFirstScriptRightAway() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let (a, wc) = try await Self.open(p.main)
        let opened = Self.recordOpens(wc)
        defer { a.close(); opened.close() }
        var asked: [NamePrompt] = []
        var answers: [String?] = ["Spin-off", "Season 2", "Pilot"]
        wc.askName = { prompt in asked.append(prompt); return answers.removeFirst() }
        wc.newCollection()
        #expect(asked.count == 3)
        #expect(asked[0].title == Loc.string("project.newCollection.title"))
        #expect(asked[1].error == ProjectNameError.exists.message, "Spin-off is there already")
        #expect(asked[2].title == Loc.format("project.newScript.title", "Season 2"), "the chained prompt names the new collection")
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: p.root.appendingPathComponent("Season 2").path, isDirectory: &isDirectory) && isDirectory.boolValue)
        #expect(FileManager.default.fileExists(atPath: p.root.appendingPathComponent("Season 2/Pilot.fountain").path))
        #expect(opened.docs.first?.projectPath == "Season 2/Pilot.fountain")
        let project = try #require(a.projectSession)
        await project.reindexNow()
        #expect(project.index.scripts.map(\.collection).contains("Season 2"))
    }

    @Test func aCollectionNameThatIsNotAFolderNameTheProjectSeesCreatesNothing() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let (a, wc) = try await Self.open(p.main)
        defer { a.close() }
        let before = ProjectFolderOps.entries(in: p.root).sorted()
        for bad in ["a/b", ".hidden", "Old.fountainproject", "Notes.fountainstudio", "", String(repeating: "x", count: 300)] {
            let result = wc.createCollection(named: bad)
            #expect(result.isFailure(.name(bad.isEmpty ? .empty : .invalid)), "\(bad.prefix(20).debugDescription)")
        }
        #expect(wc.createCollection(named: "Main story").isFailure(.name(.exists)))
        #expect(ProjectFolderOps.entries(in: p.root).sorted() == before)
    }

    @Test func creatingGoesThroughFileCoordinationSoPresentersSeeIt() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let presenter = AppearancePresenter(folder: p.root)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        let url = try ProjectFolderOps.createScript(named: "Coordinated", collection: "Spin-off", root: p.root).get()
        for _ in 0..<40 where presenter.seen.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(presenter.seen.contains { $0.lastPathComponent == url.lastPathComponent }, "a coordinated write is announced to the presenters of the project")
    }

    /// Six creations on the main thread, each while another queue's coordinated write to `watched` is in flight; the
    /// slowest, in seconds. (A synchronous function: the main thread must neither sleep nor wait in an async one.)
    static func slowestCreationAgainstAnotherQueue(watched: URL, root: URL) -> Double {
        var slowest = 0.0
        for round in 0..<6 {
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                var error: NSError?
                NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: watched, options: .forReplacing, error: &error) { url in
                    try? Data("B\(round)\n".utf8).write(to: url)
                }
                done.signal()
            }
            Thread.sleep(forTimeInterval: 0.15)   // the other queue's claim is in flight when this thread asks for its own
            let started = Date()
            let created = ProjectFolderOps.createScript(named: "Round \(round)", collection: nil, root: root)
            slowest = max(slowest, Date().timeIntervalSince(started))
            #expect(created.isFailure(.name(.exists)) == false)
            while done.wait(timeout: .now()) == .timedOut { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
        }
        return slowest
    }

    /// The Step 4 regression. The app's file presenters used to be delivered on the MAIN queue; a coordinated write made
    /// by the main thread (\"New script\") while another queue's coordinated write was waiting for those presenters held
    /// the main thread until the coordinator gave up (~70 s), starving every presenter of the process. Presenters are
    /// delivered on a queue of their own, and a creation completes at once while another queue coordinates.
    @Test func creatingNeverWaitsOnAPresenterThatWaitsForTheMainThread() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let (a, _) = try await Self.open(p.main)
        defer { a.close() }
        let project = try #require(a.projectSession)
        let presenters: [any NSFilePresenter] = project.presenters + [CompanionPresenter(folder: dir, document: a)]
        #expect(presenters.count >= 2)
        for presenter in presenters { #expect(presenter.presentedItemOperationQueue !== OperationQueue.main) }
        let watched = p.root.appendingPathComponent("watched.fountain")
        try Data("A\n".utf8).write(to: watched)
        let slowest = Self.slowestCreationAgainstAnotherQueue(watched: watched, root: p.root)
        #expect(slowest < 5, "a creation took \(slowest) s: a coordinated write held the main thread")
    }

    // MARK: Popover and window title

    @Test func aClickOnAScriptOpensItOnceAndTheCurrentOneJustClosesThePopover() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let (a, wc) = try await Self.open(p.main)
        let opened = Self.recordOpens(wc)
        defer { a.close(); opened.close() }
        let project = try #require(a.projectSession)
        await project.reindexNow()
        wc.toggleProjectPopover()
        #expect(a.session.projectPopoverOpen && a.session.projectPopover != nil)
        wc.openProjectScript(try #require(a.projectPath))
        #expect(!a.session.projectPopoverOpen && opened.urls.isEmpty)
        wc.toggleProjectPopover()
        wc.openProjectScript("Spin-off/spin.fountain")
        #expect(!a.session.projectPopoverOpen)
        #expect(opened.urls.map { Self.resolved($0) } == [Self.resolved(p.spin)])
        #expect(opened.docs.first?.projectSession === project, "the same session")
        wc.toggleProjectPopover(); wc.toggleProjectPopover()
        #expect(!a.session.projectPopoverOpen)
    }

    @Test func escapeClosesTheOpenPopoverOnceAndOtherwiseLetsTheKeyGoOn() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let (a, wc) = try await Self.open(p.main)
        defer { a.close() }
        #expect(!wc.escapeClosesProjectPopover(), "nothing open: the key is not consumed")
        wc.openProjectPopover()
        #expect(a.session.projectPopoverOpen)
        a.session.paletteOpen = true
        #expect(!wc.escapeClosesProjectPopover() && a.session.projectPopoverOpen, "the palette above it gets the key first")
        a.session.paletteOpen = false
        #expect(wc.escapeClosesProjectPopover() && !a.session.projectPopoverOpen)
        #expect(!wc.escapeClosesProjectPopover(), "the second Esc goes on (Focus mode, the editor)")
    }

    @Test func aLooseScriptHasNoPopover() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("loose.fountain")
        try Data(ProjectSessionTests.mainText.utf8).write(to: url)
        let (a, wc) = try await Self.open(url)
        defer { a.close() }
        wc.toggleProjectPopover()
        #expect(!a.session.projectPopoverOpen && a.session.projectPopover == nil)
        #expect(wc.window?.title == a.displayName, "a loose script keeps the document's own title")
        #expect(wc.createScript(named: "x", in: nil).isFailure(.disk(Loc.string("project.create.noProject"))))
    }

    @Test func theWindowTitleIsScriptDashProjectWhileTheScriptIsAMember() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let p = try ProjectSessionTests.makeProject(dir)
        let (a, wc) = try await Self.open(p.spin)
        defer { a.close() }
        #expect(wc.window?.title == "spin — The Last Signal", "title=\(wc.window?.title.debugDescription ?? "nil") doc=\(a.session.documentName) display=\(a.displayName ?? "nil")")
        #expect(a.session.memberScriptName == "spin" && a.session.projectName == "The Last Signal" && a.session.projectCollection == "Spin-off", "t=\(a.session.memberScriptName ?? "nil") n=\(a.session.projectName ?? "nil") c=\(a.session.projectCollection ?? "nil") path=\(a.session.projectScriptPath ?? "nil")")
    }

    // MARK: Welcome

    /// `root/P.fountainproject` with `Main story/main.fountain`, `Spin-off/spin.fountain`, and a loose script elsewhere.
    static func welcomeFixture(_ dir: URL) throws -> (project: ProjectSessionTests.Project, loose: URL) {
        let p = try ProjectSessionTests.makeProject(dir)
        let loose = dir.appendingPathComponent("loose/alone.fountain")
        try FileManager.default.createDirectory(at: loose.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(ProjectSessionTests.mainText.utf8).write(to: loose)
        return (p, loose)
    }

    @Test func recentsResolveToProjectsOnRealFoldersAndTwoOfOneProjectAreOneRow() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (p, loose) = try Self.welcomeFixture(dir)
        // The resolution runs off the main actor, as the app runs it.
        let grouped = await Task.detached { RecentsResolver.locate([p.spin, loose, p.main]) }.value
        #expect(grouped.projects.count == 1, "two recents of one project = one row")
        #expect(grouped.projects[0].name == "The Last Signal", "the manifest's name")
        #expect(grouped.projects[0].recents == [p.spin, p.main], "most recent first")
        #expect(grouped.projects[0].opens == p.spin, "a click opens the most recently opened script")
        #expect(grouped.loose == [loose])
        let listed = await Task.detached { RecentsResolver.load(grouped.projects[0]) }.value
        #expect(listed.loaded && listed.scriptCount == 2)
        #expect(listed.collections.map(\.title) == ["Main story", "Spin-off"] && listed.collections.map(\.count) == [1, 1])
        #expect(listed.lastEdited != nil)
        #expect(Self.resolved(try #require(listed.opens)) == Self.resolved(p.spin))
    }

    @Test func aProjectWhoseRecentsAreGoneOpensTheFirstScriptOfItsMembership() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (p, _) = try Self.welcomeFixture(dir)
        var project = WelcomeProject(root: p.root, folderName: p.layout.folderName, name: "P", recents: [p.root.appendingPathComponent("Spin-off/deleted.fountain")])
        project = await Task.detached { [project] in RecentsResolver.load(project) }.value
        #expect(project.opens.map { Self.resolved($0) } == Self.resolved(p.main), "Main story sorts before Spin-off")
    }

    /// Thread-safe notebook for the closures the model runs off the main actor.
    final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var notes: [String] = []
        let gate = DispatchSemaphore(value: 0)
        func note(_ s: String) { lock.lock(); notes.append(s); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return notes }
    }

    @Test func theWelcomeResolvesLazilyOffTheMainActorAndPaintsItsRecentsFirst() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (p, loose) = try Self.welcomeFixture(dir)
        let model = RecentsModel()
        let probe = Probe()
        model.source = { [p.spin, loose, p.main] }
        model.locator = { urls in
            probe.note("locate main=\(Thread.isMainThread)")
            probe.gate.wait()   // the resolution is held here: reload() must have returned long ago
            return RecentsResolver.locate(urls)
        }
        model.loader = { project in
            probe.note("load main=\(Thread.isMainThread)")
            return RecentsResolver.load(project)
        }
        model.reload()
        // reload() returned while the locator is still blocked: the main actor was not waiting for it.
        #expect(model.entries.count == 3 && model.looseEntries.count == 3, "the recents are listed at once, as loose scripts")
        #expect(model.projects.isEmpty && !model.resolved)
        probe.gate.signal()
        for _ in 0..<100 where !model.resolved { try await Task.sleep(for: .milliseconds(50)) }
        #expect(model.resolved)
        #expect(probe.all == ["locate main=false", "load main=false"], "both steps off the main thread: \(probe.all)")
        #expect(model.projects.count == 1 && model.projects[0].loaded && model.projects[0].scriptCount == 2)
        #expect(model.looseEntries.map(\.url) == [loose], "the project's scripts are no longer listed as loose ones")
        #expect(model.locatedMilliseconds != nil && model.loadedMilliseconds != nil)
    }

    @Test func aNewerReloadSupersedesAnOlderResolution() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (p, loose) = try Self.welcomeFixture(dir)
        let model = RecentsModel()
        let probe = Probe()
        model.source = { [loose] }
        model.locator = { urls in probe.gate.wait(); return RecentsResolver.locate(urls) }
        model.reload()
        model.source = { [p.main] }
        model.locator = { urls in RecentsResolver.locate(urls) }
        model.reload()
        for _ in 0..<100 where !model.resolved { try await Task.sleep(for: .milliseconds(50)) }
        probe.gate.signal()   // the stale answer arrives late and must change nothing
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.projects.count == 1 && model.entries.map(\.url) == [p.main] && model.looseEntries.isEmpty)
    }
}

extension Result {
    /// True when this is a failure equal to `expected` (the failure type is Equatable only for the cases tested here).
    func isFailure(_ expected: ProjectFolderOps.Failure) -> Bool {
        if case .failure(let f) = self, let f = f as? ProjectFolderOps.Failure { return f == expected }
        return false
    }
}

/// Records what the file coordination announces below a folder.
final class AppearancePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let lock = NSLock()
    private var urls: [URL] = []
    var seen: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
    init(folder: URL) { presentedItemURL = folder }
    private func note(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
    func presentedSubitemDidAppear(at url: URL) { note(url) }
    func presentedSubitemDidChange(at url: URL) { note(url) }
}
