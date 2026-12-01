import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import FountainStore
import Foundation
import Testing

@testable import FountainEditor
@testable import FountainStudio

/// Plan step 8 through the real NSDocument and window controller: canon extraction and review. In THIS suite because it swaps
/// the process-wide AI service (serialised with the other assistant tests). Every answer comes from the in-process stub transport.
extension DocumentAssistantTests {
    // s.fountain (the member): INT. CAFE - DAY (JULIE "Hi.") and EXT. STREET - NIGHT (MARC "Run."). The bible has MARC and JULIE.
    static func fact(
        _ sheet: String, _ field: String, _ statement: String, quote: String, scene: String = "EXT. STREET - NIGHT", conflict: String? = nil
    ) -> String {
        let c = conflict.map { "\"\($0)\"" } ?? "null"
        return "{\"sheet\":\"\(sheet)\",\"field\":\"\(field)\",\"statement\":\"\(statement)\",\"quote\":\"\(quote)\",\"scene\":\"\(scene)\",\"conflictsWith\":\(c)}"
    }

    static func facts(_ items: [String]) -> String { "{\"facts\":[\(items.joined(separator: ","))]}" }

    /// One answer: a real fact about MARC, a fabricated quote, a fact about JULIE, a fact about a name nobody has, an unknown field.
    static let canonAnswer = facts([
        fact("MARC", "role", "Marc runs at night.", quote: "Run."),
        fact("MARC", "fears", "Marc fears the harbour.", quote: "He is afraid of the harbour."),
        fact("JULIE", "voice", "Julie greets people.", quote: "Hi.", scene: "INT. CAFE - DAY"),
        fact("LUC", "role", "Luc is a runner too.", quote: "Run."),
        fact("MARC", "hobby", "Marc collects stamps.", quote: "Run."),
    ])

    static func canonRig(_ answers: [String], delayMs: Int = 0, member: Bool = true) async throws -> Rig {
        let r = try await rig(answers, delayMs: delayMs, member: member)
        if member {
            try ContextWitness.fill(r.doc)
            await r.doc.projectSession?.reindexNow()
            await r.doc.session.analyzeNow(r.doc.controller.lex)
            try r.doc.projectSession?.flush()
        }
        return r
    }

    @MainActor static func runCanon(_ r: Rig) async {
        r.wc.canonReview.start()
        await until { !r.wc.canonReview.running && (r.wc.canonReview.report != nil || r.wc.canonReview.error != nil) }
        try? await Task.sleep(for: .milliseconds(30))
    }

    @MainActor static func project(_ r: Rig) throws -> ProjectSession { try #require(r.doc.projectSession) }

    static func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }

    @MainActor static func row(_ r: Rig, _ text: String) throws -> CanonRow {
        try #require(r.wc.canonReview.rows.first { $0.proposal.text == text })
    }

    /// Lets the run loop turn (each author action is its own undo group), then writes the project like a save.
    @MainActor static func flushed(_ r: Rig) throws {
        DocumentTests.settle()
        try r.doc.projectSession?.flush()
    }

    // MARK: Run

    @Test func aRunProposesVerifiedFactsDropsTheFabricatedQuoteAndCountsIt() async throws {
        let r = try await Self.canonRig([Self.canonAnswer])
        defer { r.finish() }
        await Self.runCanon(r)
        let canon = r.wc.canonReview
        #expect(canon.report?.droppedQuotes == 1 && canon.report?.chunks == 1 && canon.error == nil)
        #expect(canon.rows.map(\.proposal.text) == ["Marc runs at night.", "Julie greets people.", "Luc is a runner too."], "the unknown field is dropped too")
        let marc = try #require(canon.rows.first)
        #expect(marc.sheet?.name == "MARC" && !marc.isConflict)
        #expect(marc.proposal.sources == [SourceRef(script: "s.fountain", scene: "EXT. STREET - NIGHT", quote: "Run.")])
        #expect(r.stub.requests.count == 1 && r.stub.requests[0].command == AiCommand.canon && canon.requestsMade == 1)
        #expect(r.doc.session.canon.proposals.analyzedAt != nil, "the cache carries the date of the analysis")
        // Nothing was accepted by itself (I-P9).
        #expect(r.doc.session.canon.facts.isEmpty)
        #expect(Loc.count("canon.dropped", 1) == "1 proposal dropped: its quote is not in the scripts")
    }

