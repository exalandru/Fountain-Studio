import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import Observation

/// "Ask the universe" of one document window (plan step 7): the question typed in the Context tab (or chosen from the ⌘K
/// fallback row), the retrieval over the project's scripts, ONE request to the author's provider, the verification of every
/// citation against the current text (I-P7) and the answers of this session. A request starts only from `start`, which only
/// the Ask field's ↩ / button, the card's "Run again" and the palette row call (I7, I-P8). Answers are NOT persisted: they
/// live here, the last `historyLimit` of the window, and are gone with it.
@MainActor
@Observable
final class AskController {
    enum Outcome: Equatable {
        case answer(VerifiedAnswer)
        case failure(String)
    }

    struct Entry: Identifiable, Equatable {
        let id = UUID()
        var question: String
        var outcome: Outcome
        /// The model that answered ("claude-sonnet"), empty when no request was made.
        var model: String
        var elapsed: TimeInterval
        /// The tags of the passages that were sent (`[path · name · heading]`), in the order sent.
        var passages: [String]
    }

    /// Answers kept in memory per window.
    static let historyLimit = 10

    /// What the Ask field holds.
    var draft = ""
    /// The answers, oldest first; the card shows the last one.
    private(set) var entries: [Entry] = []
    private(set) var running = false
    private(set) var runningQuestion = ""
    private(set) var startedAt: Date?
    /// How many requests this window made (the tests count them against the stub's).
    private(set) var requestsMade = 0

    unowned let window: DocumentWindowController
    private var task: Task<Void, Never>?
    private var replacing: UUID?
    /// Which request is the current one: a request that was cancelled (the stream ends silently, which a client reports as an
    /// empty answer) must not leave an answer or an error behind.
    private var generation = 0

    init(window: DocumentWindowController) { self.window = window }

    private var session: SessionModel { window.session }

    /// The answer the card shows now.
    var current: Entry? { entries.last }

    /// A project member can ask; a loose script has no universe (3b).
    var canAsk: Bool { session.isProjectMember && window.document_?.projectSession != nil }

    // MARK: Run

    /// Asks `question` (the field's text when nil). Does nothing for an empty question, a loose script or a question already
    /// running. Without a key it says so and opens the settings: nothing is sent.
    func start(_ question: String? = nil) {
        let asked = (question ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, !running, canAsk else { return }
        guard window.assistant.isConfigured else {
            push(Entry(question: asked, outcome: .failure(window.assistant.notReadyMessage), model: "", elapsed: 0, passages: []))
            window.openAssistantSettings()
            return
        }
        draft = ""
        generation += 1
        let mine = generation
        running = true
        runningQuestion = asked
        startedAt = Date()
        let started = Date()
        // What the panel shows is what is sent (I-P8): the same call every command makes.
        let context = window.assistant.requestContext()
        let bible = session.bible
        let model = window.assistant.profile.model
        let service = AiRuntime.service
        task = Task { [weak self] in
            var sent: [String] = []
            do {
                let scripts = await self?.gatherTexts() ?? []
                let passages = await Task.detached { UniverseRetrieval.rank(question: asked, scripts: scripts, bible: bible) }.value
                try Task.checkCancellation()
                guard !passages.isEmpty else {
                    // Nothing in the scripts shares a word with the question: no passage, so nothing a citation could rest on.
                    self?.finish(mine, Entry(question: asked, outcome: .answer(VerifiedAnswer()), model: "", elapsed: Date().timeIntervalSince(started), passages: []))
                    return
                }
                sent = passages.map(\.label)
                self?.requestsMade += 1
                let answer = try await AssistantTasks.universe(question: asked, passages: passages.map(\.block), projectContext: context, completer: service)
                try Task.checkCancellation()
                // The text NOW: a script edited while the model worked is verified against what it says at this moment.
                let current = await self?.gatherTexts() ?? []
                let verified = UniverseVerification.verify(answer, scripts: current)
                self?.finish(mine, Entry(question: asked, outcome: .answer(verified), model: model, elapsed: Date().timeIntervalSince(started), passages: sent))
            } catch {
                self?.failed(mine, error, question: asked, passages: sent, elapsed: Date().timeIntervalSince(started))
            }
        }
    }

    /// Stops the request in flight; nothing is kept.
    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        running = false
        replacing = nil
    }

    /// "Run again": the same question; the new answer replaces the one shown (which stays until the new one is there).
    func runAgain() {
        guard let entry = current, !running else { return }
        start(entry.question)
        if running { replacing = entry.id }
    }

    /// The card's ×: the answer is dismissed and the one before it (if any) shows again.
    func dismiss() {
        if !entries.isEmpty { entries.removeLast() }
    }

    private func finish(_ id: Int, _ entry: Entry) {
        guard id == generation else { return }
        task = nil
        running = false
        push(entry)
    }

    private func failed(_ id: Int, _ error: Error, question: String, passages: [String], elapsed: TimeInterval) {
        guard id == generation else { return }
        task = nil
        running = false
        if error is CancellationError || AiClient.classify(error).code == .cancelled { replacing = nil; return }
        push(Entry(question: question, outcome: .failure(AssistantController.message(for: error)), model: "", elapsed: elapsed, passages: passages))
    }

    private func push(_ entry: Entry) {
        if let old = replacing { entries.removeAll { $0.id == old }; replacing = nil }
        entries.append(entry)
        if entries.count > Self.historyLimit { entries.removeFirst(entries.count - Self.historyLimit) }
    }

    // MARK: The scripts' text

    /// The text of every member script NOW, in the membership's order: the open document's live text (I-P6), else the file,
    /// read like the indexer reads it (off the main actor).
    func gatherTexts() async -> [UniverseScriptText] {
        guard let project = window.document_?.projectSession else { return [] }
        var live: [String: String] = [:]
        for document in project.attachedDocuments {
            if let path = document.projectPath, document.session.baselineWords != nil { live[path] = document.controller.text }
        }
        let members = session.bibleIndex.scripts.filter { !$0.path.isEmpty }.map { (path: $0.path, name: $0.name) }
        let root = project.layout.root
        return await Task.detached(priority: .userInitiated) {
            members.compactMap { member -> UniverseScriptText? in
                if let text = live[member.path] { return UniverseScriptText(path: member.path, name: member.name, text: text) }
                guard let data = try? Data(contentsOf: root.appendingPathComponent(member.path)) else { return nil }
                return UniverseScriptText(path: member.path, name: member.name, text: decodeFountainText(data))
            }
        }.value
    }
}
