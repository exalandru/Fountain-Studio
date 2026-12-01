import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import FountainStore
import Foundation
import Testing

@testable import FountainEditor
@testable import FountainStudio

/// Plan step 6 through the real NSDocument and window controller. The I-P8 witness: for every assistant command, the context
/// inside the request that reaches the STUB transport is, byte for byte, what the "What the assistant sees" panel model shows
/// for the same state; a switched-off part is absent from the request; a loose script sends no project. Brief / World /
/// relations edits: one undo step each, written at flush. Nothing here can reach a network: every answer comes from an
/// in-process stub transport.
/// The helpers of the I-P8 witness (a project filled with content, the commands run the way the author runs them, the
/// request read back from the stub transport).
@MainActor
enum ContextWitness {
    /// A member script with a bible (MARC first, JULIE second: the script's scene names JULIE), a Brief and a world rule.
    static func fill(_ doc: FountainDocument) throws {
        let project = try #require(doc.projectSession)
        var marc = OrderedMap<String>(); marc["role"] = "A runner."
        var julie = OrderedMap<String>(); julie["role"] = "A regular at the café."
        project.editBible("bible.undo.add") { bible in
            bible.entries = [
                BibleEntry(id: "b-marc", kind: .character, name: "MARC", fields: marc),
                BibleEntry(id: "b-julie", kind: .character, name: "JULIE", fields: julie, relations: [BibleRelation(target: "b-marc", text: "Her brother")]),
            ]
            return true
        }
        project.editManifest("brief.undo.logline") { BriefEdits.setLogline(&$0, "A café where everyone is heard.") }
        project.editManifest("brief.undo.tone.add") { BriefEdits.addTone(&$0, "Warm") }
        project.editWorld("world.undo.rule.add") { WorldEdits.addRule(&$0, text: "Nobody lies in the café.", id: "r1") }
    }

    /// The user message of request `index` as it left the app (through the stub transport), and the context inside it.
    static func userMessage(_ r: DocumentAssistantTests.Rig, _ index: Int = 0) throws -> String {
        let body = try #require(r.stub.requests[index].plan.body)
        let json = try #require(try JSONValue.parse(body).objectValue)
        return try #require(json["messages"]?.arrayValue?.last?.objectValue?["content"]?.stringValue)
    }

    static func context(in message: String) -> String? {
        guard message.hasPrefix("<project>\n"), let end = message.range(of: "\n</project>\n\n") else { return nil }
        return String(message[message.index(message.startIndex, offsetBy: "<project>\n".count)..<end.lowerBound])
    }

    static func rig(_ answer: String, member: Bool = true) async throws -> DocumentAssistantTests.Rig {
        let r = try await DocumentAssistantTests.rig([answer, answer], member: member)
        if member { try fill(r.doc) }
        await r.doc.session.analyzeNow(r.doc.controller.lex)
        _ = DocumentAssistantTests.select("Hi.", in: r.doc)
        return r
    }

    enum Command: CaseIterable { case synonyms, rewrite, ask, names, voice, coherence, repetitions, bibleDraft }

    /// Starts `command` the way the author does and waits for its request to reach the stub.
    static func run(_ command: Command, _ r: DocumentAssistantTests.Rig) async throws {
        let before = r.stub.requests.count
        switch command {
        case .synonyms, .rewrite, .ask:
            _ = DocumentAssistantTests.select("Hi.", in: r.doc)
            r.wc.assistant.openTool(command == .synonyms ? .synonyms : (command == .rewrite ? .rewrite : .ask))
            let tool = try #require(r.wc.assistant.tool)
            if command == .ask { tool.question = "Why is she curt?"; tool.run() }
            await DocumentAssistantTests.until { !tool.busy && r.stub.requests.count > before }
            r.wc.assistant.closeTool()
        case .names:
            r.wc.assistant.nameCharacter = "JULIE"
            r.wc.assistant.start(.names)
            await DocumentAssistantTests.until { !r.wc.assistant.isRunning(.names) }
        case .voice:
            r.wc.assistant.voiceCharacter = "JULIE"
            r.wc.assistant.start(.voice)
            await DocumentAssistantTests.until { !r.wc.assistant.isRunning(.voice) }
        case .coherence:
            r.wc.assistant.start(.coherence)
            await DocumentAssistantTests.until { !r.wc.assistant.isRunning(.coherence) }
        case .repetitions:
            r.wc.assistant.start(.repetitions)
            await DocumentAssistantTests.until { !r.wc.assistant.isRunning(.repetitions) }
        case .bibleDraft:
            r.wc.assistant.draftBible("b-julie")
            await DocumentAssistantTests.until { r.wc.assistant.bibleDrafts["b-julie"]?.running != true }
        }
        #expect(r.stub.requests.count > before, "\(command) reached the stub transport")
    }

