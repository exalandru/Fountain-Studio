import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import FountainEditor
import Observation

extension Notification.Name {
    /// The profiles, a key or the active profile changed (the Assistant settings sheet): every window re-reads them.
    static let aiConfigChanged = Notification.Name("io.fountainstudio.aiConfigChanged")
}

/// The text of a streamed answer, filled from the transport's thread and read on the main actor.
final class ChunkBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""
    func append(_ s: String) { lock.lock(); value += s; lock.unlock() }
    func reset() { lock.lock(); value = ""; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return value }
}

/// The assistant of one document window: what the inspector's Assistant tab runs and shows, and the tool popover of
/// the selection bar. Every request starts from an explicit author action here (I7); nothing runs on its own.
@MainActor
@Observable
final class AssistantController {
    enum Section: String, CaseIterable, Sendable { case coherence, voice, repetitions, names }

    struct Run {
        var running = false
        var phase: AssistantPhase = .waiting
        var startedAt: Date?
        var error: String?
    }

    private(set) var runs: [Section: Run] = [:]
    var expanded: Set<Section> = [.coherence]
    var selectedFinding: String?
    var voiceCharacter: String?
    var nameCharacter: String?
    var nameStyle: CharacterNameStyle = .common
    private(set) var nameIdeas: [String] = []
    /// The tool popover (Synonyms / Rewrite / Ask…) while one is open.
    private(set) var tool: ToolSession?
    /// Incremented when the profiles or keys change, so views re-read them.
    private(set) var configRevision = 0

    unowned let window: DocumentWindowController
    private var tasks: [Section: Task<Void, Never>] = [:]
    @ObservationIgnored nonisolated(unsafe) private var observer: NSObjectProtocol?
    /// Where the author last dragged a tool popover: the next one opens there (the session's placement, per window).
    private(set) var keptToolOrigin: CGPoint?

