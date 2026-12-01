import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import FountainStore
import Foundation
import Testing

@testable import FountainEditor
@testable import FountainStudio

/// Plan step 9 through the real NSDocument and window controller: the Ideas view and the sparring partner. In THIS suite because
/// it swaps the process-wide AI service (serialised with the other assistant tests). Every answer comes from the in-process stub
/// transport. s.fountain (the member): INT. CAFE - DAY (JULIE "Hi.") and EXT. STREET - NIGHT (MARC "Run."); the bible has MARC
/// (b-marc) and JULIE (b-julie).
extension DocumentAssistantTests {
    static func ideasRig(_ answers: [String] = [], delayMs: Int = 0, member: Bool = true, withKey: Bool = true) async throws -> Rig {
        let r = try await rig(answers, withKey: withKey, delayMs: delayMs, member: member)
        if member {
            try ContextWitness.fill(r.doc)
            await r.doc.projectSession?.reindexNow()
            await r.doc.session.analyzeNow(r.doc.controller.lex)
            try r.doc.projectSession?.flush()
            r.doc.session.view = .ideas
        }
        return r
    }

    static func sparItems(_ texts: [String], citations: String = "[]") -> String {
        "{\"items\":[" + texts.map { "{\"text\":\(compactJSON(.string($0))),\"citations\":\(citations)}" }.joined(separator: ",") + "]}"
    }

    /// A card made the way the author makes one: the draft of a column, committed.
    @MainActor @discardableResult static func addCard(_ r: Rig, _ text: String, kind: IdeaKind = .idea) throws -> String {
        let ideas = r.wc.ideasBoard
        ideas.beginDraft(kind)
        ideas.draftText = text
        ideas.commitDraft()
        DocumentTests.settle()
        return try #require(r.doc.session.ideasSelection)
    }

    @MainActor static func spar(_ r: Rig, _ kind: SparringKind, _ id: String) async {
        let key = IdeasController.RunKey(card: id, kind: kind)
        r.wc.ideasBoard.start(kind, card: id)
        await until { !r.wc.ideasBoard.isRunning(key) }
        try? await Task.sleep(for: .milliseconds(30))
    }

    // MARK: Card edits: each ONE project undo step

    @Test func everyCardEditIsOneStepOfTheProjectsUndoManager() async throws {
        let r = try await Self.ideasRig()
        defer { r.finish() }
        let project = try Self.project(r)
        let ideas = r.wc.ideasBoard
        func cards() -> [IdeaCard] { project.ideas.cards }
        /// Runs `act`, checks it is ONE step named `name`, that one undo puts the cards back and one redo brings the edit back.
        func step(_ name: String, _ act: () -> Void) throws {
            DocumentTests.settle()
            let before = cards()
            act()
            DocumentTests.settle()
            let after = cards()
            #expect(after != before, "\(name) changed nothing")
            #expect(project.undoManager.undoActionName == Loc.string(name), "\(name)")
            project.undoManager.undo()
            DocumentTests.settle()
            #expect(cards() == before, "undo of \(name)")
            project.undoManager.redo()
            DocumentTests.settle()
            #expect(cards() == after, "redo of \(name)")
        }
        try step("ideas.undo.add") { ideas.beginDraft(.idea); ideas.draftText = "First idea"; ideas.commitDraft() }
        let first = try #require(cards().first?.id)
        try step("ideas.undo.add") { ideas.beginDraft(.idea); ideas.draftText = "Second idea"; ideas.commitDraft() }
        let second = try #require(cards().last?.id)
        try step("ideas.undo.edit") { ideas.beginEdit(cards()[0]); ideas.editText = "First idea, rewritten"; ideas.commitEdit() }
        try step("ideas.undo.reorder") { ideas.move(second, to: .idea, slot: .before(first)) }
        #expect(IdeasBoard.column(project.ideas, kind: .idea).map(\.id) == [second, first])
        try step("ideas.undo.kind") { ideas.move(first, to: .question, slot: .end) }
        try step("ideas.undo.tags") { ideas.toggleSheet(first, sheet: "b-julie") }
        try step("ideas.undo.collection") { ideas.setCollection(first, "Spin-off") }
        try step("ideas.undo.delete") { ideas.delete(second) }
        // An unchanged edit, an empty draft and an emptied text record nothing.
        DocumentTests.settle()
        let steps = project.undoManager.undoActionName
        ideas.beginEdit(cards()[0]); ideas.commitEdit()
        ideas.beginDraft(.idea); ideas.draftText = "   "; ideas.commitDraft()
        ideas.beginEdit(cards()[0]); ideas.editText = " "; ideas.commitEdit()
        DocumentTests.settle()
        #expect(project.undoManager.undoActionName == steps && cards().count == 1)
        // The script's own undo history never saw any of it (D-C).
        #expect(!r.doc.controller.undoManager.canUndo)
        #expect(r.doc.isDocumentEdited == false)
    }