    static func answer(for command: Command) -> String {
        switch command {
        case .synonyms, .names: "{\"suggestions\":[\"Hello\",\"Hey\"]}"
        case .rewrite: "{\"variants\":[\"A one.\",\"A two.\",\"A three.\"]}"
        case .ask: "Because she is tired."
        case .voice, .repetitions, .coherence: "{\"items\":[]}"
        case .bibleDraft: "{\"fields\":{\"wants\":\"Quiet.\"}}"
        }
    }

    static func expectedCommand(_ c: Command) -> String {
        switch c {
        case .synonyms: AiCommand.synonyms
        case .rewrite: AiCommand.rewrite
        case .ask: AiCommand.ask
        case .names: AiCommand.names
        case .voice: AiCommand.voice
        case .coherence: AiCommand.coherence
        case .repetitions: AiCommand.repetitions
        case .bibleDraft: AiCommand.bible
        }
    }

}

@MainActor
@Suite(.serialized) struct ProjectContextStudioTests {
    // MARK: Brief edits: one undo step each, written to manifest.json at flush

    @Test func briefEditsAreOneProjectUndoStepEachAndReachManifestJsonAtFlush() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try await DocumentBibleTests.make(dir)
        defer { doc.close() }
        let project = try #require(doc.projectSession)
        let layout = DocumentBibleTests.projectLayout(dir)
        func manifestOnDisk() throws -> ManifestFile { try ManifestFile(decoding: String(decoding: try Data(contentsOf: layout.manifestFile), as: UTF8.self)) }
        let edits: [(String, () -> Void, (ManifestFile) -> Bool)] = [
            ("brief.undo.logline", { doc.setLogline("A courier hears a pattern.") }, { $0.brief.logline == "A courier hears a pattern." }),
            ("brief.undo.collection", { doc.setCollectionNote("Spin-off", note: "Handheld.") }, { $0.collections["Spin-off"]?.note == "Handheld." }),
            ("brief.undo.collection", { doc.setCollectionFormat("Spin-off", format: "YouTube") }, { $0.collections["Spin-off"]?.format == "YouTube" }),
            ("brief.undo.theme.add", { doc.addTheme(title: "Attention", text: "To hear is to notice.") }, { $0.brief.themes.count == 1 }),
            ("brief.undo.theme.add", { doc.addTheme(title: "Memory", text: "") }, { $0.brief.themes.count == 2 }),
            ("brief.undo.theme", { doc.setTheme(at: 1, title: "Memory vs. record", text: "The city logs.") }, { $0.brief.themes[1].title == "Memory vs. record" }),
            ("brief.undo.theme.move", { doc.moveTheme(from: 1, to: 0) }, { $0.brief.themes.map(\.title) == ["Memory vs. record", "Attention"] }),
            ("brief.undo.theme.remove", { doc.removeTheme(at: 0) }, { $0.brief.themes.map(\.title) == ["Attention"] }),
            ("brief.undo.tone.add", { doc.addTone("Eerie calm") }, { $0.brief.toneKeywords == ["Eerie calm"] }),
            ("brief.undo.tone.add", { doc.addTone("Analogue") }, { $0.brief.toneKeywords == ["Eerie calm", "Analogue"] }),
            ("brief.undo.tone.remove", { doc.removeTone("Eerie calm") }, { $0.brief.toneKeywords == ["Analogue"] }),
            ("brief.undo.reference.add", { doc.addReference(title: "Primer", year: "2004", note: "Rules first") }, { $0.brief.references.count == 1 }),
            ("brief.undo.reference", { doc.setReference(at: 0, title: "Primer", year: "2004", note: "Explanations never") }, { $0.brief.references[0].note == "Explanations never" }),
            ("brief.undo.reference.remove", { doc.removeReference(at: 0) }, { $0.brief.references.isEmpty }),
            ("sees.undo.switch", { doc.setContextSwitch(.canon, on: false) }, { !$0.context.canon && $0.context.brief }),
        ]
        var applied: [ManifestFile] = [project.manifest]
        for (name, edit, check) in edits {
            DocumentBibleTests.step()
            edit()
            #expect(check(project.manifest), "\(name) applied")
            #expect(project.undoManager.undoActionName == Loc.string(name))
            #expect(project.manifest != applied.last!)
            applied.append(project.manifest)
        }
        #expect(!doc.isDocumentEdited && !doc.session.isEdited, "no script is marked edited")
        #expect(project.hasPendingChanges)
        try project.flush()
        #expect(try manifestOnDisk() == project.manifest, "manifest.json holds the Brief after the flush")
        // ONE undo each, in reverse.
        for index in stride(from: edits.count - 1, through: 0, by: -1) {
            DocumentBibleTests.undoBible(doc)
            #expect(project.manifest == applied[index], "undo step \(index) reverts exactly one edit")
        }
        #expect(!project.undoManager.canUndo)
        DocumentBibleTests.redoBible(doc)
        #expect(project.manifest == applied[1])
        _ = url
    }

    @Test func aMoodImageLandsInMoodsIsReferencedAndRemovedWithItsUndo() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try await DocumentBibleTests.make(dir)
        defer { doc.close() }
        let project = try #require(doc.projectSession)
        let layout = DocumentBibleTests.projectLayout(dir)
        let output = try DocumentBibleTests.portrait()
        doc.storeMoodImage(output)
        let name = try #require(project.manifest.brief.moodImages.first)
        #expect(isMoodImageName(name) && name.hasPrefix("mood-") && name.hasSuffix("." + output.ext), "named by the Core rule")
        #expect(project.moodData(name) == output.data, "readable before the flush (a write still waiting)")
        #expect(project.undoManager.undoActionName == Loc.string("brief.undo.mood.add"))
        try project.flush()
        let file = layout.moodsFolder.appendingPathComponent(name)
        #expect(try Data(contentsOf: file) == output.data && output.data.count <= CompanionStore.maxImageBytes, "the file is in moods/, under the 2 MB rule")
        let onDisk = try ManifestFile(decoding: String(decoding: try Data(contentsOf: layout.manifestFile), as: UTF8.self))
        #expect(onDisk.brief.moodImages == [name], "and the manifest references it")
        #expect(doc.moodThumbnail(name, maxPixel: 200) != nil)

        DocumentBibleTests.undoBible(doc)
        #expect(project.manifest.brief.moodImages.isEmpty && project.moodData(name) == nil)
        try project.flush()
        #expect(!FileManager.default.fileExists(atPath: file.path), "undo removes the file once nothing references it")
        DocumentBibleTests.redoBible(doc)
        #expect(project.manifest.brief.moodImages == [name] && project.moodData(name) == output.data)
        try project.flush()
        #expect(FileManager.default.fileExists(atPath: file.path))
        // Remove: one step, the file goes at the flush, undo brings it back.
        doc.removeMoodImage(name)
        #expect(project.manifest.brief.moodImages.isEmpty && project.undoManager.undoActionName == Loc.string("brief.undo.mood.remove"))
        try project.flush()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        DocumentBibleTests.undoBible(doc)
        try project.flush()
        #expect(try Data(contentsOf: file) == output.data && project.manifest.brief.moodImages == [name])
    }

    @Test func anUnreadableMoodImageWritesNothing() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try await DocumentBibleTests.make(dir)
        defer { doc.close() }
        let project = try #require(doc.projectSession)
        doc.addMoodImage(from: Data("not an image".utf8))
        await DocumentAssistantTests.until { doc.session.statusMessage != nil }
        #expect(doc.session.statusMessage == Loc.string("bible.image.unreadable"))
        #expect(project.manifest.brief.moodImages.isEmpty && !project.undoManager.canUndo && !project.hasPendingChanges)
    }

    // MARK: World edits

    @Test func worldEditsAreOneProjectUndoStepEachAndReachWorldJsonAtFlush() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try await DocumentBibleTests.make(dir)
        defer { doc.close() }
        let project = try #require(doc.projectSession)
        let layout = DocumentBibleTests.projectLayout(dir)
        doc.addRule("One."); doc.addRule("Two."); doc.addRule("Three.")
        let ids = project.world.rules.map(\.id)
        let source = SourceRef(script: "s.fountain", scene: "INT. CAFE - DAY", quote: "Hi.")
        let edits: [(String, () -> Void, (WorldFile) -> Bool)] = [
            ("world.undo.rule", { doc.setRule(ids[1], text: "Two, edited.") }, { $0.rules[1].text == "Two, edited." }),
            ("world.undo.rule.move", { doc.moveRule(ids[2], onto: ids[0]) }, { $0.rules.map(\.id) == [ids[2], ids[0], ids[1]] }),
            ("world.undo.rule.remove", { doc.deleteRule(ids[0]) }, { $0.rules.map(\.id) == [ids[2], ids[1]] }),
            ("world.undo.event.add", { doc.addEvent(label: "Day 1", title: "Ada hears it", text: "On the roof.") }, { $0.events.count == 1 }),
            ("world.undo.event", { doc.setEvent(project.world.events[0].id, title: "Ada hears the signal") }, { $0.events[0].title == "Ada hears the signal" }),
            ("world.undo.event.sheet", { doc.addEventSheet(project.world.events[0].id, sheet: "b-ada") }, { $0.events[0].sheets == ["b-ada"] }),
            ("world.undo.event.sheet", { doc.removeEventSheet(project.world.events[0].id, sheet: "b-ada") }, { $0.events[0].sheets.isEmpty }),
        ]
        var applied: [WorldFile] = [project.world]
        for (name, edit, check) in edits {
            DocumentBibleTests.step()
            edit()
            #expect(check(project.world), "\(name) applied")
            #expect(project.undoManager.undoActionName == Loc.string(name))
            applied.append(project.world)
        }
        #expect(!doc.isDocumentEdited)
        try project.flush()
        #expect(try WorldFile(decoding: String(decoding: try Data(contentsOf: layout.worldFile), as: UTF8.self)) == project.world, "world.json at the flush")
        // A source of an event is kept in the file when other fields change (and removal is its own step).
        var withSource = project.world
        withSource.events[0].sources = [source]
        DocumentBibleTests.step()
        project.editWorld("world.undo.event") { $0 = withSource; return true }
        DocumentBibleTests.step()
        doc.setEvent(project.world.events[0].id, label: "Day 2")
        #expect(project.world.events[0].sources == [source])
        DocumentBibleTests.step()
        doc.removeEventSource(project.world.events[0].id, at: 0)
        #expect(project.world.events[0].sources.isEmpty && project.undoManager.undoActionName == Loc.string("world.undo.event.source"))
        DocumentBibleTests.undoBible(doc)
        #expect(project.world.events[0].sources == [source])
    }

    @Test func rulesAreEditedOnlyInWorld() throws {
        // Brief edits never touch world.json, and no Brief edit takes a rule.
        var manifest = ManifestFile()
        _ = BriefEdits.setLogline(&manifest, "x")
        #expect(manifest.encoded().contains("\"rules\"") == false)
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/FountainStudio/BriefView.swift")
        let text = try String(contentsOf: sources, encoding: .utf8)
        #expect(!text.contains("addRule") && !text.contains("setRule") && !text.contains("deleteRule") && !text.contains("WorldEdits"), "BriefView has no door to a rule")
    }

    // MARK: World source chips: script path + scene heading + quote, never offsets

    static let mainText = "INT. CAFE - DAY\n\nJULIE\nHi there, you.\n\nEXT. STREET - NIGHT\n\nMARC\nI’m late. It only plays at sunset.\n"

    static func index(_ scripts: [(String, String)]) -> (ProjectIndex, [String: String]) {
        var texts: [String: String] = [:]
        var out: [ProjectIndexScript] = []
        for (path, text) in scripts {
            texts[path] = text
            out.append(ProjectIndexScript(path: path, name: ProjectIndex.displayName(of: path), collection: nil, analysis: ScriptAnalysis(text: text)))
        }
        return (ProjectIndex(scripts: out), texts)
    }

    @Test func aSourceResolvesByScriptHeadingAndQuote() {
        let (index, texts) = Self.index([("Main story/Pilot.fountain", Self.mainText)])
        func resolve(_ s: SourceRef) -> SourceResolution { WorldSources.resolve(s, in: index) { texts[$0] } }
        let exact = resolve(SourceRef(script: "Main story/Pilot.fountain", scene: "EXT. STREET - NIGHT", quote: "It only plays at sunset."))
        guard case .found(let path, let offset, let scene) = exact else { Issue.record("not found: \(exact)"); return }
        #expect(path == "Main story/Pilot.fountain" && scene == "2")
        #expect((Self.mainText as NSString).substring(from: offset).hasPrefix("It only plays at sunset."), "the offset is where the quote is NOW")
        // Folded: case, accents and curly quotes do not matter; the heading likewise.
        #expect(resolve(SourceRef(script: "Main story/Pilot.fountain", scene: "ext. street - night", quote: "I'M LATE.")) != .notFound)
        // The scene alone (an empty quote) resolves to the scene.
        if case .found(_, let sceneOffset, _) = resolve(SourceRef(script: "Main story/Pilot.fountain", scene: "INT. CAFE - DAY", quote: "")) { #expect(sceneOffset == 0) } else { Issue.record("scene only") }
    }

    @Test func aSourceThatDoesNotResolveIsNotFoundAndNothingIsGuessed() {
        let (index, texts) = Self.index([("Main story/Pilot.fountain", Self.mainText), ("Spin-off/Static.fountain", "INT. CAFE - DAY\n\nJULIE\nAgain.\n")])
        func resolve(_ s: SourceRef) -> SourceResolution { WorldSources.resolve(s, in: index) { texts[$0] } }
        // The quote is not in that scene (it is in another one).
        #expect(resolve(SourceRef(script: "Main story/Pilot.fountain", scene: "INT. CAFE - DAY", quote: "It only plays at sunset.")) == .notFound)
        // The scene heading is gone.
        #expect(resolve(SourceRef(script: "Main story/Pilot.fountain", scene: "INT. ROOF - DAY", quote: "Hi there")) == .notFound)
        // The script is gone and no member has that file name.
        #expect(resolve(SourceRef(script: "Main story/Gone.fountain", scene: "INT. CAFE - DAY", quote: "Hi")) == .notFound)
        // The text cannot be had.
        #expect(WorldSources.resolve(SourceRef(script: "Main story/Pilot.fountain", scene: "INT. CAFE - DAY", quote: "Hi"), in: index) { _ in nil } == .notFound)
        // A moved script is found again by its file name when exactly one member has it.
        #expect(resolve(SourceRef(script: "Old folder/Static.fountain", scene: "INT. CAFE - DAY", quote: "Again.")) != .notFound)
        // Two members with that file name: no guess.
        let (two, twoTexts) = Self.index([("A/Pilot.fountain", Self.mainText), ("B/Pilot.fountain", Self.mainText)])
        #expect(WorldSources.resolve(SourceRef(script: "C/Pilot.fountain", scene: "INT. CAFE - DAY", quote: "Hi there"), in: two) { twoTexts[$0] } == .notFound)
    }

    /// A dangling source is flagged, never dropped: it stays in world.json through an unrelated edit and a flush.
    @Test func aDanglingSourceStaysInTheFile() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try await DocumentBibleTests.make(dir)
        defer { doc.close() }
        let project = try #require(doc.projectSession)
        let dangling = SourceRef(script: "Gone/Nowhere.fountain", scene: "INT. NOWHERE - DAY", quote: "Nothing.")
        project.editWorld("world.undo.event.add") {
            $0.events = [WorldEvent(id: "e1", title: "T", sheets: ["no-such-sheet"], sources: [dangling])]
            return true
        }
        doc.setEvent("e1", title: "T2")
        try project.flush()
        let onDisk = try WorldFile(decoding: String(decoding: try Data(contentsOf: DocumentBibleTests.projectLayout(dir).worldFile), as: UTF8.self))
        #expect(onDisk.events[0].sources == [dangling] && onDisk.events[0].sheets == ["no-such-sheet"])
        #expect(WorldSources.resolve(dangling, in: doc.session.bibleIndex) { _ in nil } == .notFound)
        #expect(WorldModel.tags(of: onDisk.events[0], in: project.bible).map(\.isDangling) == [true])
    }

    // MARK: Relations (character inspector)

    @Test func relationsAddEditRemoveEachOneProjectUndoStep() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try await DocumentBibleTests.make(dir)
        defer { doc.close() }
        let project = try #require(doc.projectSession)
        let layout = DocumentBibleTests.projectLayout(dir)
        await doc.session.analyzeNow(doc.controller.lex)
        let julie = try #require(doc.createBibleEntry(kind: .character, name: "JULIE"))
        let marc = try #require(doc.createBibleEntry(kind: .character, name: "MARC"))
        func relations() -> [BibleRelation] { project.bible.entries.first { $0.id == julie }?.relations ?? [] }

        DocumentBibleTests.step()
        doc.addRelation(julie, to: marc)
        #expect(relations() == [BibleRelation(target: marc, text: "")] && project.undoManager.undoActionName == Loc.string("relation.undo.add"))
        DocumentBibleTests.step()
        doc.setRelation(julie, to: marc, text: "Wary ally.")
        #expect(relations().first?.text == "Wary ally." && project.undoManager.undoActionName == Loc.string("relation.undo.edit"))
        #expect(doc.session.bible.entries.first { $0.id == julie }?.relations.first?.text == "Wary ally.", "the window sees it at once")
        try project.flush()
        let onDisk = try BibleFile(decoding: String(decoding: try Data(contentsOf: layout.bibleFile), as: UTF8.self))
        #expect(onDisk.entries.first { $0.id == julie }?.relations == [BibleRelation(target: marc, text: "Wary ally.")], "stored in bible.json `relations`")
        DocumentBibleTests.step()
        doc.removeRelation(julie, to: marc)
        #expect(relations().isEmpty && project.undoManager.undoActionName == Loc.string("relation.undo.remove"))
        DocumentBibleTests.undoBible(doc)
        #expect(relations().first?.text == "Wary ally.", "undo of the removal")
        DocumentBibleTests.undoBible(doc)
        #expect(relations().first?.text == "", "undo of the edit")
        DocumentBibleTests.undoBible(doc)
        #expect(relations().isEmpty, "undo of the add")
        DocumentBibleTests.redoBible(doc)
        #expect(relations() == [BibleRelation(target: marc, text: "")])
        #expect(!doc.isDocumentEdited, "relations are the project's, not the script's")
    }

    @Test func aLooseScriptHasNoBriefWorldOrRelationsToEdit() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try await DocumentBibleTests.make(dir, member: false)
        defer { doc.close() }
        doc.setLogline("x"); doc.addRule("x"); doc.addTone("x"); doc.setContextSwitch(.brief, on: false)
        #expect(doc.session.manifest == ManifestFile() && doc.session.world == WorldFile())
        #expect(doc.session.statusMessage == Loc.string("bible.loose.refused"))
    }


    /// No second assembly path: the one builder is called by the session model, the request wrapper by the task layer, and
    /// the old per-sheet builders still assemble SCREENPLAY passages only (they know nothing of the project).
    @Test func thereIsOneAssemblyPath() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        var buildCallers: [String] = [], wrapCallers: [String] = []
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains("ProjectContextBuilder.build(") || text.contains("map(ProjectContextBuilder.build)") { buildCallers.append(url.lastPathComponent) }
            if text.contains("ProjectContextBuilder.wrap(") { wrapCallers.append(url.lastPathComponent) }
        }
        #expect(buildCallers == ["ProjectPages.swift"], "\(buildCallers)")
        #expect(wrapCallers == ["Tasks.swift"], "\(wrapCallers)")
    }

}

