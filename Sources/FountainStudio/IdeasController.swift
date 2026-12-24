import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import Observation

/// The Ideas view of one document window (plan step 9): the cards' edits and the sparring partner. Card edits go through the
/// project session, each ONE step of the project's undo manager (D-C). A sparring run starts ONLY from `start`, which only a Run
/// button calls (I7): three independent runs per card (Questions / Contradictions / Options). Their results are a cache in
/// `ideas.json` (`ProjectSession.setSparring`), never undoable, never re-run by themselves.
@MainActor
@Observable
final class IdeasController {
    /// One run in flight: a kind of one card.
    struct RunKey: Hashable, Sendable {
        var card: String
        var kind: SparringKind
    }

    struct Run: Equatable {
        var startedAt: Date
    }

    /// What the last run of THIS window dropped (the cache has no field for it, by design): shown under the list.
    struct Dropped: Equatable {
        var tooLong: Int
        var uncited: Int
    }

    // Editing
    /// The card whose text is being edited inline, and the text so far.
    var editingID: String?
    var editText = ""
    /// A new card being written in a column (it becomes a card when it is committed with some text).
    var draftKind: IdeaKind?
    var draftText = ""

    // Sparring
    private(set) var runs: [RunKey: Run] = [:]
    private(set) var errors: [RunKey: String] = [:]
    private(set) var dropped: [RunKey: Dropped] = [:]
    /// How many sparring requests this window made (the tests count them against the stub's).
    private(set) var requestsMade = 0
    /// Where each source (script|scene|quote) is in the text NOW; absent after a check = the text no longer holds it.
    private(set) var resolved: [String: VerifiedCitation] = [:]

    unowned let window: DocumentWindowController
    private var tasks: [RunKey: Task<Void, Never>] = [:]
    private var generations: [RunKey: Int] = [:]
    private var generation = 0

    init(window: DocumentWindowController) { self.window = window }

    private var session: SessionModel { window.session }
    private var project: ProjectSession? { window.document_?.projectSession }

    // MARK: Reading

    var canEdit: Bool { session.isProjectMember && project != nil && !session.bibleReadOnly }

    /// The script can take the "→ Scene" stub: the project's member, its text editable (a locked file is not).
    var canInsertScene: Bool {
        session.isProjectMember && window.controller.textView.isEditable && !(window.document_?.isLocked ?? true)
    }

    func card(_ id: String) -> IdeaCard? { session.ideas.cards.first { $0.id == id } }

    var selectedCard: IdeaCard? { session.ideasSelection.flatMap(card) }

    /// The columns the header's filters show, each with its cards in the author's order.
    func columns() -> [(kind: IdeaKind, cards: [IdeaCard])] {
        session.ideasKindFilter.kinds.map { ($0, IdeasBoard.column(session.ideas, kind: $0, collection: session.ideasCollection)) }
    }

    /// The collections the project has, in the membership order (the colour of each follows it, `CollectionPalette`).
    var collections: [String] { CollectionPalette.order(of: (session.projectIndex?.scripts ?? []).map(\.collection)) }

    func sheetName(_ id: String) -> String? { session.bible.entries.first { $0.id == id }?.name }

    func entry(for id: String) -> SparringEntry? { session.ideas.sparring[id] }

    func isRunning(_ key: RunKey) -> Bool { runs[key] != nil }

    func isStale(_ list: SparringList, of card: IdeaCard) -> Bool { isSparringStale(list, card: card) }

    // MARK: Selection

    func select(_ id: String?) {
        session.ideasSelection = id
        if id != nil { session.showSheetInspector = true }
        if id == nil || editingID != id { cancelEdit() }
    }

    /// The first card shown is selected when none is (the inspector always has a card to spar about).
    func ensureSelection() {
        if let selected = session.ideasSelection, card(selected) != nil { return }
        session.ideasSelection = columns().lazy.compactMap(\.cards.first).first?.id
    }

    // MARK: Card edits (each ONE project undo step)

    /// "+" of a column: a new card is written in place.
    func beginDraft(_ kind: IdeaKind) {
        guard canEdit else { return }
        cancelEdit()
        draftKind = kind
        draftText = ""
    }

    func cancelDraft() { draftKind = nil; draftText = "" }