    @Test func whileTheWindowShowsIdeasUndoIsTheProjectsAndInTheScriptItIsTheScripts() async throws {
        let r = try await Self.ideasRig()
        defer { r.finish() }
        let project = try Self.project(r)
        let window = try #require(r.wc.window)
        r.doc.session.view = .ideas
        #expect(r.wc.windowWillReturnUndoManager(window) === project.undoManager)
        r.doc.session.view = .bible
        #expect(r.wc.windowWillReturnUndoManager(window) === project.undoManager)
        for view in [ShellView.script, .board, .timeline] {
            r.doc.session.view = view
            #expect(r.wc.windowWillReturnUndoManager(window) === r.doc.controller.undoManager, "\(view)")
        }
        // A loose script has no project: the script's manager, whatever the view.
        let loose = try await Self.ideasRig(member: false)
        defer { loose.finish() }
        loose.doc.session.view = .ideas
        let looseWindow = try #require(loose.wc.window)
        #expect(loose.wc.windowWillReturnUndoManager(looseWindow) === loose.doc.controller.undoManager)
    }

    @Test func theCardsAreWrittenToIdeasJsonAndComeBackAfterAFlush() async throws {
        let r = try await Self.ideasRig()
        defer { r.finish() }
        let project = try Self.project(r)
        let id = try Self.addCard(r, "A card that is kept", kind: .whatIf)
        r.wc.ideasBoard.toggleSheet(id, sheet: "b-marc")
        DocumentTests.settle()
        try project.flush()
        let loaded = ProjectStore.load(project.layout).set.ideas
        #expect(loaded == project.ideas && loaded.cards.count == 1)
        #expect(loaded.cards[0].kind == .whatIf && loaded.cards[0].sheets == ["b-marc"] && loaded.cards[0].text == "A card that is kept")
        #expect(r.doc.session.ideas == project.ideas, "the window mirrors the project")
    }

    // MARK: → Scene

    @Test func toSceneInsertsExactlyTheStubAsOneScriptUndoStepAndLeavesTheCard() async throws {
        let r = try await Self.ideasRig()
        defer { r.finish() }
        let project = try Self.project(r)
        let id = try Self.addCard(r, "What if the café is empty?\nThen who is Julie waiting for?")
        let original = r.doc.controller.text
        r.doc.controller.setSelection(NSRange(location: (original as NSString).range(of: "Hi.").location + 1, length: 0))
        let projectSteps = project.undoManager.undoActionName
        r.wc.ideasBoard.toScene(id)
        DocumentTests.settle()
        let expected = "INT. CAFE - DAY\n\nJULIE\nHi.\n\nINT. \n= What if the café is empty?\n\nEXT. STREET - NIGHT\n\nMARC\nRun.\n"
        #expect(r.doc.controller.text == expected)
        #expect(r.doc.session.view == .script, "the window shows the Script view")
        #expect(r.doc.controller.textView.selectedRange() == NSRange(location: (expected as NSString).range(of: "INT. \n= What").location + 5, length: 0))
        #expect(r.doc.controller.undoManager.undoActionName == Loc.string("ideas.undo.scene"))
        #expect(project.undoManager.undoActionName == projectSteps, "the project's history has no step for it")
        #expect(project.ideas.cards.map(\.id) == [id], "the card stays: it is an idea, the scene is new text")
        // ONE script undo step puts the text back, byte for byte.
        r.doc.controller.undoManager.undo()
        #expect(r.doc.controller.text == original && !r.doc.controller.undoManager.canUndo)
        r.doc.controller.undoManager.redo()
        #expect(r.doc.controller.text == expected)
    }