/// Plan step 6, I-P8 (the same suite as the other assistant tests: they share the process-wide AI service, so they must not run
/// at the same time).
extension DocumentAssistantTests {
    // MARK: I-P8: the panel and the request are one function

    @Test(arguments: ContextWitness.Command.allCases) func theRequestsContextIsExactlyWhatThePanelShows(_ command: ContextWitness.Command) async throws {
        let r = try await ContextWitness.rig(ContextWitness.answer(for: command))
        defer { r.finish() }
        let panel = try #require(r.wc.assistant.liveAssistantSees(), "a member script has a panel")
        #expect(!panel.text.isEmpty && panel.text.contains("A café where everyone is heard.") && panel.text.contains("Nobody lies in the café."))
        #expect(panel.text.contains("[Sheets]\nJULIE (character)"), "the sheet the scene names comes first")
        try await ContextWitness.run(command, r)
        let sent = r.stub.requests.first { $0.command == ContextWitness.expectedCommand(command) }
        #expect(sent != nil)
        let index = try #require(r.stub.requests.firstIndex { $0.command == ContextWitness.expectedCommand(command) })
        let message = try ContextWitness.userMessage(r, index)
        let context = try #require(ContextWitness.context(in: message), "the request carries a <project> block")
        #expect(Array(context.utf8) == Array(panel.text.utf8), "byte equality between the request and the panel (\(command))")
        // The command's own prompt follows the block untouched.
        #expect(message.hasPrefix("<project>\n" + panel.text + "\n</project>\n\n"))
    }