    @Test func nothingIsSentUntilRunIsPressed() async throws {
        let r = try await Self.canonRig([Self.canonAnswer])
        defer { r.finish() }
        r.doc.session.view = .bible
        r.doc.session.bibleTab = .canon
        r.wc.canonReview.scope = .project
        r.wc.canonReview.ensureSelection()
        await r.wc.canonReview.refreshSources()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(r.stub.requests.isEmpty && r.wc.canonReview.requestsMade == 0 && r.doc.session.canon.proposals.items.isEmpty)
        // A loose script has no project to read.
        let loose = try await Self.canonRig([Self.canonAnswer], member: false)
        defer { loose.finish() }
        loose.wc.canonReview.start()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(loose.stub.requests.isEmpty && !loose.wc.canonReview.running)
        // Without a key: it says so, nothing is sent.
        let keyless = try await Self.rig([Self.canonAnswer], withKey: false, member: true)
        defer { keyless.finish() }
        keyless.wc.canonReview.start()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(keyless.stub.requests.isEmpty && keyless.wc.canonReview.error == Loc.string("ai.error.noKey"))
    }

    @Test func theRequestsProjectContextIsThePanelsByteForByte() async throws {
        let r = try await Self.canonRig([Self.canonAnswer])
        defer { r.finish() }
        r.doc.setContextSwitch(.canon, on: false)
        await Self.runCanon(r)
        let message = try ContextWitness.userMessage(r)
        let sent = try #require(ContextWitness.context(in: message))
        let panel = try #require(r.wc.assistant.liveAssistantSees())
        #expect(sent == panel.text, "I-P8: what is sent is what the panel shows")
        #expect(sent.contains("Logline: A café where everyone is heard.") && !sent.contains("[Canon]"))
        #expect(message.contains("<script path=\"s.fountain\">"))
        #expect(message.contains("Scenes: INT. CAFE - DAY | EXT. STREET - NIGHT"))
    }

    @Test func proposalsArePersistedAndReloaded() async throws {
        let r = try await Self.canonRig([Self.canonAnswer])
        defer { r.finish() }
        await Self.runCanon(r)
        let project = try Self.project(r)
        try Self.flushed(r)
        let loaded = ProjectStore.load(project.layout).set.canon
        #expect(loaded == project.canon && loaded.proposals.items.count == 3 && loaded.proposals.analyzedAt != nil)
        #expect(loaded.facts.isEmpty)
    }

    @Test func aCancelledRunLeavesNothingBehind() async throws {
        let r = try await Self.canonRig([Self.canonAnswer], delayMs: 400)
        defer { r.finish() }
        r.wc.canonReview.start()
        await Self.until { r.wc.canonReview.running && r.wc.canonReview.progress != nil }
        r.wc.canonReview.cancel()
        try? await Task.sleep(for: .milliseconds(700))
        #expect(!r.wc.canonReview.running && r.doc.session.canon.proposals.items.isEmpty && r.wc.canonReview.report == nil)
    }

    // MARK: Accept, Replace, Reject, remove: one undo step each, and the bytes come back

    @Test func acceptIsOneUndoStepRestoresCanonJsonAndNeverTouchesTheSheet() async throws {
        let r = try await Self.canonRig([Self.canonAnswer])
        defer { r.finish() }
        await Self.runCanon(r)
        let project = try Self.project(r)
        try Self.flushed(r)
        let canonBefore = Self.bytes(project.layout.canonFile), bibleBefore = Self.bytes(project.layout.bibleFile)
        #expect(canonBefore != nil && bibleBefore != nil)

        r.wc.canonReview.accept(try Self.row(r, "Marc runs at night."))
        try Self.flushed(r)
        let canonAfter = Self.bytes(project.layout.canonFile)
        #expect(canonAfter != canonBefore)
        let fact = try #require(project.canon.facts.first)
        #expect(fact.text == "Marc runs at night." && fact.field == "role" && fact.sheet == "b-marc" && fact.sources.count == 1)
        #expect(project.canon.proposals.items.count == 2)
        #expect(Self.bytes(project.layout.bibleFile) == bibleBefore, "I-P3: bible.json is byte for byte what it was")
        #expect(project.bible.entries.first { $0.id == "b-marc" }?.fields["role"] == "A runner.", "the sheet's own text is untouched")
        #expect(project.undoManager.undoActionName == Loc.string("canon.undo.accept"))

        DocumentTests.settle(); project.undoManager.undo(); try Self.flushed(r)
        #expect(Self.bytes(project.layout.canonFile) == canonBefore, "one undo step puts canon.json back")
        project.undoManager.redo(); try Self.flushed(r)
        #expect(Self.bytes(project.layout.canonFile) == canonAfter, "and redo brings the fact back")
    }