    init(window: DocumentWindowController) {
        self.window = window
        observer = NotificationCenter.default.addObserver(forName: .aiConfigChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.configRevision += 1 }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    private var session: SessionModel { window.session }
    private var editor: FountainEditorController { window.controller }
    private var service: AiService { AiRuntime.service }

    // MARK: Profile

    var profile: ConnectionProfile { _ = configRevision; return service.activeProfile }

    /// A command can be sent: a key, a provider that needs none, or the ChatGPT plan.
    var isConfigured: Bool {
        _ = configRevision
        return service.isReady
    }

    /// What is said when it cannot.
    var notReadyMessage: String {
        guard profile.provider == .openai else { return Loc.string("ai.error.noKey") }
        if service.usesChatGPTPlan { return Loc.string("ai.error." + (service.chatGPT?.status.signedIn == true ? "planNotEnabled" : "planSignIn")) }
        // A key is stored but the author signed out of the plan and has not chosen it again.
        return Loc.string(service.keys.hasKey(for: profile.id, at: profile.baseUrl) ? "ai.error.openAINotSetUp" : "ai.error.noKey")
    }

    var usesChatGPTPlan: Bool {
        _ = configRevision
        return service.usesChatGPTPlan
    }

    var planLimitReached: Bool {
        _ = configRevision
        return service.usesChatGPTPlan && service.planLimitReached
    }

    /// "Anthropic · claude-sonnet", "ChatGPT plan · GPT-6.1 Sol".
    var providerTag: String {
        if usesChatGPTPlan { return Loc.string("ai.chatgpt.tag") + " · " + (service.planModel?.name ?? "") }
        return Loc.string("ai.provider." + profile.provider.rawValue) + " · " + profile.model
    }

    static var promptLocale: PromptLocale {
        (Locale.preferredLanguages.first ?? "en").hasPrefix("fr") ? .fr : .en
    }

    // MARK: Findings

    func state(_ section: Section) -> FindingsState {
        switch section {
        case .coherence: session.assistant.inconsistencies
        case .repetitions: session.assistant.repetitions
        case .voice: voiceCharacter.flatMap { session.assistant.voiceConsistency[$0] } ?? FindingsState()
        case .names: FindingsState()
        }
    }

    func run(_ section: Section) -> Run { runs[section] ?? Run() }

    func isRunning(_ section: Section) -> Bool { runs[section]?.running == true }

    /// Starts one analysis. Refused (and said) when no key is stored: the sheet opens instead.
    func start(_ section: Section) {
        guard !isRunning(section), let document = window.document_ else { return }
        guard isConfigured else {
            runs[section] = Run(error: notReadyMessage)
            window.openAssistantSettings()
            return
        }
        let snapshot = editor.text
        let analysisScenes = session.analysis.scenes
        let ns = snapshot as NSString
        let sceneTexts = analysisScenes.map { ns.substring(with: NSRange(location: $0.offset, length: max(0, min($0.end, ns.length) - $0.offset))) }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let locale = Self.promptLocale
        let service = self.service
        let character = voiceCharacter ?? session.analysis.characters.first?.name
        let nameTarget = nameCharacter ?? session.analysis.characters.first?.name
        let style = nameStyle
        let existing = session.analysis.characters.map(\.name)
        let project = requestContext()
        let nameContext = nameTarget.flatMap { name in
            session.analysis.characters.first { $0.name == name }.flatMap { c in sceneContext(around: c.firstOffset, in: snapshot) }
        } ?? ""
        runs[section] = Run(running: true, phase: .waiting, startedAt: Date())
        let phase: @Sendable (AssistantPhase) -> Void = { [weak self] p in
            Task { @MainActor in self?.runs[section]?.phase = p }
        }
        tasks[section] = Task { [weak self] in
            do {
                switch section {
                case .coherence:
                    let items = try await AssistantTasks.coherence(screenplay: snapshot, scenes: sceneTexts, locale: locale, projectContext: project, completer: service, now: now, onPhase: phase)
                    self?.finish(section, document: document, snapshot: snapshot) { $0.inconsistencies = FindingsState(items: items, analyzedAt: Double(now), extra: $0.inconsistencies.extra) }
                case .repetitions:
                    let scenes = parseScreenplay(snapshot).scenes.map(SceneView.init)
                    let items = try await AssistantTasks.repetitions(scenes: scenes, locale: locale, projectContext: project, completer: service, now: now, onPhase: phase)
                    self?.finish(section, document: document, snapshot: snapshot) { $0.repetitions = FindingsState(items: items, analyzedAt: Double(now), extra: $0.repetitions.extra) }
                case .voice:
                    guard let character else { throw AssistantFailure.nothingToDraft }
                    let scenes = parseScreenplay(snapshot).scenes.map(SceneView.init)
                    let items = try await AssistantTasks.voice(character: character, scenes: scenes, locale: locale, projectContext: project, completer: service, now: now, onPhase: phase)
                    self?.finish(section, document: document, snapshot: snapshot) {
                        $0.voiceConsistency[character] = FindingsState(items: items, analyzedAt: Double(now), extra: $0.voiceConsistency[character]?.extra ?? OrderedMap())
                    }
                case .names:
                    guard let nameTarget else { throw AssistantFailure.nothingToDraft }
                    let ideas = try await AssistantTasks.names(currentName: nameTarget, existingNames: existing, sceneContext: nameContext, style: style, projectContext: project, completer: service)
                    self?.finishNames(ideas)
                }
            } catch {
                self?.fail(section, error)
            }
        }
    }

    func cancel(_ section: Section) {
        tasks[section]?.cancel()
        tasks[section] = nil
        runs[section] = Run()
    }

    func cancelAll() {
        for s in Section.allCases { cancel(s) }
        closeTool()
    }

    private func finish(_ section: Section, document: FountainDocument, snapshot: String, _ change: @escaping (inout AssistantState) -> Void) {
        tasks[section] = nil
        runs[section] = Run()
        // The script moved on while the model worked: the findings would quote text that is no longer there.
        guard editor.text == snapshot else {
            session.statusMessage = Loc.string("assistant.stale")
            return
        }
        if !document.updateAssistant(change) {
            var next = session.assistant
            change(&next)
            session.assistant = next
        }
    }

    private func finishNames(_ ideas: [String]) {
        tasks[.names] = nil
        runs[.names] = Run()
        nameIdeas = ideas
    }

    private func fail(_ section: Section, _ error: Error) {
        tasks[section] = nil
        let message = Self.message(for: error)
        runs[section] = Run(error: message)
    }

    /// The localized words for what went wrong. A key is never in them.
    static func message(for error: Error) -> String {
        if let e = error as? AssistantFailure {
            switch e {
            case .invalidResponse: return Loc.string("ai.error.invalidResponse")
            case .tooLong: return Loc.string("ai.error.tooLong")
            case .nothingToDraft: return Loc.string("ai.error.nothingToDraft")
            }
        }
        let e = AiClient.classify(error)
        let base = Loc.string("ai.error." + e.code.rawValue)
        switch e.code {
        case .invalidRequest, .unknown, .planRefused:
            let detail = String(e.detail.prefix(300))
            return detail.isEmpty ? base : base + " " + detail
        default: return base
        }
    }

    // MARK: Finding -> text

    func sceneSpans() -> [SceneSpan] {
        session.analysis.scenes.map { SceneSpan(number: $0.number, heading: $0.heading, range: NSRange(location: $0.offset, length: max(0, $0.end - $0.offset))) }
    }

    /// Click on a finding or one of its scene chips: the passage is selected in the script and scrolled to.
    func reveal(_ reference: FindingReference, findingID: String) {
        selectedFinding = findingID
        let text = editor.text as NSString
        guard let located = locate(reference: reference, scenes: sceneSpans(), text: text) else {
            session.statusMessage = Loc.string("assistant.passageGone")
            return
        }
        window.goTo(offset: located.range.location)
        editor.setSelection(located.range)
        editor.textView.scrollRangeToVisible(located.range)
        if !located.quoteFound { session.statusMessage = Loc.string("assistant.quoteNotFound") }
    }

    func setStatus(_ status: FindingStatus, of id: String, in section: Section) {
        guard let document = window.document_ else { return }
        let character = voiceCharacter
        let change: (inout AssistantState) -> Void = { state in
            func update(_ s: inout FindingsState) { if let i = s.items.firstIndex(where: { $0.id == id }) { s.items[i].status = status } }
            switch section {
            case .coherence: update(&state.inconsistencies)
            case .repetitions: update(&state.repetitions)
            case .voice: if let character, var v = state.voiceConsistency[character] { update(&v); state.voiceConsistency[character] = v }
            case .names: break
            }
        }
        if !document.updateAssistant(change) {
            var next = session.assistant
            change(&next)
            session.assistant = next
        }
    }

    // MARK: Names

    /// A name idea replaces the name on every cue of the character (one undo step).
    func rename(_ old: String, to new: String) {
        let text = editor.text as NSString
        let elements = parseScreenplay(editor.text).elements
        var edits: [TextEdit] = []
        for e in elements where e.kind == .character && e.character == old {
            let source = text.substring(with: NSRange(location: e.range.from, length: e.range.to - e.range.from))
            let r = (source as NSString).range(of: old, options: [.caseInsensitive, .diacriticInsensitive])
            if r.location != NSNotFound { edits.append(TextEdit(range: (e.range.from + r.location)..<(e.range.from + r.location + r.length), replacement: new)) }
        }
        guard !edits.isEmpty else { return }
        let caret = editor.textView.selectedRange().location
        if editor.applyTextEdits(edits, caret: caret, actionName: Loc.string("assistant.names.undo")) {
            session.statusMessage = Loc.format("assistant.names.renamed", edits.count, new)
            nameIdeas = []
            nameCharacter = new
        }
    }

    // MARK: Bible

    /// Drafts of the sheets being written, by sheet id.
    private(set) var bibleDrafts: [String: Run] = [:]
    private var draftTasks: [String: Task<Void, Never>] = [:]

    /// Drafts the EMPTY fields of one sheet from the screenplay. What the author wrote is never overwritten; the whole
    /// merge is one undo step.
    func draftBible(_ entryID: String) {
        guard let document = window.document_, let entry = session.bible.entries.first(where: { $0.id == entryID }),
            bibleDrafts[entryID]?.running != true
        else { return }
        guard isConfigured else {
            bibleDrafts[entryID] = Run(error: notReadyMessage)
            window.openAssistantSettings()
            return
        }
        let snapshot = editor.text
        let service = self.service
        let project = requestContext()
        let subject = BibleDraftSubject(kind: entry.kind, name: entry.name, aliases: entry.aliases)
        let label = Loc.string("bible.kind." + entry.kind.rawValue).lowercased()
        bibleDrafts[entryID] = Run(running: true, phase: .waiting, startedAt: Date())
        draftTasks[entryID] = Task { [weak self] in
            do {
                let scenes = parseScreenplay(snapshot).scenes.map(SceneView.init)
                let drafted = try await AssistantTasks.bibleDraft(entry: subject, scenes: scenes, kindLabel: label, projectContext: project, completer: service)
                self?.mergeDraft(drafted, into: entryID, document: document)
            } catch {
                self?.draftTasks[entryID] = nil
                let message = (error as? AssistantFailure) == .nothingToDraft
                    ? Loc.format("bible.draftNoContext", entry.name) : Self.message(for: error)
                if AiClient.classify(error).code != .cancelled { self?.bibleDrafts[entryID] = Run(error: message) } else { self?.bibleDrafts[entryID] = Run() }
            }
        }
    }

    private func mergeDraft(_ drafted: OrderedMap<String>, into id: String, document: FountainDocument) {
        draftTasks[id] = nil
        bibleDrafts[id] = Run()
        let now = Date().timeIntervalSince1970 * 1000
        let changed = document.editBible("bible.undo.draft") { bible in
            guard let i = bible.entries.firstIndex(where: { $0.id == id }) else { return false }
            var any = false
            for (field, value) in drafted.entries where (bible.entries[i].fields[field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                any = BibleEdits.setField(&bible, id: id, field: field, text: value, at: now) || any
            }
            if any { bible.entries[i].draftedAt = now }
            return any
        }
        if changed { session.statusMessage = Loc.string("bible.draftedNote") } else { bibleDrafts[id] = Run(error: Loc.string("bible.draftKept")) }
    }

    func cancelDraft(_ id: String) {
        draftTasks[id]?.cancel()
        draftTasks[id] = nil
        bibleDrafts[id] = Run()
    }

    /// « Suggest a name » of the gallery: ideas for a character that does not exist yet.
    func newNameIdeas(style: CharacterNameStyle) async throws -> [String] {
        guard isConfigured else {
            window.openAssistantSettings()
            throw AiError(.unauthorized, "")
        }
        let existing = Set(session.analysis.characters.map(\.name) + session.bible.entries.filter { $0.kind == .character }.map(\.name)).sorted()
        let context = String(editor.text.prefix(1_000))
        return try await AssistantTasks.names(currentName: "a new character", existingNames: existing, sceneContext: context, style: style, projectContext: requestContext(), completer: service)
    }

    // MARK: Context

    /// THE project context of a request about `selection` in `scene` (`SessionModel.projectContext`, which calls
    /// `ProjectContextBuilder`): nil for a loose script, which sends no bible (3b). The commands and the "What the assistant
    /// sees" panel both ask here (I-P8).
    func projectContext(selection: String, scene: String) -> ProjectContext? {
        session.projectContext(selection: selection, scene: scene)
    }

    /// What the editor has now: its selection and the scene of the caret (the inputs a command that starts now would send).
    private func liveInputs() -> (selection: String, scene: String) {
        let text = editor.text as NSString
        let range = editor.textView.selectedRange()
        let selection = range.upperBound <= text.length ? text.substring(with: range) : ""
        return (selection, sceneContext(around: range.location, in: editor.text) ?? "")
    }

    /// The context for what the editor has now.
    func liveProjectContext() -> ProjectContext? {
        let live = liveInputs()
        return projectContext(selection: live.selection, scene: live.scene)
    }

    /// The panel's model for the same state (same inputs, same builder).
    func liveAssistantSees() -> AssistantSeesModel? {
        let live = liveInputs()
        return session.assistantSees(selection: live.selection, scene: live.scene)
    }

    /// The string a command that starts now puts in its request ("" = no project part).
    func requestContext() -> String { liveProjectContext()?.text ?? "" }

    private func sceneContext(around offset: Int, in text: String) -> String? {
        let ns = text as NSString
        if let scene = session.analysis.scenes.last(where: { $0.offset <= offset }), offset <= scene.end {
            return ns.substring(with: NSRange(location: scene.offset, length: max(0, min(scene.end, ns.length) - scene.offset)))
        }
        let from = max(0, offset - 1_000), to = min(ns.length, offset + 1_000)
        return ns.substring(with: NSRange(location: from, length: to - from))
    }

    // MARK: Tool popover (selection bar)

    /// Opens Synonyms / Rewrite / Ask… on the selection. Without one it only says so.
    func openTool(_ kind: ToolSession.Kind) {
        let range = editor.textView.selectedRange()
        guard range.length > 0 else {
            session.statusMessage = Loc.string("assistant.selectText")
            return
        }
        closeTool()
        let text = editor.text
        let ns = text as NSString
        guard range.upperBound <= ns.length else { return }
        let first = ns.lineRange(for: NSRange(location: range.location, length: 0))
        let last = ns.lineRange(for: NSRange(location: max(range.location, range.upperBound - 1), length: 0))
        func trimEnd(_ s: String) -> String { s.trimmingCharacters(in: .newlines) }
        let before = ns.substring(with: NSRange(location: first.location, length: range.location - first.location))
        let after = trimEnd(ns.substring(with: NSRange(location: range.upperBound, length: max(0, NSMaxRange(last) - range.upperBound))))
        let element = parseScreenplay(text).elements.first { range.location >= $0.range.from && range.location <= $0.range.to }
        let context = sceneContext(around: range.location, in: text) ?? ""
        let lastTone = session.assistant.rewrite
        let selection = ToolSession(
            kind: kind, range: range, text: ns.substring(with: range), lineBefore: before, lineAfter: after, sceneContext: context,
            elementKind: element?.kind.rawValue ?? "action", speaker: element?.speaker, anchor: session.selectionAnchor,
            tone: lastTone.lastTone, customStyle: lastTone.customStyle, snapshot: text)
        selection.owner = self
        selection.origin = keptToolOrigin
        tool = selection
        if kind != .ask { selection.run() }
    }

    func closeTool() {
        tool?.cancel()
        tool = nil
    }

    /// Remembers where the popover was left, for the next one.
    func keepPlacement(of tool: ToolSession) { if let origin = tool.origin { keptToolOrigin = origin } }

    /// Replaces the selection the tool was opened on. One undo step; refused when the text there has changed.
    @discardableResult
    func replace(with replacement: String, actionName: String) -> Bool {
        guard let tool else { return false }
        let ns = editor.text as NSString
        guard tool.range.upperBound <= ns.length, ns.substring(with: tool.range) == tool.text else {
            session.statusMessage = Loc.string("assistant.stale")
            return false
        }
        let range = tool.range
        let ok = editor.applyTextEdits(
            [TextEdit(range: range.location..<range.upperBound, replacement: replacement)], caret: range.location + (replacement as NSString).length,
            actionName: actionName)
        if ok {
            window.window?.makeFirstResponder(editor.textView)
            closeTool()
        }
        return ok
    }

    func saveTone(_ tone: RewriteTone, custom: String) {
        guard let document = window.document_ else { return }
        document.updateAssistant { $0.rewrite.lastTone = tone; $0.rewrite.customStyle = String(custom.prefix(500)) }
    }
}

/// One open tool popover: its source, its request and what has come back.
@MainActor
@Observable
final class ToolSession {
    enum Kind: String { case synonyms, rewrite, ask }
    enum Phase: Equatable { case idle, waiting, reasoning, answering }

    let kind: Kind
    let range: NSRange
    let text: String
    let lineBefore: String
    let lineAfter: String
    let sceneContext: String
    let elementKind: String
    let speaker: String?
    let anchor: CGRect
    let snapshot: String

    var phase: Phase = .idle
    var results: [String] = []
    /// Rewrite: the variant being written / chosen. Ask: the answer as it streams.
    var preview = ""
    var chosen = 0
    var error: String?
    var question = ""
    var tone: RewriteTone
    var customStyle: String
    /// Where the author dragged the card (top left, in the script area); nil until then.
    var origin: CGPoint?
    /// Where the area last drew the card, and its measured size and the area's size (kept by the area at each layout).
    var placed: CGPoint = .zero
    var cardSize: CGSize = .zero
    var area: CGSize = .zero
    @ObservationIgnored private var moveStart: CGPoint?
    var startedAt: Date?
    /// How long the last answer took, for the footer.
    var elapsed: TimeInterval?
    weak var owner: AssistantController?
    private var task: Task<Void, Never>?
    private let buffer = ChunkBuffer()

    init(
        kind: Kind, range: NSRange, text: String, lineBefore: String, lineAfter: String, sceneContext: String, elementKind: String,
        speaker: String?, anchor: CGRect, tone: RewriteTone, customStyle: String, snapshot: String
    ) {
        self.kind = kind
        self.range = range
        self.text = text
        self.lineBefore = lineBefore
        self.lineAfter = lineAfter
        self.sceneContext = sceneContext
        self.elementKind = elementKind
        self.speaker = speaker
        self.anchor = anchor
        self.tone = tone
        self.customStyle = customStyle
        self.snapshot = snapshot
    }

    var busy: Bool { phase != .idle }

    /// A drag of the header: the card follows the pointer, kept inside the area.
    func move(by translation: CGSize) {
        let start = moveStart ?? placed
        moveStart = start
        let size = cardSize == .zero ? CGSize(width: 380, height: estimatedHeight) : cardSize
        origin = ToolPlacement.clamp(CGPoint(x: start.x + translation.width, y: start.y + translation.height), size: size, in: area)
    }

    func endMove() { moveStart = nil }

    /// About how tall the card is, for placing it (below the selection when it fits, above otherwise).
    var estimatedHeight: CGFloat {
        switch kind {
        case .synonyms: 300
        case .rewrite: 400
        case .ask: preview.isEmpty ? 230 : 380
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        phase = .idle
    }

    /// Asks (again). Cancels the request in flight first.
    func run() {
        guard let owner else { return }
        task?.cancel()
        guard owner.isConfigured else {
            error = owner.notReadyMessage
            owner.window.openAssistantSettings()
            return
        }
        error = nil
        results = []
        preview = ""
        chosen = 0
        phase = .waiting
        startedAt = Date()
        buffer.reset()
        let service = AiRuntime.service
        let kind = kind, text = text, context = sceneContext, question = question
        let project = owner.projectContext(selection: text, scene: context)?.text ?? ""
        let input = RewritePromptInput(selection: text, elementKind: elementKind, speaker: speaker, tone: tone, customStyle: customStyle)
        let buffer = buffer
        let onEvent: @Sendable (AiEvent) -> Void = { [weak self] event in
            switch event {
            case .restart: buffer.reset()
            case .chunk(let s): buffer.append(s)
            case .reasoning: break
            }
            Task { @MainActor in self?.progress(event, buffer.text) }
        }
        task = Task { [weak self] in
            do {
                switch kind {
                case .synonyms:
                    let words = try await AssistantTasks.synonyms(word: text, sceneContext: context, projectContext: project, completer: service, onEvent: onEvent)
                    self?.done { $0.results = words }
                case .rewrite:
                    let variants = try await AssistantTasks.rewrite(input: input, projectContext: project, completer: service, onEvent: onEvent)
                    self?.done { $0.results = variants; $0.preview = variants.first ?? "" }
                case .ask:
                    let answer = try await AssistantTasks.ask(question: question, selection: text, sceneContext: context, projectContext: project, completer: service, onEvent: onEvent)
                    self?.done { $0.preview = answer }
                }
            } catch {
                self?.failed(error)
            }
        }
    }

    private func progress(_ event: AiEvent, _ buffered: String) {
        guard phase != .idle else { return }
        switch event {
        case .reasoning: if preview.isEmpty { phase = .reasoning }
        case .restart: preview = ""; phase = .waiting
        case .chunk:
            phase = .answering
            switch kind {
            case .rewrite: preview = partialVariants(buffered).first ?? ""
            case .ask: preview = buffered
            case .synonyms: break
            }
        }
    }

    private func done(_ apply: (ToolSession) -> Void) {
        apply(self)
        elapsed = startedAt.map { Date().timeIntervalSince($0) }
        phase = .idle
        task = nil
    }

    private func failed(_ error: Error) {
        task = nil
        phase = .idle
        if AiClient.classify(error).code == .cancelled { return }
        self.error = AssistantController.message(for: error)
    }
}
