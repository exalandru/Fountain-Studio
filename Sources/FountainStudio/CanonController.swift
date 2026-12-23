import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import Observation

/// Canon extraction and review of one document window (plan step 8). The extraction starts ONLY from `start` (the Run button,
/// I7), reads the scripts of the chosen scope, and its proposals go to the project's `canon.json` cache through the project
/// session. Accept / Replace / Reject / remove are edits of the project session (one undo step each, `ProjectSession`); an
/// accepted fact is written to `canon.json` and nowhere else (I-P3).
@MainActor
@Observable
final class CanonController {
    enum Scope: Hashable { case script, collection, project }

    /// What the last run of THIS window reported (the cache keeps only the date).
    struct Report: Equatable {
        var scripts: Int
        var seconds: Double
        var droppedQuotes: Int
        var chunks: Int
    }

    var scope: Scope = .script
    var filter: CanonReview.Filter = .all
    /// The proposal shown selected (its sheet is selected in the inspector).
    private(set) var selected: String?
    /// The proposal whose statement is being edited, and the text so far.
    var editingID: String?
    var editText = ""
    private(set) var running = false
    /// "chunk i of n" while a run is in flight.
    private(set) var progress: (index: Int, count: Int)?
    private(set) var startedAt: Date?
    private(set) var report: Report?
    private(set) var error: String?
    /// How many requests this window made (the tests count them against the stub's).
    private(set) var requestsMade = 0
    /// Where each source (script|scene|quote) is in the text NOW; absent after a check = the text no longer holds it.
    private(set) var resolved: [String: VerifiedCitation] = [:]
    private(set) var sourcesChecked = false

    unowned let window: DocumentWindowController
    private var task: Task<Void, Never>?
    private var generation = 0

    init(window: DocumentWindowController) { self.window = window }

    private var session: SessionModel { window.session }
    private var project: ProjectSession? { window.document_?.projectSession }

    // MARK: Reading

    var canRun: Bool { session.isProjectMember && project != nil && !session.bibleReadOnly }

    /// The scopes the picker offers: this script, its collection (when it has one) and the whole project.
    var scopes: [Scope] { session.projectCollection == nil ? [.script, .project] : [.script, .collection, .project] }

    var effectiveScope: Scope { scopes.contains(scope) ? scope : .script }

    var rows: [CanonRow] { CanonReview.rows(canon: session.canon, bible: session.bible) }

    /// The rows the list shows: the filter, then the Bible header's search (statement and sheet name, folded).
    var visibleRows: [CanonRow] { CanonReview.searched(CanonReview.filtered(rows, filter), session.bibleSearch) }

    var conflictCount: Int { rows.filter(\.isConflict).count }

    var selectedRow: CanonRow? { selected.flatMap { id in rows.first { $0.id == id } } }

    /// The paths of the scripts in `scope`.
    func paths(in scope: Scope) -> [String] {
        let scripts = session.bibleIndex.scripts.filter { !$0.path.isEmpty }
        switch scope {
        case .project: return scripts.map(\.path)
        case .script: return scripts.filter { $0.path == session.projectScriptPath }.map(\.path)
        case .collection: return scripts.filter { $0.collection != nil && $0.collection == session.projectCollection }.map(\.path)
        }
    }

    static func key(of source: SourceRef) -> String { source.script + "|" + source.scene + "|" + source.quote }

    // MARK: Run

    /// Reads the scripts of the scope and proposes facts. Does nothing while a run is in flight or for a loose script. Without a
    /// key it says so and opens the settings: nothing is sent.
    func start() {
        guard !running, canRun, let project else { return }
        guard window.assistant.isConfigured else {
            error = window.assistant.notReadyMessage
            window.openAssistantSettings()
            return
        }
        error = nil
        report = nil
        generation += 1
        let mine = generation
        running = true
        progress = nil
        startedAt = Date()
        let started = Date()
        let wanted = Set(paths(in: effectiveScope))
        // What the panel shows is what is sent (I-P8): the same call every command makes.
        let context = window.assistant.requestContext()
        let bible = session.bible
        let canon = session.canon
        let service = AiRuntime.service
        task = Task { [weak self] in
            do {
                let texts = await self?.window.ask.gatherTexts() ?? []
                let scripts = texts.filter { wanted.contains($0.path) }
                try Task.checkCancellation()
                let input = CanonExtractionInput(
                    scripts: scripts, bible: bible, accepted: canon.facts, rejected: canon.proposals.rejected, projectContext: context)
                // `requestsMade` counts requests as they are about to be sent: once per chunk, from the progress callback.
                let result = try await CanonExtractor.run(
                    input, completer: service,
                    progress: { index, count in Task { @MainActor in self?.began(mine, index, count) } })
                try Task.checkCancellation()
                self?.finish(mine, result, scripts: scripts.count, seconds: Date().timeIntervalSince(started), project: project)
            } catch {
                self?.failed(mine, error)
            }
        }
    }