    @Test(arguments: ContextWitness.Command.allCases) func aSwitchedOffPartIsAbsentFromTheRequest(_ command: ContextWitness.Command) async throws {
        let r = try await ContextWitness.rig(ContextWitness.answer(for: command))
        defer { r.finish() }
        r.doc.setContextSwitch(.world, on: false)
        r.doc.setContextSwitch(.sheets, on: false)
        let panel = try #require(r.wc.assistant.liveAssistantSees())
        #expect(panel.rows.first { $0.key == .world }?.enabled == false && panel.rows.first { $0.key == .sheets }?.enabled == false)
        try await ContextWitness.run(command, r)
        let index = try #require(r.stub.requests.firstIndex { $0.command == ContextWitness.expectedCommand(command) })
        let context = try #require(ContextWitness.context(in: try ContextWitness.userMessage(r, index)))
        #expect(Array(context.utf8) == Array(panel.text.utf8))
        #expect(context.contains("[Brief]") && !context.contains("[World]") && !context.contains("[Sheets]"))
        #expect(!context.contains("Nobody lies in the café.") && !context.contains("A regular at the café."))
        // Nothing of an off part anywhere in the body.
        let body = try #require(r.stub.requests[index].plan.body)
        #expect(!body.contains("Nobody lies in the caf"))
    }

