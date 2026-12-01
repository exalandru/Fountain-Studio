import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import Foundation
import Testing

@testable import FountainEditor
@testable import FountainStudio

/// Plan step 7 through the real NSDocument and window controller: Ask the universe. In THIS suite because it swaps the
/// process-wide AI service (serialised with the other assistant tests). Every answer comes from the in-process stub transport.
extension DocumentAssistantTests {
    static let otherScript = "INT. KITCHEN - NIGHT\n\nMARC\nRun faster than the tide.\n"

    /// A member script (s.fountain: JULIE / MARC scenes) beside `other.fountain` in the same project, indexed, the context filled.
    static func universeRig(_ answers: [String], withKey: Bool = true, member: Bool = true, delayMs: Int = 0) async throws -> Rig {
        let r = try await rig(answers, withKey: withKey, delayMs: delayMs, member: member)
        if member {
            try ContextWitness.fill(r.doc)
            let dir = r.url.deletingLastPathComponent()
            try Data(otherScript.utf8).write(to: dir.appendingPathComponent("other.fountain"))
            await r.doc.projectSession?.reindexNow()
            await r.doc.session.analyzeNow(r.doc.controller.lex)
        }
        return r
    }

    static let question = "Where does Marc run?"

    /// Claims: one cites this script, one the other script, one a quote the scripts do not hold.
    static let universeAnswer = """
        {"claims":[
        {"text":"Marc runs in the street at night.","citations":[{"script":"s.fountain","scene":"EXT. STREET - NIGHT","quote":"Run."}]},
        {"text":"He runs faster than the tide in the kitchen.","citations":[{"script":"other.fountain","scene":"INT. KITCHEN - NIGHT","quote":"Run faster than the tide."}]},
        {"text":"He runs to the harbour.","citations":[{"script":"s.fountain","scene":"EXT. STREET - NIGHT","quote":"I am running to the harbour."}]}
        ],"notFound":false}
        """

    @MainActor static func ask(_ r: Rig, _ q: String = question) async {
        let before = r.wc.ask.current?.id
        r.wc.ask.start(q)
        await until { !r.wc.ask.running && r.wc.ask.current?.question == q && r.wc.ask.current?.id != before }
        try? await Task.sleep(for: .milliseconds(30))
    }

    static func verified(_ r: Rig) -> VerifiedAnswer? {
        if case .answer(let a)? = r.wc.ask.current?.outcome { return a }
        return nil
    }

    // MARK: The answer

    @Test func aFabricatedQuoteIsDroppedAndCountedWhileTheTwoRealOnesStay() async throws {
        let r = try await Self.universeRig([Self.universeAnswer])
        defer { r.finish() }
        await Self.ask(r)
        let answer = try #require(Self.verified(r))
        #expect(answer.claims.map(\.text) == ["Marc runs in the street at night.", "He runs faster than the tide in the kitchen."])
        #expect(answer.dropped == 1 && !answer.notFound)
        #expect(answer.claims[0].citations[0].scriptPath == "s.fountain" && answer.claims[0].citations[0].quote == "Run.")
        #expect(answer.claims[1].citations[0].scriptPath == "other.fountain")
        let text = Self.otherScript as NSString
        #expect(answer.claims[1].citations[0].sceneOffset == text.range(of: "INT. KITCHEN - NIGHT").location)
        #expect(r.stub.requests.count == 1 && r.stub.requests[0].command == AiCommand.universe)
        #expect(r.wc.ask.requestsMade == 1)
        // The tag's tooltip lists what was sent.
        let entry = try #require(r.wc.ask.current)
        #expect(entry.passages.contains("[other.fountain · other · INT. KITCHEN - NIGHT]"))
        #expect(entry.passages.contains("[s.fountain · s · EXT. STREET - NIGHT]"))
        #expect(AnswerCard.sentHelp(entry.passages).hasPrefix(Loc.format("context.ask.sent", entry.passages.count)))
    }

    @Test func theRequestCarriesThePanelsContextByteForByteAndTheRetrievedPassages() async throws {
        let r = try await Self.universeRig([Self.universeAnswer])
        defer { r.finish() }
        await Self.ask(r)
        let message = try ContextWitness.userMessage(r)
        let sent = try #require(ContextWitness.context(in: message))
        let panel = try #require(r.wc.assistant.liveAssistantSees())
        #expect(sent == panel.text, "I-P8: what is sent is what the panel shows")
        #expect(sent.contains("Logline: A café where everyone is heard."))
        // The passages are in the request, each under its tag, with the question.
        #expect(message.contains("[s.fountain · s · EXT. STREET - NIGHT]\nEXT. STREET - NIGHT"))
        #expect(message.contains("[other.fountain · other · INT. KITCHEN - NIGHT]\nINT. KITCHEN - NIGHT"))
        #expect(message.contains("Question: \(Self.question)"))
        // The scene without a hit (the café) was not sent.
        #expect(!message.contains("[s.fountain · s · INT. CAFE - DAY]"))
    }

