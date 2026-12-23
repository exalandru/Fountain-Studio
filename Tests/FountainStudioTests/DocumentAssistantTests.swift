import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import Foundation
import Testing

@testable import FountainEditor
@testable import FountainStudio

/// Step 9 through the real NSDocument and the window controller: the selection tools replace text in ONE undo step,
/// the findings are kept in `script.json`, the quote is selected in the script, nothing starts by itself (I7).
/// Every answer comes from an in-process stub transport; a request that reaches it is recorded, none goes anywhere else.
@MainActor
@Suite(.serialized) struct DocumentAssistantTests {
    /// What the stub answers next (the content of the model's message).
    final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var next: [String]
        var delayMs = 0
        init(_ answers: [String]) { next = answers }
        func take() -> String { lock.lock(); defer { lock.unlock() }; return next.isEmpty ? "" : next.removeFirst() }
    }

    /// The answer as a provider streams it: many small deltas.
    nonisolated static func frames(_ answer: String) -> String {
        var out = ""
        var piece = ""
        func flush() { out += "data: {\"choices\":[{\"delta\":{\"content\":\(compactJSON(.string(piece)))}}]}\n\n"; piece = "" }
        for ch in answer { piece.append(ch); if piece.count == 8 { flush() } }
        if !piece.isEmpty { flush() }
        return out + "data: [DONE]\n\n"
    }

    struct Rig {
        var doc: FountainDocument
        var wc: DocumentWindowController
        var url: URL
        var stub: StubTransport
        var keys: AiKeys

        /// Ends the test's document: no pending change, so no autosave can come back later and raise a modal alert
        /// (it would freeze the whole test process), and the window is gone.
        @MainActor func finish() {
            wc.assistant.cancelAll()
            SettingsWindowController.shared.window?.close()
            doc.updateChangeCount(.changeCleared)
            wc.window?.close()
            doc.close()
        }
    }

    static func rig(_ answers: [String], withKey: Bool = true, delayMs: Int = 0, member: Bool = false, seed: Bool = false) async throws -> Rig {
        let dir = try DocumentTests.scratch()
        let (doc, url) = try await DocumentBibleTests.make(dir, seed: seed, member: member)
        doc.makeWindowControllers()
        let wc = try #require(doc.shellWindowController)
        let script = Script(answers)
        let stub = StubTransport { plan, _ in
            // The connection test is a non-streaming round trip.
            if plan.body?.contains("\"stream\":false") == true { return .json("{\"model\":\"stub-model\"}") }
            let text = frames(script.take())
            return .sse(text, pieces: max(1, text.components(separatedBy: "\n\n").count - 1), delayMs: delayMs)
        }
        let suite = "io.fountainstudio.tests.assistant.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let keys = AiKeys(store: MemoryKeyStore())
        if withKey { keys.set("TEST-KEY-NOT-REAL", for: "openai") }
        AiRuntime.replace(with: AiService(client: AiClient(transport: stub), profiles: AiProfileStore(defaults: defaults), keys: keys))
        return Rig(doc: doc, wc: wc, url: url, stub: stub, keys: keys)
    }

    static func until(_ what: @MainActor () -> Bool) async {
        for _ in 0..<250 { if what() { return }; try? await Task.sleep(for: .milliseconds(20)) }
    }

    static func select(_ text: String, in doc: FountainDocument) -> NSRange {
        let r = (doc.controller.text as NSString).range(of: text)
        doc.controller.setSelection(r)
        return r
    }

    // MARK: Selection tools

    @Test func aSynonymReplacesTheSelectionInOneUndoStep() async throws {
        let r = try await Self.rig(["{\"suggestions\":[\"Hello\",\"Hey\",\"Hi there\"]}"])
        defer { r.finish() }
        let original = r.doc.controller.text
        let range = Self.select("Hi.", in: r.doc)
        r.wc.assistant.openTool(.synonyms)
        let tool = try #require(r.wc.assistant.tool)
        await Self.until { !tool.busy && !tool.results.isEmpty }
        #expect(tool.results == ["Hello", "Hey", "Hi there"])
        #expect(r.stub.requests.count == 1)
        #expect(r.stub.requests[0].command == AiCommand.synonyms)
        let body = r.stub.requests[0].plan.body ?? ""
        #expect(body.contains("Hi."))
        // The key goes in the header only.
        #expect(!body.contains("TEST-KEY") && !r.stub.requests[0].plan.url.contains("TEST-KEY"))

        DocumentBibleTests.step()
        #expect(r.wc.assistant.replace(with: "Hey", actionName: "Replace with Synonym"))
        #expect(r.doc.controller.text == (original as NSString).replacingCharacters(in: range, with: "Hey"))
        #expect(r.wc.assistant.tool == nil)
        DocumentBibleTests.undo(r.doc)
        #expect(r.doc.controller.text == original)
        DocumentBibleTests.redo(r.doc)
        #expect(r.doc.controller.text == (original as NSString).replacingCharacters(in: range, with: "Hey"))
    }

    /// A transport whose answer is released by the test, piece by piece: what the author sees mid-stream can be asserted.
    final class GatedTransport: AiTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
        private var count = 0
        var sent: Int { lock.lock(); defer { lock.unlock() }; return count }
        func send(_ plan: RequestPlan, command: String) async throws -> TransportResponse {
            let (stream, c) = AsyncThrowingStream<Data, Error>.makeStream()
            register(c)
            return TransportResponse(status: 200, headers: ["content-type": "text/event-stream"], body: stream)
        }
        private func register(_ c: AsyncThrowingStream<Data, Error>.Continuation) { lock.lock(); continuation = c; count += 1; lock.unlock() }
        func yield(_ text: String) { lock.lock(); let c = continuation; lock.unlock(); c?.yield(Data(Self.frame(text).utf8)) }
        func finish() { lock.lock(); let c = continuation; lock.unlock(); c?.yield(Data("data: [DONE]\n\n".utf8)); c?.finish() }
        static func frame(_ text: String) -> String { "data: {\"choices\":[{\"delta\":{\"content\":\(compactJSON(.string(text)))}}]}\n\n" }
    }

    @Test func aRewriteIsStreamedThenAcceptedInOneUndoStep() async throws {
        let r = try await Self.rig([])
        defer { r.finish() }
        let gate = GatedTransport()
        AiRuntime.replace(with: AiService(client: AiClient(transport: gate), profiles: AiProfileStore(defaults: UserDefaults(suiteName: "io.fountainstudio.tests.gate.\(UUID().uuidString)")!), keys: r.keys))
        let original = r.doc.controller.text
        let range = Self.select("Hi.", in: r.doc)
        r.wc.assistant.openTool(.rewrite)
        let tool = try #require(r.wc.assistant.tool)
        await Self.until { gate.sent == 1 }
        // Half of the first variant has arrived: the proposal shows it, the popover is still working.
        gate.yield("{\"variants\":[\"Hello th")
        await Self.until { tool.preview == "Hello th" }
        #expect(tool.preview == "Hello th")
        #expect(tool.busy && tool.phase == .answering && tool.results.isEmpty)
        gate.yield("ere.\",\"Good day.\",\"Well, hello.\"]}")
        await Self.until { tool.preview == "Hello there." }
        #expect(tool.preview == "Hello there.")
        gate.finish()
        await Self.until { !tool.busy && tool.results.count == 3 }
        #expect(tool.results == ["Hello there.", "Good day.", "Well, hello."])
        #expect(tool.preview == "Hello there.")
        #expect(gate.sent == 1)
        tool.chosen = 1
        DocumentBibleTests.step()
        #expect(r.wc.assistant.replace(with: tool.results[tool.chosen], actionName: "Replace with Rewrite"))
        #expect(r.doc.controller.text == (original as NSString).replacingCharacters(in: range, with: "Good day."))
        DocumentBibleTests.undo(r.doc)
        #expect(r.doc.controller.text == original)
    }

    @Test func aRejectedRewriteChangesNothing() async throws {
        let r = try await Self.rig(["{\"variants\":[\"A one.\",\"A two.\",\"A three.\"]}"])
        defer { r.finish() }
        let original = r.doc.controller.text
        _ = Self.select("Hi.", in: r.doc)
        r.wc.assistant.openTool(.rewrite)
        let tool = try #require(r.wc.assistant.tool)
        await Self.until { !tool.busy && tool.results.count == 3 }
        r.wc.assistant.closeTool()
        #expect(r.wc.assistant.tool == nil)
        #expect(r.doc.controller.text == original)
        #expect(r.doc.isDocumentEdited == false)
    }

    @Test func aReplacementIsRefusedWhenTheTextMovedUnderTheSelection() async throws {
        let r = try await Self.rig(["{\"suggestions\":[\"Hello\"]}"])
        defer { r.finish() }
        _ = Self.select("Hi.", in: r.doc)
        r.wc.assistant.openTool(.synonyms)
        let tool = try #require(r.wc.assistant.tool)
        await Self.until { !tool.busy && !tool.results.isEmpty }
        // The author types before the phrase while the popover is open.
        r.doc.controller.setSelection(NSRange(location: 0, length: 0))
        r.doc.controller.type("XX")
        let moved = r.doc.controller.text
        #expect(r.wc.assistant.replace(with: "Hello", actionName: "x") == false)
        #expect(r.doc.controller.text == moved)
        #expect(r.doc.session.statusMessage == Loc.string("assistant.stale"))
    }

    @Test func askStreamsAnAnswerAndLeavesTheScriptAlone() async throws {
        let r = try await Self.rig(["  The line is flat.  "])
        defer { r.finish() }
        let original = r.doc.controller.text
        _ = Self.select("Run.", in: r.doc)
        r.wc.assistant.openTool(.ask)
        let tool = try #require(r.wc.assistant.tool)
        // Ask waits for a question: nothing was sent by opening it.
        #expect(r.stub.requests.isEmpty)
        tool.question = "Why is this flat?"
        tool.run()
        await Self.until { !tool.busy && !tool.preview.isEmpty }
        #expect(tool.preview == "The line is flat.")
        #expect(r.stub.requests.count == 1 && r.stub.requests[0].command == AiCommand.ask)
        #expect(r.stub.requests[0].plan.body?.contains("Why is this flat?") == true)
        #expect(r.doc.controller.text == original)
    }

    // MARK: I7: nothing starts by itself, nothing leaves without a key

    @Test func openingTypingAndSelectingNeverSendAnything() async throws {
        let r = try await Self.rig([])
        defer { r.finish() }
        _ = Self.select("Hi.", in: r.doc)
        r.wc.selectionChanged()
        r.doc.controller.type("a")
        r.wc.perform(.showAssistant)
        r.doc.session.inspectorTab = .assistant
        await r.doc.session.analyzeNow(r.doc.controller.lex)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(r.stub.requests.isEmpty)
    }

    @Test func anAnalysisWithoutAKeySendsNothingAndOpensTheSettings() async throws {
        let r = try await Self.rig([], withKey: false)
        defer { r.finish() }
        r.wc.assistant.start(.coherence)
        #expect(r.stub.requests.isEmpty)
        #expect(SettingsWindowController.shared.state.pane == .ai)
        #expect(SettingsWindowController.shared.window?.isVisible == true)
        #expect(r.wc.assistant.run(.coherence).error == Loc.string("ai.error.noKey"))
    }

    // MARK: Findings

    static let findings = """
        {"items":[{"type":"continuity","severity":"major","description":"Marc runs but Julie said nothing.","references":[{"sceneNumber":"2","heading":"EXT. STREET - NIGHT","quote":"Run."},{"sceneNumber":"1","heading":"INT. CAFE - DAY","quote":"Hi."}],"suggestion":"Cut one."},{"type":"dialogue","severity":"info","description":"Both lines are short.","references":[],"suggestion":""}]}
        """

    @Test func findingsAreKeptInTheCompanionFolderAndComeBack() async throws {
        let r = try await Self.rig([Self.findings])
        defer { r.finish() }
        r.wc.assistant.start(.coherence)
        await Self.until { !r.wc.assistant.isRunning(.coherence) }
        let items = r.doc.session.assistant.inconsistencies.items
        #expect(items.count == 2)
        #expect(items[0].references.map(\.sceneNumber) == ["2", "1"])
        #expect(r.doc.session.assistant.inconsistencies.analyzedAt != nil)
        #expect(r.stub.requests.count == 1 && r.stub.requests[0].command == AiCommand.coherence)
        #expect(r.doc.isDocumentEdited)

        try DocumentBibleTests.save(r.doc, r.url)
        let project = r.url.deletingLastPathComponent().appendingPathComponent("s.fountainstudio/script.json")
        let json = try String(contentsOf: project, encoding: .utf8)
        #expect(json.contains("\"inconsistencies\""))
        #expect(json.contains("Marc runs but Julie said nothing."))
        #expect(!json.contains("TEST-KEY"))

        // Dismissing a finding is kept too.
        r.wc.assistant.setStatus(.ignored, of: items[1].id, in: .coherence)
        #expect(r.doc.session.assistant.inconsistencies.items.map(\.status) == [.open, .ignored])

        let reopened = try FountainDocument(contentsOf: r.url, ofType: DocumentBibleTests.type)
        defer { reopened.updateChangeCount(.changeCleared); reopened.close() }
        #expect(reopened.session.assistant.inconsistencies.items.count == 2)
        #expect(reopened.session.assistant.inconsistencies.items[0].description == "Marc runs but Julie said nothing.")
    }

    @Test func clickingAFindingSelectsItsQuotedPassage() async throws {
        let r = try await Self.rig([Self.findings])
        defer { r.finish() }
        await r.doc.session.analyzeNow(r.doc.controller.lex)
        r.wc.assistant.start(.coherence)
        await Self.until { !r.wc.assistant.isRunning(.coherence) }
        let item = try #require(r.doc.session.assistant.inconsistencies.items.first)
        r.wc.assistant.reveal(item.references[0], findingID: item.id)
        let ns = r.doc.controller.text as NSString
        #expect(ns.substring(with: r.doc.controller.textView.selectedRange()) == "Run.")
        #expect(r.wc.assistant.selectedFinding == item.id)
        // The other chip goes to the other scene.
        r.wc.assistant.reveal(item.references[1], findingID: item.id)
        #expect(ns.substring(with: r.doc.controller.textView.selectedRange()) == "Hi.")
    }

    @Test func anAnswerThatArrivesAfterTheScriptChangedIsNotKept() async throws {
        let r = try await Self.rig([Self.findings], delayMs: 80)
        defer { r.finish() }
        r.wc.assistant.start(.coherence)
        try? await Task.sleep(for: .milliseconds(60))
        r.doc.controller.setSelection(NSRange(location: 0, length: 0))
        r.doc.controller.type("Z")
        await Self.until { !r.wc.assistant.isRunning(.coherence) }
        #expect(r.doc.session.assistant.inconsistencies.items.isEmpty)
        #expect(r.doc.session.statusMessage == Loc.string("assistant.stale"))
    }

    @Test func anUnusableAnswerIsReportedAndKeepsNothing() async throws {
        let r = try await Self.rig(["I could not find anything wrong, sorry."])
        defer { r.finish() }
        r.wc.assistant.start(.coherence)
        await Self.until { !r.wc.assistant.isRunning(.coherence) }
        #expect(r.wc.assistant.run(.coherence).error == Loc.string("ai.error.invalidResponse"))
        #expect(r.doc.session.assistant.inconsistencies.items.isEmpty)
    }

    @Test func cancellingARunStopsItAndSavesNothing() async throws {
        let r = try await Self.rig([Self.findings], delayMs: 200)
        defer { r.finish() }
        r.wc.assistant.start(.coherence)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(r.wc.assistant.isRunning(.coherence))
        r.wc.assistant.cancel(.coherence)
        #expect(!r.wc.assistant.isRunning(.coherence))
        try? await Task.sleep(for: .milliseconds(400))
        #expect(r.doc.session.assistant.inconsistencies.items.isEmpty)
    }

    // MARK: Names, Bible

    @Test func aNameIdeaRenamesEveryCueInOneUndoStep() async throws {
        let r = try await Self.rig(["{\"suggestions\":[\"Odile\",\"Inès\"]}"])
        defer { r.finish() }
        let original = r.doc.controller.text
        await r.doc.session.analyzeNow(r.doc.controller.lex)
        r.wc.assistant.nameCharacter = "JULIE"
        r.wc.assistant.start(.names)
        await Self.until { !r.wc.assistant.isRunning(.names) }
        #expect(r.wc.assistant.nameIdeas == ["Odile", "Inès"])
        DocumentBibleTests.step()
        r.wc.assistant.rename("JULIE", to: "ODILE")
        #expect(r.doc.controller.text == original.replacingOccurrences(of: "JULIE", with: "ODILE"))
        DocumentBibleTests.undo(r.doc)
        #expect(r.doc.controller.text == original)
    }

    @Test func aBibleDraftFillsOnlyTheEmptyFieldsInOneUndoStep() async throws {
        let r = try await Self.rig(["{\"fields\":{\"role\":\"A regular.\",\"wants\":\"Quiet.\",\"voice\":\"Terse.\"}}"], member: true)
        defer { r.finish() }
        await r.doc.session.analyzeNow(r.doc.controller.lex)
        let id = try #require(r.doc.createBibleEntry(kind: .character, name: "Julie"))
        DocumentBibleTests.step()
        r.doc.setBibleField(id, field: "wants", text: "Her own words.")
        DocumentBibleTests.step()
        r.wc.assistant.draftBible(id)
        await Self.until { r.wc.assistant.bibleDrafts[id]?.running != true }
        let entry = try #require(r.doc.session.bible.entries.first { $0.id == id })
        #expect(entry.fields["role"] == "A regular.")
        #expect(entry.fields["wants"] == "Her own words.")
        #expect(entry.fields["voice"] == "Terse.")
        #expect(entry.draftedAt != nil)
        #expect(r.stub.requests.count == 1 && r.stub.requests[0].command == AiCommand.bible)
        DocumentBibleTests.undoBible(r.doc)
        let undone = try #require(r.doc.session.bible.entries.first { $0.id == id })
        #expect(undone.fields["role"] == nil && undone.fields["wants"] == "Her own words.")
    }

    @Test func aBibleDraftForANameTheScriptNeverMentionsAsksNothing() async throws {
        let r = try await Self.rig([], member: true)
        defer { r.finish() }
        await r.doc.session.analyzeNow(r.doc.controller.lex)
        let id = try #require(r.doc.createBibleEntry(kind: .character, name: "Nobody"))
        r.wc.assistant.draftBible(id)
        await Self.until { r.wc.assistant.bibleDrafts[id]?.running != true }
        #expect(r.stub.requests.isEmpty)
        #expect(r.wc.assistant.bibleDrafts[id]?.error == Loc.format("bible.draftNoContext", "Nobody"))
    }

    // MARK: The bible in the assistant's context (plan Q2)

    /// `newNameIdeas` is the assistant request that reads the bible's sheet names (so it does not propose a name that exists).
    /// It reads the PROJECT's bible for a member and nothing for a loose script, whatever its own companion holds.
    @Test func aMembersAssistantContextHoldsAProjectSheetAndALooseScriptsHoldsNone() async throws {
        let member = try await Self.rig(["{\"suggestions\":[\"Odile\"]}"], member: true)
        defer { member.finish() }
        await member.doc.session.analyzeNow(member.doc.controller.lex)
        _ = try #require(member.doc.createBibleEntry(kind: .character, name: "ZOELIE"))
        _ = try await member.wc.assistant.newNameIdeas(style: .common)
        let body = member.stub.requests.last?.plan.body ?? ""
        #expect(body.contains("ZOELIE"), "a project sheet is in the request")

        // A loose script whose companion holds the sheet "ALICE": nothing of it reaches the request.
        let loose = try await Self.rig(["{\"suggestions\":[\"Odile\"]}"], seed: true)
        defer { loose.finish() }
        await loose.doc.session.analyzeNow(loose.doc.controller.lex)
        #expect(loose.doc.companions.bible.entries.map(\.name) == ["ALICE"] && loose.doc.session.bible.entries.isEmpty)
        _ = try await loose.wc.assistant.newNameIdeas(style: .common)
        let looseBody = loose.stub.requests.last?.plan.body ?? ""
        #expect(!looseBody.isEmpty && !looseBody.contains("ALICE") && !looseBody.contains("ZOELIE"))
        // The draft of a sheet cannot start for a loose script: there is no sheet.
        loose.wc.assistant.draftBible("bib-1")
        #expect(loose.wc.assistant.bibleDrafts["bib-1"] == nil && loose.stub.requests.count == 1)
    }

    // MARK: Settings pane

    @Test func everyProviderLogoLoadsFromTheBundle() {
        for kind in ProviderKind.allCases where kind != .local {
            let image = ProviderIcons.file(kind).flatMap { ProviderIcons.image(named: $0) }
            #expect(image?.isValid == true && image?.size == NSSize(width: 16, height: 16), "\(kind)")
        }
        // Drawn, not only loaded: the system's SVG reader silently drops a path it cannot parse (compact arc flags).
        for name in ["openai", "anthropic", "gemini", "mistral", "ollama", "elevenlabs"] {
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            ProviderIcons.image(named: name)?.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
            NSGraphicsContext.restoreGraphicsState()
            var inked = 0
            for x in 0..<32 { for y in 0..<32 where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { inked += 1 } }
            #expect(inked > 100, "\(name): \(inked) pixels of 1024")
        }
        #expect(ProviderIcons.image(named: "elevenlabs") != nil)
    }

    @Test func theSettingsStoreAtOnceTheKeyInTheKeychainStoreAndTheTestUsesTheStub() async throws {
        let r = try await Self.rig(["ok"], withKey: false)
        defer { r.finish() }
        let model = AssistantSettingsModel()
        model.setProvider(.anthropic)
        #expect(model.profile.baseUrl == "https://api.anthropic.com" && model.profile.model == "claude-opus-5")
        model.edit { $0.reasoningEnabled = true; $0.reasoningEffort = .high }
        model.keyDraft = "TEST-KEY-NOT-REAL"
        model.saveKey()
        #expect(model.hasKey && model.keyDraft.isEmpty)
        #expect(r.keys.key(for: "anthropic") == "TEST-KEY-NOT-REAL")
        // The profile, not the key, is what UserDefaults holds.
        let stored = AiRuntime.service.profiles.load()
        #expect(stored.active.provider == .anthropic && stored.active.reasoningEffort == .high)
        #expect(!compactJSON(stored.toJSON()).contains("TEST-KEY"))
        model.testConnection()
        await Self.until { model.test != .testing }
        if case .connected(let name, _) = model.test { #expect(name == "stub-model") } else { Issue.record("expected a connection, got \(model.test)") }
        #expect(r.stub.requests.count == 1 && r.stub.requests[0].command == "ai.testConnection")
        #expect(r.stub.requests[0].plan.headers["x-api-key"] == "TEST-KEY-NOT-REAL")
    }
}