    @Test func everyPartOffMeansNoProjectBlockAtAll() async throws {
        let r = try await ContextWitness.rig(ContextWitness.answer(for: .synonyms))
        defer { r.finish() }
        for key in ContextPartKey.allCases { r.doc.setContextSwitch(key, on: false) }
        try await ContextWitness.run(.synonyms, r)
        let message = try ContextWitness.userMessage(r)
        #expect(!message.contains("<project>") && !message.contains("</project>"), "no part on: the request is what it was before projects")
        #expect(message.hasPrefix(buildSynonymPrompt(word: "Hi.", sceneContext: "").components(separatedBy: "<scene>").first ?? "?"))
    }

    @Test(arguments: [ContextWitness.Command.synonyms, .coherence, .names]) func aLooseScriptSendsNoProjectAndHasNoPanel(_ command: ContextWitness.Command) async throws {
        let r = try await ContextWitness.rig(ContextWitness.answer(for: command), member: false)
        defer { r.finish() }
        #expect(r.wc.assistant.liveAssistantSees() == nil && r.wc.assistant.liveProjectContext() == nil)
        try await ContextWitness.run(command, r)
        let index = try #require(r.stub.requests.firstIndex { $0.command == ContextWitness.expectedCommand(command) })
        #expect(!(try ContextWitness.userMessage(r, index)).contains("<project>"))
    }