    @Test func aSwitchedOffPartIsAbsentFromTheAskRequest() async throws {
        let r = try await Self.universeRig([Self.universeAnswer])
        defer { r.finish() }
        r.doc.setContextSwitch(.brief, on: false)
        await Self.ask(r)
        let sent = try #require(ContextWitness.context(in: try ContextWitness.userMessage(r)))
        #expect(!sent.contains("[Brief]") && sent.contains("[Sheets]"))
        #expect(sent == r.wc.assistant.liveAssistantSees()?.text)
    }

    @Test func plainTextAfterTheRepairIsTheErrorStateNeverACitedCard() async throws {
        let r = try await Self.universeRig(["Marc runs in the street.", "Still prose, sorry."])
        defer { r.finish() }
        await Self.ask(r)
        #expect(r.stub.requests.count == 2, "one repair")
        #expect(r.wc.ask.current?.outcome == .failure(Loc.string("ai.error.invalidResponse")))
        #expect(Self.verified(r) == nil)
    }

    @Test func nothingInTheScriptsSharesAWordWithTheQuestionSoNothingIsSent() async throws {
        let r = try await Self.universeRig([Self.universeAnswer])
        defer { r.finish() }
        await Self.ask(r, "zzyzx qqqq?")
        #expect(r.stub.requests.isEmpty)
        #expect(Self.verified(r) == VerifiedAnswer())
        #expect(Self.verified(r)?.notFound == true)
    }

    @Test func everyClaimDroppedShowsNotFoundAndTheCount() async throws {
        let bogus = "{\"claims\":[{\"text\":\"Invented.\",\"citations\":[{\"script\":\"s.fountain\",\"scene\":\"EXT. STREET - NIGHT\",\"quote\":\"He swims to the harbour.\"}]}],\"notFound\":false}"
        let r = try await Self.universeRig([bogus])
        defer { r.finish() }
        await Self.ask(r)
        let a = try #require(Self.verified(r))
        #expect(a.claims.isEmpty && a.dropped == 1 && a.notFound)
        #expect(Loc.count("context.ask.dropped", 1).contains("1"))
    }

    // MARK: I7: only the button

    @Test func typingInTheFieldAndOpeningThePaletteSendNothing() async throws {
        let r = try await Self.universeRig([Self.universeAnswer])
        defer { r.finish() }
        r.wc.ask.draft = Self.question
        r.doc.session.inspectorTab = .context
        r.doc.session.paletteOpen = true
        r.doc.session.paletteQuery = "who has heard the pattern?"
        let sections = r.doc.session.paletteSections(query: r.doc.session.paletteQuery)
        let row = try #require(sections.first { $0.kind == .assistant }?.items.first)
        #expect(row.action == .ask("who has heard the pattern?"))
        try? await Task.sleep(for: .milliseconds(300))
        #expect(r.stub.requests.isEmpty && r.wc.ask.requestsMade == 0 && r.wc.ask.entries.isEmpty)
        // An empty field asks nothing, even when the button is pressed.
        r.wc.ask.draft = "   "
        r.wc.ask.start()
        #expect(r.stub.requests.isEmpty && !r.wc.ask.running)
    }

    @Test func theFieldsReturnSendsTheDraftAndClearsIt() async throws {
        let r = try await Self.universeRig([Self.universeAnswer])
        defer { r.finish() }
        r.wc.ask.draft = "  \(Self.question)  "
        r.wc.ask.start()
        await Self.until { !r.wc.ask.running && r.wc.ask.current != nil }
        #expect(r.wc.ask.draft.isEmpty && r.wc.ask.current?.question == Self.question)
        #expect(r.stub.requests.count == 1)
    }

    @Test func thePaletteRowShowsTheContextTabAndRunsTheAsk() async throws {
        let r = try await Self.universeRig([Self.universeAnswer])
        defer { r.finish() }
        r.doc.session.inspectorTab = .scene
        r.doc.session.showInspector = false
        r.wc.askUniverse(Self.question)
        #expect(r.doc.session.inspectorTab == .context && r.doc.session.showInspector && r.doc.session.view == .script)
        await Self.until { !r.wc.ask.running && r.wc.ask.current != nil }
        #expect(r.stub.requests.count == 1 && Self.verified(r)?.claims.count == 2)
    }