    @Test func anEditedStatementIsWhatIsAcceptedAndTheSourcesStayTheVerifiedOnes() async throws {
        let r = try await Self.canonRig([Self.canonAnswer])
        defer { r.finish() }
        await Self.runCanon(r)
        let canon = r.wc.canonReview
        let row = try Self.row(r, "Marc runs at night.")
        canon.beginEdit(row)
        #expect(canon.editingID == row.id && canon.editText == "Marc runs at night." && r.doc.session.bibleSelection == "b-marc")
        canon.editText = "Marc runs every night."
        canon.accept(row)
        let fact = try #require(try Self.project(r).canon.facts.first)
        #expect(fact.text == "Marc runs every night." && fact.sources == [SourceRef(script: "s.fountain", scene: "EXT. STREET - NIGHT", quote: "Run.")])
        #expect(canon.editingID == nil)
    }

    @Test func replaceIsOneUndoStepTheOldFactGoesAndTheNewOneComes() async throws {
        let answer = Self.facts([Self.fact("MARC", "role", "Marc never runs.", quote: "Run.", conflict: "fact-marc")])
        let r = try await Self.canonRig([answer])
        defer { r.finish() }
        let project = try Self.project(r)
        project.editCanon("canon.undo.accept") { canon in
            canon.facts.append(CanonFact(id: "fact-marc", sheet: "b-marc", field: "role", text: "Marc is a sprinter.", acceptedAt: 1))
            return true
        }
        await Self.runCanon(r)
        let row = try Self.row(r, "Marc never runs.")
        #expect(row.isConflict && row.existing?.text == "Marc is a sprinter.")
        try Self.flushed(r)
        let before = Self.bytes(project.layout.canonFile)

        DocumentTests.settle()
        r.wc.canonReview.accept(row)
        try Self.flushed(r)
        #expect(project.canon.facts.map(\.text) == ["Marc never runs."] && project.canon.proposals.items.isEmpty)
        #expect(project.undoManager.undoActionName == Loc.string("canon.undo.replace"))
        DocumentTests.settle(); project.undoManager.undo(); try Self.flushed(r)
        #expect(Self.bytes(project.layout.canonFile) == before)
        #expect(project.canon.facts.map(\.text) == ["Marc is a sprinter."] && project.canon.proposals.items.count == 1)
    }

    @Test func rejectIsRememberedByARerunAndIsOneUndoStep() async throws {
        let r = try await Self.canonRig([Self.canonAnswer, Self.canonAnswer])
        defer { r.finish() }
        await Self.runCanon(r)
        let project = try Self.project(r)
        try Self.flushed(r)

        r.wc.canonReview.reject(try Self.row(r, "Luc is a runner too."))
        try Self.flushed(r)
        #expect(project.canon.proposals.rejected.count == 1 && project.canon.proposals.rejected[0].count == 64)
        #expect(project.canon.proposals.items.count == 2 && project.canon.facts.isEmpty)
        #expect(project.undoManager.undoActionName == Loc.string("canon.undo.reject"))
        // Same stub answer again: the rejected fact does not come back.
        await Self.runCanon(r)
        #expect(r.stub.requests.count == 2)
        #expect(r.wc.canonReview.rows.map(\.proposal.text) == ["Marc runs at night.", "Julie greets people."])
        // One undo step: the proposal is back and the key is gone.
        DocumentTests.settle(); project.undoManager.undo(); try Self.flushed(r)
        #expect(project.canon.proposals.rejected.isEmpty)
    }

    @Test func aRerunAfterAnAcceptProposesNothingNewForThatFact() async throws {
        let r = try await Self.canonRig([Self.canonAnswer, Self.canonAnswer])
        defer { r.finish() }
        await Self.runCanon(r)
        r.wc.canonReview.accept(try Self.row(r, "Marc runs at night."))
        await Self.runCanon(r)
        #expect(r.wc.canonReview.rows.map(\.proposal.text) == ["Julie greets people.", "Luc is a runner too."])
        #expect(try Self.project(r).canon.facts.count == 1)
    }