    @Test func toSceneNeedsAProjectAndACard() async throws {
        let loose = try await Self.ideasRig(member: false)
        defer { loose.finish() }
        let before = loose.doc.controller.text
        #expect(!loose.wc.ideasBoard.canEdit && !loose.wc.ideasBoard.canInsertScene)
        loose.wc.ideasBoard.beginDraft(.idea)
        #expect(loose.wc.ideasBoard.draftKind == nil, "a loose script has no ideas")
        loose.wc.ideasBoard.toScene("nothing")
        #expect(loose.doc.controller.text == before && !loose.doc.controller.undoManager.canUndo)
        // An unknown card changes nothing in a project either.
        let r = try await Self.ideasRig()
        defer { r.finish() }
        let text = r.doc.controller.text
        r.wc.ideasBoard.toScene("nothing")
        #expect(r.doc.controller.text == text && r.doc.session.view == .ideas)
    }

    // MARK: → Bible note

    @Test func toBibleNoteMakesAConceptSheetAndRemovesTheCardInOneProjectStep() async throws {
        let r = try await Self.ideasRig()
        defer { r.finish() }
        let project = try Self.project(r)
        let keep = try Self.addCard(r, "Another idea")
        let id = try Self.addCard(r, "The tag system\nJonas keeps a tag on every dead radio.")
        DocumentTests.settle()
        let cardsBefore = project.ideas.cards, bibleBefore = project.bible
        r.wc.ideasBoard.toBibleNote(id)
        DocumentTests.settle()
        #expect(project.ideas.cards.map(\.id) == [keep], "the card is removed: one home")
        let sheet = try #require(project.bible.entries.last)
        #expect(sheet.kind == .concept && sheet.name == "The tag system" && project.bible.entries.count == bibleBefore.entries.count + 1)
        #expect(sheet.fields["definition"] == "The tag system\nJonas keeps a tag on every dead radio.")
        #expect(r.doc.session.view == .bible && r.doc.session.bibleTab == .notes && r.doc.session.bibleSelection == sheet.id)
        #expect(project.undoManager.undoActionName == Loc.string("ideas.undo.note"))
        // ONE project undo step puts both back.
        project.undoManager.undo()
        DocumentTests.settle()
        #expect(project.ideas.cards == cardsBefore && project.bible == bibleBefore)
        project.undoManager.redo()
        DocumentTests.settle()
        #expect(project.ideas.cards.map(\.id) == [keep] && project.bible.entries.last?.name == "The tag system")
    }

    // MARK: Sparring