    @Test func aLooseScriptHasNoUniverseToAsk() async throws {
        let r = try await Self.universeRig([Self.universeAnswer], member: false)
        defer { r.finish() }
        #expect(!r.wc.ask.canAsk)
        r.wc.ask.start(Self.question)
        r.wc.askUniverse(Self.question)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(r.stub.requests.isEmpty && r.wc.ask.entries.isEmpty && !r.wc.ask.running)
        #expect(!r.doc.session.paletteSections(query: "who has heard the pattern?").contains { $0.kind == .assistant })
    }

    @Test func withoutAKeyNothingIsSentAndTheSettingsOpen() async throws {
        let r = try await Self.universeRig([Self.universeAnswer], withKey: false)
        defer { r.finish() }
        r.wc.ask.start(Self.question)
        #expect(r.stub.requests.isEmpty && !r.wc.ask.running)
        #expect(r.wc.ask.current?.outcome == .failure(Loc.string("ai.error.noKey")))
        #expect(SettingsWindowController.shared.state.pane == .assistant)
    }

    // MARK: Running, again, dismiss, memory

    @Test func aRunningAskCanBeCancelledAndKeepsNothing() async throws {
        let r = try await Self.universeRig([Self.universeAnswer], delayMs: 400)
        defer { r.finish() }
        r.wc.ask.start(Self.question)
        await Self.until { r.stub.requests.count == 1 }
        #expect(r.wc.ask.running && r.wc.ask.runningQuestion == Self.question)
        r.wc.ask.cancel()
        #expect(!r.wc.ask.running)
        try? await Task.sleep(for: .milliseconds(900))
        #expect(r.wc.ask.entries.isEmpty, "a cancelled ask leaves no answer: \(r.wc.ask.entries.map(\.outcome))")
    }

    @Test func runAgainReplacesTheAnswerAndDismissShowsThePreviousOne() async throws {
        let r = try await Self.universeRig([Self.universeAnswer, Self.universeAnswer, Self.universeAnswer])
        defer { r.finish() }
        await Self.ask(r, "Where does Marc run?")
        let first = try #require(r.wc.ask.current)
        r.wc.ask.runAgain()
        await Self.until { !r.wc.ask.running && r.stub.requests.count == 2 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(r.wc.ask.entries.count == 1, "the new answer replaced the old one")
        #expect(r.wc.ask.current?.id != first.id && r.wc.ask.current?.question == first.question)
        await Self.ask(r, "Who runs faster than the tide?")
        #expect(r.wc.ask.entries.count == 2)
        r.wc.ask.dismiss()
        #expect(r.wc.ask.entries.count == 1 && r.wc.ask.current?.question == "Where does Marc run?")
        r.wc.ask.dismiss()
        #expect(r.wc.ask.current == nil)
    }

    @Test func theLastTenAnswersAreKeptInMemoryAndNothingIsWrittenToDisk() async throws {
        let none = "{\"claims\":[],\"notFound\":true}"
        let r = try await Self.universeRig(Array(repeating: none, count: 12))
        defer { r.finish() }
        let dir = r.url.deletingLastPathComponent()
        try r.doc.projectSession?.flush()  // the fixture's own edits (Brief, sheets) are written first
        let before = try Self.snapshot(of: dir)
        for i in 0..<12 { await Self.ask(r, "Marc run number \(i)?") }
        #expect(r.wc.ask.entries.count == AskController.historyLimit)
        #expect(r.wc.ask.entries.first?.question == "Marc run number 2?" && r.wc.ask.current?.question == "Marc run number 11?")
        try r.doc.projectSession?.flush()
        #expect(try Self.snapshot(of: dir) == before, "an answer is never persisted")
    }

    /// Every file under `dir` with its bytes, so a write anywhere shows.
    static func snapshot(of dir: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let files = try #require(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in files where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            out[url.path] = try Data(contentsOf: url)
        }
        return out
    }

    // MARK: The text the ask reads

    @Test func theTextIsTheLiveTextOfAnOpenDocumentAndTheFileForTheOthers() async throws {
        let r = try await Self.universeRig([])
        defer { r.finish() }
        r.doc.controller.type("A live edit. ")
        let texts = await r.wc.ask.gatherTexts()
        #expect(texts.map(\.path) == ["other.fountain", "s.fountain"] || texts.map(\.path) == ["s.fountain", "other.fountain"])
        let mine = try #require(texts.first { $0.path == "s.fountain" })
        #expect(mine.text == r.doc.controller.text && mine.text.contains("A live edit."))
        #expect(try #require(texts.first { $0.path == "other.fountain" }).text == Self.otherScript)
        // Disk is untouched by the live edit (the file is still the saved one).
        #expect(try String(contentsOf: r.url, encoding: .utf8) == DocumentBibleTests.script)
    }
}