    @Test func createSheetAndAcceptIsOneUndoStepForTheSheetAndTheFact() async throws {
        let r = try await Self.canonRig([Self.canonAnswer])
        defer { r.finish() }
        await Self.runCanon(r)
        let project = try Self.project(r)
        try Self.flushed(r)
        let canonBefore = Self.bytes(project.layout.canonFile), bibleBefore = Self.bytes(project.layout.bibleFile)
        let row = try Self.row(r, "Luc is a runner too.")
        #expect(row.sheet == nil && row.suggestedKind == .character)

        DocumentTests.settle()
        r.wc.canonReview.acceptCreating(row, kind: .character)
        try Self.flushed(r)
        let luc = try #require(project.bible.entries.first { $0.name == "LUC" })
        #expect(luc.kind == .character && luc.fields.entries.isEmpty)
        #expect(project.canon.facts.map(\.sheet) == [luc.id] && project.canon.facts[0].text == "Luc is a runner too.")
        #expect(project.undoManager.undoActionName == Loc.string("canon.undo.createAccept"))
        DocumentTests.settle(); project.undoManager.undo(); try Self.flushed(r)
        #expect(Self.bytes(project.layout.canonFile) == canonBefore && Self.bytes(project.layout.bibleFile) == bibleBefore)
        #expect(!project.bible.entries.contains { $0.name == "LUC" })
    }

    @Test func removingAnAcceptedFactIsOneUndoStep() async throws {
        let r = try await Self.canonRig([Self.canonAnswer])
        defer { r.finish() }
        await Self.runCanon(r)
        r.wc.canonReview.accept(try Self.row(r, "Marc runs at night."))
        let project = try Self.project(r)
        try Self.flushed(r)
        let accepted = Self.bytes(project.layout.canonFile)
        let id = try #require(project.canon.facts.first?.id)

        DocumentTests.settle()
        r.wc.canonReview.removeFact(id)
        try Self.flushed(r)
        #expect(project.canon.facts.isEmpty && project.undoManager.undoActionName == Loc.string("canon.undo.remove"))
        DocumentTests.settle(); project.undoManager.undo(); try Self.flushed(r)
        #expect(Self.bytes(project.layout.canonFile) == accepted)
    }

    // MARK: Sources (I-P7 display rule)

    @Test func aSourceThatNoLongerResolvesIsKeptAndFlaggedWhileAFoundOneOpensAtTheQuote() async throws {
        let r = try await Self.canonRig([Self.canonAnswer])
        defer { r.finish() }
        let project = try Self.project(r)
        let good = SourceRef(script: "s.fountain", scene: "EXT. STREET - NIGHT", quote: "Run.")
        let gone = SourceRef(script: "s.fountain", scene: "EXT. STREET - NIGHT", quote: "A line the author deleted.")
        project.editCanon("canon.undo.accept") { canon in
            canon.facts.append(CanonFact(id: "fact-a", sheet: "b-marc", field: "role", text: "Marc runs.", sources: [good, gone], acceptedAt: 1))
            return true
        }
        #expect(!r.wc.canonReview.sourcesChecked)
        await r.wc.canonReview.refreshSources()
        let canon = r.wc.canonReview
        #expect(canon.sourcesChecked)
        let hit = try #require(canon.resolved[CanonController.key(of: good)])
        #expect(hit.quoteOffset == (r.doc.controller.text as NSString).range(of: "Run.").location && hit.sceneNumber == "2")
        #expect(canon.resolved[CanonController.key(of: gone)] == nil, "flagged: the text no longer holds it")
        #expect(project.canon.facts.first?.sources == [good, gone], "and kept in canon.json")
        // The Context tab already reads the same facts and finds a source by its scene heading.
        let text = r.doc.controller.text as NSString
        r.doc.session.caretMoved(to: text.range(of: "Run.").location)
        r.wc.context.update(from: r.doc.session)
        let facts = try #require(r.wc.context.model?.canon)
        #expect(facts.map(\.text) == ["Marc runs."] && facts[0].sources.map { $0.scene != nil } == [true, true])
    }
}