    @Test func nothingIsSentUntilARunButtonIsPressed() async throws {
        let r = try await Self.ideasRig([Self.sparItems(["Q?"])])
        defer { r.finish() }
        let id = try Self.addCard(r, "What if the pattern changes?", kind: .whatIf)
        r.wc.ideasBoard.ensureSelection()
        r.wc.ideasBoard.toggleSheet(id, sheet: "b-julie")
        r.wc.ideasBoard.beginEdit(try #require(r.wc.ideasBoard.card(id)))
        r.wc.ideasBoard.editText = "What if the pattern changes twice?"
        r.wc.ideasBoard.commitEdit()
        await r.wc.ideasBoard.refreshSources()
        DocumentTests.settle()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(r.stub.requests.isEmpty && r.wc.ideasBoard.requestsMade == 0, "adding, selecting, tagging and editing a card send nothing")
        #expect(r.doc.session.ideas.sparring.entries.isEmpty)
        // Without a key: it says so, nothing is sent.
        let keyless = try await Self.ideasRig([Self.sparItems(["Q?"])], withKey: false)
        defer { keyless.finish() }
        let k = try Self.addCard(keyless, "An idea")
        keyless.wc.ideasBoard.start(.questions, card: k)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(keyless.stub.requests.isEmpty && keyless.wc.ideasBoard.errors[.init(card: k, kind: .questions)] == Loc.string("ai.error.noKey"))
        // A loose script has no cards to spar about.
        let loose = try await Self.ideasRig([Self.sparItems(["Q?"])], member: false)
        defer { loose.finish() }
        loose.wc.ideasBoard.start(.questions, card: "x")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(loose.stub.requests.isEmpty)
    }

    @Test func eachKindRunsOnItsOwnAndTheResultIsCachedWithTheDateOfTheRun() async throws {
        let r = try await Self.ideasRig([Self.sparItems(["Who decides?", "Who films?"]), Self.sparItems(["Let it change off camera."])])
        defer { r.finish() }
        let id = try Self.addCard(r, "What if the pattern changes?", kind: .whatIf)
        let before = (Date().timeIntervalSince1970 * 1000).rounded(.down)
        await Self.spar(r, .questions, id)
        let entry = try #require(r.doc.session.ideas.sparring[id])
        #expect(entry.questions.items.map(\.text) == ["Who decides?", "Who films?"] && entry.questions.items.allSatisfy { $0.sources.isEmpty })
        #expect((entry.questions.analyzedAt ?? 0) >= before)
        #expect(entry.contradictions.analyzedAt == nil && entry.options.analyzedAt == nil, "the other kinds did not run")
        #expect(r.stub.requests.count == 1 && r.stub.requests[0].command == AiCommand.sparring && r.wc.ideasBoard.requestsMade == 1)
        await Self.spar(r, .options, id)
        #expect(r.doc.session.ideas.sparring[id]?.options.items.map(\.text) == ["Let it change off camera."])
        #expect(r.doc.session.ideas.sparring[id]?.questions == entry.questions, "a run touches its own list only")
        #expect(r.stub.requests.count == 2)
        // The sparring result is a cache: it never sits in the project's undo history.
        let project = try Self.project(r)
        #expect(project.undoManager.undoActionName == Loc.string("ideas.undo.add"))
    }

    @Test func theSparringRequestsProjectContextIsThePanelsByteForByte() async throws {
        let r = try await Self.ideasRig([Self.sparItems(["Q?"])])
        defer { r.finish() }
        let id = try Self.addCard(r, "What if the pattern changes?", kind: .whatIf)
        r.doc.setContextSwitch(.canon, on: false)
        await Self.spar(r, .questions, id)
        let message = try ContextWitness.userMessage(r)
        let sent = try #require(ContextWitness.context(in: message))
        let panel = try #require(r.wc.assistant.liveAssistantSees())
        #expect(sent == panel.text, "I-P8: what is sent is what the panel shows")
        #expect(sent.contains("Logline: A café where everyone is heard.") && !sent.contains("[Canon]"))
        #expect(sent.contains("[Ideas]") && sent.contains("- [whatIf] What if the pattern changes?"))
        #expect(message.contains("<idea kind=\"what-if\">\nWhat if the pattern changes?\n</idea>"))
    }

    @Test func aContradictionKeepsTheRealCitationDropsTheFabricatedOneAndCountsIt() async throws {
        let cite = { (quote: String) in "[{\"script\":\"s.fountain\",\"scene\":\"INT. CAFE - DAY\",\"quote\":\"\(quote)\"}]" }
        let answer = "{\"items\":[{\"text\":\"Julie never greets anyone.\",\"citations\":\(cite("Hi."))},{\"text\":\"Julie is mute.\",\"citations\":\(cite("She has never spoken."))}]}"
        let r = try await Self.ideasRig([answer])
        defer { r.finish() }
        let project = try Self.project(r)
        project.editCanon("canon.undo.accept") {
            $0.facts.append(CanonFact(id: "fact-julie", sheet: "b-julie", field: "voice", text: "Julie greets people.", sources: [SourceRef(script: "s.fountain", scene: "INT. CAFE - DAY", quote: "Hi.")], acceptedAt: 1))
            return true
        }
        let id = try Self.addCard(r, "What if Julie never speaks?", kind: .whatIf)
        let key = IdeasController.RunKey(card: id, kind: .contradictions)
        // Without a tagged sheet that has accepted canon there is nothing to check against: nothing is sent.
        r.wc.ideasBoard.start(.contradictions, card: id)
        #expect(r.stub.requests.isEmpty && r.wc.ideasBoard.errors[key] == Loc.string("ideas.spar.noCanon") && !r.wc.ideasBoard.isRunning(key))
        r.wc.ideasBoard.toggleSheet(id, sheet: "b-julie")
        DocumentTests.settle()
        await Self.spar(r, .contradictions, id)
        let list = try #require(project.ideas.sparring[id]?.contradictions)
        #expect(list.items.map(\.text) == ["Julie never greets anyone."])
        #expect(list.items[0].sources == [SourceRef(script: "s.fountain", scene: "INT. CAFE - DAY", quote: "Hi.")])
        #expect(r.wc.ideasBoard.dropped[key] == IdeasController.Dropped(tooLong: 0, uncited: 1))
        let message = try ContextWitness.userMessage(r)
        #expect(message.contains("<canon>\n[fact-julie] JULIE · voice: Julie greets people.\n  source: script=\"s.fountain\" scene=\"INT. CAFE - DAY\" quote=\"Hi.\""))
        #expect(message.contains("sheets=\"JULIE\""))
        // The source is found again in the text now (a click goes there).
        await r.wc.ideasBoard.refreshSources()
        let hit = try #require(r.wc.ideasBoard.resolved[CanonController.key(of: list.items[0].sources[0])])
        #expect(hit.scriptPath == "s.fountain" && hit.quote == "Hi.")
    }

    @Test func aTooLongItemIsDroppedAndCountedNeverCut() async throws {
        let long = String(repeating: "x", count: 301)
        let r = try await Self.ideasRig([Self.sparItems(["Short?", long, "Two\nlines"])])
        defer { r.finish() }
        let id = try Self.addCard(r, "An idea")
        await Self.spar(r, .questions, id)
        #expect(r.doc.session.ideas.sparring[id]?.questions.items.map(\.text) == ["Short?"])
        #expect(r.wc.ideasBoard.dropped[.init(card: id, kind: .questions)] == IdeasController.Dropped(tooLong: 2, uncited: 0))
        #expect(Loc.count("ideas.spar.dropped.long", 2) == "2 items dropped: too long for one line")
    }

    @Test func proseIsRefusedAfterOneRepairAndLeavesNoResult() async throws {
        let r = try await Self.ideasRig(["Here are three questions: who, what, when?", "Still prose."])
        defer { r.finish() }
        let id = try Self.addCard(r, "An idea")
        await Self.spar(r, .questions, id)
        let key = IdeasController.RunKey(card: id, kind: .questions)
        #expect(r.stub.requests.count == 2, "one repair")
        #expect(r.wc.ideasBoard.errors[key] == AssistantController.message(for: AssistantFailure.invalidResponse))
        #expect(r.doc.session.ideas.sparring.entries.isEmpty, "nothing is cached")
        // A later Run starts clean.
        #expect(!r.wc.ideasBoard.isRunning(key))
    }

    @Test func editingACardMarksItsResultsStaleAndNeverRunsThemAgain() async throws {
        let r = try await Self.ideasRig([Self.sparItems(["Q?"]), Self.sparItems(["Q2?"])])
        defer { r.finish() }
        let project = try Self.project(r)
        let ideas = r.wc.ideasBoard
        let id = try Self.addCard(r, "What if the pattern changes?", kind: .whatIf)
        await Self.spar(r, .questions, id)
        func stale() -> Bool { ideas.isStale(project.ideas.sparring[id]!.questions, of: ideas.card(id)!) }
        #expect(!stale())
        // A reorder is not an edit of the idea.
        ideas.move(id, to: .whatIf, slot: .end)
        #expect(!stale())
        ideas.beginEdit(try #require(ideas.card(id))); ideas.editText = "What if the pattern changes twice?"; ideas.commitEdit()
        DocumentTests.settle()
        #expect(stale(), "the card changed since")
        try? await Task.sleep(for: .milliseconds(150))
        #expect(r.stub.requests.count == 1, "never re-run by itself")
        #expect(project.ideas.sparring[id]?.questions.items.map(\.text) == ["Q?"], "the old result is still shown, dimmed")
        // Undoing the edit makes the result current again (the staleness is derived from the dates, no field).
        project.undoManager.undo()
        DocumentTests.settle()
        #expect(!stale())
        // Tags and the kind are part of the request too.
        ideas.toggleSheet(id, sheet: "b-marc")
        #expect(stale())
        await Self.spar(r, .questions, id)
        #expect(!stale() && project.ideas.sparring[id]?.questions.items.map(\.text) == ["Q2?"])
    }

    @Test func aCardEditedWhileTheModelWorksIsNewerThanTheResult() async throws {
        let r = try await Self.ideasRig([Self.sparItems(["Q?"])], delayMs: 200)
        defer { r.finish() }
        let ideas = r.wc.ideasBoard
        let id = try Self.addCard(r, "An idea")
        let key = IdeasController.RunKey(card: id, kind: .questions)
        ideas.start(.questions, card: id)
        await Self.until { ideas.isRunning(key) }
        try? await Task.sleep(for: .milliseconds(30))
        ideas.beginEdit(try #require(ideas.card(id))); ideas.editText = "An idea, changed meanwhile"; ideas.commitEdit()
        await Self.until { !ideas.isRunning(key) }
        try? await Task.sleep(for: .milliseconds(30))
        let list = try #require(r.doc.session.ideas.sparring[id]?.questions)
        let card = try #require(ideas.card(id))
        #expect(!list.items.isEmpty && ideas.isStale(list, of: card), "dated by the start of the run")
    }

    @Test func aStoppedRunLeavesNothingBehind() async throws {
        let r = try await Self.ideasRig([Self.sparItems(["Q?"])], delayMs: 400)
        defer { r.finish() }
        let ideas = r.wc.ideasBoard
        let id = try Self.addCard(r, "An idea")
        let key = IdeasController.RunKey(card: id, kind: .questions)
        ideas.start(.questions, card: id)
        await Self.until { ideas.isRunning(key) && ideas.requestsMade == 1 }
        ideas.cancel(key)
        try? await Task.sleep(for: .milliseconds(700))
        #expect(!ideas.isRunning(key) && r.doc.session.ideas.sparring.entries.isEmpty && ideas.errors[key] == nil)
    }

    @Test func theSparringCacheSurvivesAFlushAndIsNotPartOfAnUndo() async throws {
        let r = try await Self.ideasRig([Self.sparItems(["Q?"])])
        defer { r.finish() }
        let project = try Self.project(r)
        let id = try Self.addCard(r, "An idea")
        await Self.spar(r, .questions, id)
        // A later card edit and its undo do not take the cache with them.
        r.wc.ideasBoard.toggleSheet(id, sheet: "b-marc")
        DocumentTests.settle()
        project.undoManager.undo()
        DocumentTests.settle()
        #expect(project.ideas.sparring[id]?.questions.items.map(\.text) == ["Q?"])
        try Self.flushed(r)
        let loaded = ProjectStore.load(project.layout).set.ideas
        #expect(loaded == project.ideas && loaded.sparring[id]?.questions.items.map(\.text) == ["Q?"] && loaded.sparring[id]?.questions.analyzedAt != nil)
    }

    // MARK: Context tab and Canon search

    @Test func theContextTabsRelatedIdeasAreTheCardsTaggedWithTheScenesSheetsAndAClickShowsOne() async throws {
        let r = try await Self.ideasRig()
        defer { r.finish() }
        let julie = try Self.addCard(r, "About Julie", kind: .question)
        r.wc.ideasBoard.toggleSheet(julie, sheet: "b-julie")
        let marc = try Self.addCard(r, "About Marc")
        r.wc.ideasBoard.toggleSheet(marc, sheet: "b-marc")
        DocumentTests.settle()
        r.doc.session.view = .script
        r.doc.controller.setSelection(NSRange(location: 20, length: 0))  // in the café scene: JULIE is present
        r.wc.context.update(from: r.doc.session)
        let model = try #require(r.wc.context.model)
        #expect(model.ideas.map(\.id) == [julie] && model.ideas[0].names == ["JULIE"])
        r.doc.session.ideasKindFilter = .whatIf
        r.doc.session.ideasCollection = "Somewhere"
        r.wc.showIdea(julie)
        #expect(r.doc.session.view == .ideas && r.doc.session.ideasSelection == julie)
        #expect(r.doc.session.ideasKindFilter == .all && r.doc.session.ideasCollection == nil, "the card shows whatever the filters were")
        #expect(r.wc.ideasBoard.selectedCard?.id == julie)
    }

    @Test func theCanonSegmentsSearchFiltersTheProposalsByStatementAndSheetName() async throws {
        let r = try await Self.ideasRig()
        defer { r.finish() }
        let project = try Self.project(r)
        let source = SourceRef(script: "s.fountain", scene: "INT. CAFE - DAY", quote: "Hi.")
        project.setProposals([
            CanonProposal(id: "p1", sheetName: "JULIE", field: "voice", text: "Julie greets people.", sources: [source]),
            CanonProposal(id: "p2", sheetName: "MARC", field: "role", text: "Marc runs at night.", sources: [source]),
        ], analyzedAt: 5)
        let canon = r.wc.canonReview
        #expect(canon.visibleRows.map(\.id) == ["p1", "p2"])
        r.doc.session.bibleSearch = "RUNS"
        #expect(canon.visibleRows.map(\.id) == ["p2"])
        r.doc.session.bibleSearch = "julie"
        #expect(canon.visibleRows.map(\.id) == ["p1"])
        canon.filter = .conflicts
        #expect(canon.visibleRows.isEmpty, "the search narrows the filter")
        canon.filter = .all
        r.doc.session.bibleSearch = "zzz"
        #expect(canon.visibleRows.isEmpty && canon.rows.count == 2)
    }
}