    @Test func theSelectionAndTheSceneDecideWhichSheetsComeFirst() async throws {
        let r = try await ContextWitness.rig(ContextWitness.answer(for: .synonyms))
        defer { r.finish() }
        _ = DocumentAssistantTests.select("Run.", in: r.doc)
        let marc = try #require(r.wc.assistant.liveAssistantSees())
        #expect(marc.text.contains("[Sheets]\nMARC (character)"), "the scene of MARC: his sheet first")
        _ = DocumentAssistantTests.select("Hi.", in: r.doc)
        let julie = try #require(r.wc.assistant.liveAssistantSees())
        #expect(julie.text.contains("[Sheets]\nJULIE (character)") && julie.text != marc.text)
    }


    @Test func theBriefTakesPastedImagesAndTheSheetsTakePortraits() async throws {
        let r = try await DocumentAssistantTests.rig([], member: true)
        defer { r.finish() }
        r.doc.session.view = .bible
        r.doc.session.bibleTab = .brief
        #expect(r.wc.canPasteImage, "the Brief takes a pasted image as a mood image")
        r.doc.session.bibleTab = .characters
        r.doc.session.bibleSelection = nil
        #expect(!r.wc.canPasteImage, "a gallery needs a selected sheet")
        r.doc.session.bibleTab = .world
        #expect(!r.wc.canPasteImage && !BibleTab.world.isGallery && !BibleTab.canon.isGallery && !BibleTab.brief.isGallery)
        r.doc.session.view = .script
        r.doc.session.bibleTab = .brief
        #expect(!r.wc.canPasteImage)
    }
}