    /// The draft becomes a card when it has some text (one step: create). Empty = nothing happens.
    func commitDraft() {
        guard let kind = draftKind else { return }
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { cancelDraft() }
        guard !text.isEmpty, let project else { return }
        // A card made while a collection filter is on carries that collection (it would not show otherwise).
        var made: String?
        let collection = session.ideasCollection
        if project.editIdeas("ideas.undo.add", { made = IdeaEdits.add(&$0, kind: kind, text: text, collection: collection); return made != nil }) {
            session.ideasSelection = made
        }
    }

    func beginEdit(_ card: IdeaCard) {
        guard canEdit else { return }
        cancelDraft()
        editingID = card.id
        editText = card.text
        session.ideasSelection = card.id
    }

    func cancelEdit() { editingID = nil }

    /// The inline edit ends: one step (edit text). Unchanged or emptied text changes nothing.
    func commitEdit() {
        guard let id = editingID else { return }
        defer { editingID = nil }
        let text = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        project?.editIdeas("ideas.undo.edit") { IdeaEdits.setText(&$0, id: id, text: text) }
    }

    /// A drop (or a menu): the card goes to `slot` of the column of `kind` — another column changes its kind.
    func move(_ id: String, to kind: IdeaKind, slot: IdeaSlot) {
        guard let current = card(id) else { return }
        let key = current.kind == kind ? "ideas.undo.reorder" : "ideas.undo.kind"
        project?.editIdeas(key) { IdeaEdits.move(&$0, id: id, to: kind, slot: slot) }
    }

    func toggleSheet(_ id: String, sheet: String) {
        project?.editIdeas("ideas.undo.tags") { IdeaEdits.toggleSheet(&$0, id: id, sheet: sheet) }
    }

    func setCollection(_ id: String, _ collection: String?) {
        project?.editIdeas("ideas.undo.collection") { IdeaEdits.setCollection(&$0, id: id, collection: collection) }
    }

    func delete(_ id: String) {
        guard project?.editIdeas("ideas.undo.delete", { IdeaEdits.delete(&$0, id: id) }) == true else { return }
        cancelAll(card: id)
        if editingID == id { editingID = nil }
        ensureSelection()
    }

    // MARK: → Scene, → Bible note

    /// ONE text edit in the CURRENT script (its own undo manager): after the scene that holds the caret, a blank line, `INT. ` and
    /// `= <first line>`; the caret after `INT. `; the window shows the Script view. The card stays (it is an idea).
    func toScene(_ id: String) {
        guard canInsertScene, let card = card(id),
            let stub = IdeaScene.stub(cardText: card.text, in: window.controller.text, caret: window.controller.textView.selectedRange().location)
        else { return }
        guard window.controller.applyTextEdits([stub.edit], caret: stub.caret, actionName: Loc.string("ideas.undo.scene")) else { return }
        session.caretMoved(to: stub.caret)
        window.perform(.showView(.script))
        window.controller.reveal(offset: stub.caret)
    }

    /// A CONCEPT sheet named after the first line, the card's text in its definition, the card removed: ONE project undo step.
    /// The window shows Bible › Notes with the sheet selected.
    func toBibleNote(_ id: String) {
        guard let project, canEdit, card(id) != nil else { return }
        var made: String?
        guard project.editIdeasAndBible("ideas.undo.note", { ideas, bible in
            made = IdeaEdits.makeBibleNote(&ideas, &bible, card: id)
            return made != nil
        }), let made else { return }
        cancelAll(card: id)
        if editingID == id { editingID = nil }
        session.ideasSelection = nil
        ensureSelection()
        session.bibleSearch = ""
        session.bibleTab = .notes
        session.bibleSelection = made
        session.showSheetInspector = true
        window.perform(.showView(.bible))
    }

    // MARK: Sparring