    private func began(_ id: Int, _ index: Int, _ count: Int) {
        guard id == generation, running else { return }
        progress = (index, count)
        requestsMade += 1
    }

    /// Stops the run in flight; nothing is kept.
    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        running = false
        progress = nil
    }

    private func finish(_ id: Int, _ result: CanonExtractionResult, scripts: Int, seconds: Double, project: ProjectSession) {
        guard id == generation else { return }
        task = nil
        running = false
        progress = nil
        if result.chunks == 0 {
            error = Loc.string("canon.error.noScenes")
            return
        }
        // Accepted or rejected while the model worked: not proposed again.
        let fresh = CanonEdits.fresh(result.proposals, canon: project.canon, bible: project.bible)
        project.setProposals(fresh, analyzedAt: CanonEdits.now())
        report = Report(scripts: scripts, seconds: seconds, droppedQuotes: result.droppedQuotes, chunks: result.chunks)
        editingID = nil
        selected = nil
        ensureSelection()
    }

    private func failed(_ id: Int, _ error: Error) {
        guard id == generation else { return }
        task = nil
        running = false
        progress = nil
        if error is CancellationError || AiClient.classify(error).code == .cancelled { return }
        self.error = AssistantController.message(for: error)
    }

    // MARK: Review

    /// The first proposal is selected when none is (the sheet it is about shows in the inspector).
    func ensureSelection() {
        let all = rows
        if let selected, all.contains(where: { $0.id == selected }) { return }
        if let first = visibleRows.first ?? all.first { select(first) } else { selected = nil }
    }

    func select(_ row: CanonRow) {
        selected = row.id
        if let sheet = row.sheet { session.bibleSelection = sheet.id } else { session.bibleSelection = nil }
    }

    func beginEdit(_ row: CanonRow) {
        editingID = row.id
        editText = row.proposal.text
        select(row)
    }

    func cancelEdit() { editingID = nil }

    private func statement(of row: CanonRow) -> String? { editingID == row.id ? editText : nil }

    /// Accept (or Replace, when the row conflicts with an accepted fact): one undo step.
    func accept(_ row: CanonRow) {
        guard let project else { return }
        let bible = project.bible
        let text = statement(of: row)
        let done: Bool
        if row.isConflict {
            done = project.editCanon("canon.undo.replace") { CanonEdits.replace(&$0, bible: bible, proposal: row.id, statement: text) }
        } else {
            done = project.editCanon("canon.undo.accept") { CanonEdits.accept(&$0, bible: bible, proposal: row.id, statement: text) }
        }
        if done { decided(row) }
    }

    /// "Create <kind> sheet and accept": the sheet and the fact, one undo step.
    func acceptCreating(_ row: CanonRow, kind: BibleEntryKind) {
        guard let project else { return }
        let text = statement(of: row)
        let done = project.editSheetsAndCanon("canon.undo.createAccept") { bible, canon in
            CanonEdits.acceptCreatingSheet(&canon, &bible, proposal: row.id, kind: kind, statement: text)
        }
        if done { decided(row) }
    }

    func reject(_ row: CanonRow) {
        guard let project else { return }
        let bible = project.bible
        if project.editCanon("canon.undo.reject", { CanonEdits.reject(&$0, bible: bible, proposal: row.id) }) { decided(row) }
    }

    /// The sheet's Canon section: removes an accepted fact (one undo step).
    func removeFact(_ id: String) {
        project?.editCanon("canon.undo.remove") { CanonEdits.removeFact(&$0, id: id) }
    }

    private func decided(_ row: CanonRow) {
        if editingID == row.id { editingID = nil }
        if selected == row.id { selected = nil }
        ensureSelection()
    }

    // MARK: Sources

    /// Looks every source of the proposals and of the accepted facts up in the text of the scripts now (the ONE citation
    /// resolution, `CanonExtractor.resolve`). A source the text no longer holds stays in the file and shows as not found.
    func refreshSources() async {
        let refs = session.canon.facts.flatMap(\.sources) + session.canon.proposals.items.flatMap(\.sources)
        guard !refs.isEmpty else {
            resolved = [:]
            sourcesChecked = true
            return
        }
        let texts = await window.ask.gatherTexts()
        var unique: [String: SourceRef] = [:]
        for ref in refs { unique[Self.key(of: ref)] = ref }
        let keys = unique.keys.sorted()
        let found = await Task.detached(priority: .userInitiated) {
            CanonExtractor.resolve(
                keys.map { UniverseCitation(script: unique[$0]!.script, scene: unique[$0]!.scene, quote: unique[$0]!.quote) }, in: texts)
        }.value
        var next: [String: VerifiedCitation] = [:]
        for (key, hit) in zip(keys, found) { if let hit { next[key] = hit } }
        resolved = next
        sourcesChecked = true
    }

    /// A click on a source: the script opens (a tab of this window for another script) at the quote.
    func open(_ source: SourceRef) {
        guard let hit = resolved[Self.key(of: source)] else { return }
        window.openScene(inScript: hit.scriptPath, offset: hit.quoteOffset)
    }
}