    /// Runs ONE kind for the selected card. Does nothing for a loose script, a card without text, a run already in flight for that
    /// kind. Without a key it says so and opens the settings: nothing is sent. Contradictions need accepted canon on the card's
    /// sheets (what a citation is copied from): without any, nothing is sent and the card says why.
    func start(_ kind: SparringKind, card id: String) {
        let key = RunKey(card: id, kind: kind)
        guard !isRunning(key), canEdit, let card = card(id), let project else { return }
        guard !card.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard window.assistant.isConfigured else {
            errors[key] = window.assistant.notReadyMessage
            window.openAssistantSettings()
            return
        }
        errors[key] = nil
        dropped[key] = nil
        let facts = kind == .contradictions ? sparringFacts(forSheets: card.sheets, bible: session.bible, canon: session.canon) : []
        if kind == .contradictions && facts.isEmpty {
            errors[key] = Loc.string("ideas.spar.noCanon")
            return
        }
        generation += 1
        let mine = generation
        generations[key] = mine
        let started = Date()
        runs[key] = Run(startedAt: started)
        // What the panel shows is what is sent (I-P8): the same call every command makes.
        let context = window.assistant.requestContext()
        let snapshot = SparringCard(
            text: card.text, kind: card.kind, sheetNames: card.sheets.compactMap(sheetName), collection: card.collection)
        let service = AiRuntime.service
        // The result is dated by the START of the run: a card edited while the model worked is then newer than it (stale).
        let analyzedAt = (started.timeIntervalSince1970 * 1000).rounded(.down)
        tasks[key] = Task { [weak self] in
            do {
                let scripts = kind == .contradictions ? (await self?.window.ask.gatherTexts() ?? []) : []
                try Task.checkCancellation()
                self?.requestsMade += 1
                let result = try await Sparring.run(
                    SparringInput(kind: kind, card: snapshot, facts: facts, scripts: scripts, projectContext: context), completer: service)
                try Task.checkCancellation()
                self?.finish(key, mine, result, analyzedAt: analyzedAt, project: project)
            } catch {
                self?.failed(key, mine, error)
            }
        }
    }

    /// Stops the run in flight; nothing is kept.
    func cancel(_ key: RunKey) {
        generations[key] = nil
        tasks[key]?.cancel()
        tasks[key] = nil
        runs[key] = nil
    }

    func cancelAll(card id: String? = nil) {
        for key in Array(runs.keys) where id == nil || key.card == id { cancel(key) }
    }

    private func finish(_ key: RunKey, _ id: Int, _ result: SparringResult, analyzedAt: Double, project: ProjectSession) {
        guard generations[key] == id else { return }
        tasks[key] = nil
        runs[key] = nil
        generations[key] = nil
        guard card(key.card) != nil else { return }
        project.setSparring(card: key.card, kind: key.kind, list: SparringList(items: result.items, analyzedAt: analyzedAt))
        dropped[key] = Dropped(tooLong: result.tooLong, uncited: result.uncited)
        Task { await refreshSources() }
    }

    private func failed(_ key: RunKey, _ id: Int, _ error: Error) {
        guard generations[key] == id else { return }
        tasks[key] = nil
        runs[key] = nil
        generations[key] = nil
        if error is CancellationError || AiClient.classify(error).code == .cancelled { return }
        errors[key] = AssistantController.message(for: error)
    }

    // MARK: Sources

    /// Looks every source of the cached contradictions up in the text of the scripts now (the ONE citation resolution,
    /// `CanonExtractor.resolve` → `UniverseVerification`). A source the text no longer holds shows as not found.
    func refreshSources() async {
        let refs = session.ideas.sparring.entries.flatMap { $0.value.contradictions.items.flatMap(\.sources) }
        guard !refs.isEmpty else { resolved = [:]; return }
        let texts = await window.ask.gatherTexts()
        var unique: [String: SourceRef] = [:]
        for ref in refs { unique[CanonController.key(of: ref)] = ref }
        let keys = unique.keys.sorted()
        let found = await Task.detached(priority: .userInitiated) {
            CanonExtractor.resolve(keys.map { UniverseCitation(script: unique[$0]!.script, scene: unique[$0]!.scene, quote: unique[$0]!.quote) }, in: texts)
        }.value
        var next: [String: VerifiedCitation] = [:]
        for (key, hit) in zip(keys, found) { if let hit { next[key] = hit } }
        resolved = next
    }

    /// A click on a source: the script opens at the quote.
    func open(_ source: SourceRef) {
        guard let hit = resolved[CanonController.key(of: source)] else { return }
        window.openScene(inScript: hit.scriptPath, offset: hit.quoteOffset)
    }
}
