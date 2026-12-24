import FountainCore
import CoreGraphics
import Foundation
import Observation

/// Observable state of one document window: what the views show that is not the text itself.
/// The text is the editor's (I4); everything here is derived from it or is view state.
@MainActor
@Observable
public final class SessionModel {
    // Derived from the text
    public private(set) var analysis = ScriptAnalysis()
    public private(set) var analysisGeneration = 0
    /// Incremented when a new analysis is APPLIED (`analysisGeneration` counts the ones asked for, at every keystroke).
    public private(set) var analysisRevision = 0
    public private(set) var caret = 0
    /// Word count of the first analysis after opening: the Focus tag shows the words added since.
    public private(set) var baselineWords: Int?
    public var wordsSinceOpen: String {
        let d = analysis.stats.words - (baselineWords ?? analysis.stats.words)
        return (d >= 0 ? "+" : "−") + StatsSummary.grouped(abs(d))
    }

    // Document state shown in the toolbar and the status bar
    public var documentName = ""
    public var isEdited = false
    public var isSaved: Bool { !isEdited }
    /// Fountain element of the caret line, for the line bar.
    public var currentElement: LineElementCommand?

    /// What the page shows and how the editor behaves, mirrored from the editor options (UserDefaults: `display.*`).
    public struct Display: Sendable, Equatable {
        public var typewriter = false
        public var sceneNumbers = true
        public var sectionsAndSynopses = false
        public var notes = false
        public var boneyard = false
        public var formatted = true
        /// Zoom of the desk (1 = 100 %).
        public var zoom = 1.0
        public var paperWhite = false
        /// The element bar at the bottom of the page (Settings > Editor).
        public var lineBar = true
        public init() {}
    }
    public var display = Display()

    /// Selection tool: a non-empty selection in the script view raises the bar at `selectionAnchor` (the view's
    /// coordinates), with the formatting marks of the selection lit.
    public var hasSelection = false
    public var selectionAnchor: CGRect = .zero
    /// Left edge and width of the sheet in the script view (the line bar is docked to the sheet's bottom edge).
    public var sheetLeading: CGFloat = 0
    public var sheetWidth: CGFloat = 0
    public var litMarks: Set<String> = []  // "bold", "italic", "underline"
    /// One-line message of the status bar (e.g. "Select text to format it"), cleared after a few seconds.
    public var statusMessage: String?

    // View state
    public var view: ShellView = .script {
        didSet { if view != oldValue { onViewChanged?(view) } }
    }
    /// Called when the view changes: the window moves the keyboard focus (the hidden editor must not keep it).
    public var onViewChanged: ((ShellView) -> Void)?
    public var showNavigator = true
    /// The inspector beside the script, the board and the timeline: closed until the author asks for it.
    public var showInspector = false
    /// The inspector of the Bible and the Ideas: closed too; choosing a sheet, an event or a card opens it, since that is
    /// where it is edited. A selection made by the app itself does not.
    public var showSheetInspector = false
    /// The one of the current view.
    public var inspectorShown: Bool {
        get { view == .bible || view == .ideas ? showSheetInspector : showInspector }
        set { if view == .bible || view == .ideas { showSheetInspector = newValue } else { showInspector = newValue } }
    }
    public var navigatorTab: NavigatorTab = .scenes
    public var navigatorFilter = ""
    public var inspectorTab: InspectorTab = .scene
    public var focusMode = false
    /// Board and Timeline view state.
    /// Persisted per script in `script.json` (`onViewChoicesChanged`); `restoreViewChoices` loads them.
    public var boardGrouping: BoardGrouping = .act {
        didSet { if boardGrouping != oldValue { viewChoicesChanged() } }
    }
    public var boardFilter = "" {
        didSet { if boardFilter != oldValue { viewChoicesChanged() } }
    }
    public var timelineLanes: TimelineLanes = .characters {
        didSet { if timelineLanes != oldValue { viewChoicesChanged() } }
    }
    /// Called after the author changes grouping, filter, lanes or colour mode (not when they are restored).
    public var onViewChoicesChanged: (() -> Void)?
    private var restoringViewChoices = false
    private func viewChoicesChanged() { if !restoringViewChoices { onViewChoicesChanged?() } }

    /// Puts back what `script.json` holds for this script, without reporting it as a change.
    public func restoreViewChoices(grouping: BoardGrouping, filter: String, lanes: TimelineLanes, colour: SceneColourMode) {
        restoringViewChoices = true
        defer { restoringViewChoices = false }
        boardGrouping = grouping
        boardFilter = filter
        timelineLanes = lanes
        colourMode = colour
    }

    // Bible (mirror of `bible.json`, kept by the document; the selection and the tab are window state)
    public var bible = BibleFile() {
        didSet { projectRevision += 1 }
    }
    /// The project's accepted canon and idea cards (mirrors of `canon.json` and `ideas.json`, set by the project session;
    /// empty for a loose script). The Context tab reads them.
    public var canon = CanonFile() {
        didSet { projectRevision += 1 }
    }
    public var ideas = IdeasFile() {
        didSet { projectRevision += 1 }
    }
    /// The project's manifest (Brief, collection notes, the assistant switches) and its world (rules, chronology): mirrors
    /// of `manifest.json` and `world.json`, set by the project session; default values for a loose script.
    public var manifest = ManifestFile() {
        didSet { projectRevision += 1 }
    }
    public var world = WorldFile() {
        didSet { projectRevision += 1 }
    }
    /// Brief segment: the "What the assistant sees" panel is shown in the inspector (the mockup opens it with the Brief).
    public var assistantSeesOpen = true
    /// The panel's parts whose exact text is shown, and whether the whole text is (window state, not stored).
    public var seesExpanded: Set<ContextPartKey> = []
    public var seesShowFull = false
    /// World segment: the event shown in the inspector (an id of `world.json`).
    public var worldSelection: String?
    /// Incremented when the bible, canon, ideas or project index mirrors are set: what the Context tab is built from
    /// besides the analysis (it rebuilds on that, on a new analysis and on a scene change, never per keystroke).
    public private(set) var projectRevision = 0
    /// The project is read-only (a newer format): the Bible shows but does not edit.
    public var bibleReadOnly = false
    /// Incremented when a portrait file changes, so thumbnails reload.
    public var bibleImageRevision = 0
    public var bibleTab: BibleTab = .characters
    public var bibleSearch = ""
    public var bibleSelection: String?
    public var displayOptionsOpen = false

    // Ideas view (plan step 9): window state only; the cards and the sparring cache are the project's (`ideas`).
    /// The card shown selected (the inspector is its sparring partner): an id of `ideas.json`.
    public var ideasSelection: String?
    public var ideasKindFilter: IdeaKindFilter = .all
    /// Only the cards tagged with this collection (nil = the whole project).
    public var ideasCollection: String?

    // The project of the script (plan step 3a). Mirrors of the shared `ProjectSession`, set by the document; a loose
    // script leaves them nil and the Bible works on this script alone.
    /// The project's name (the manifest's, else the project folder's): nil for a loose script.
    public var projectName: String?
    /// This script's path below the project root (the key of its live analysis in `projectIndex`).
    public var projectScriptPath: String?
    /// One analysis per member script (open or closed), nil for a loose script.
    public var projectIndex: ProjectIndex? {
        didSet { projectRevision += 1 }
    }
    public var isProjectMember: Bool { projectName != nil }
    /// The collection of this script (the first folder below the project root), nil at the root or for a loose script.
    /// The member script's name as the project shows it: its file name without the extension (the document's display name
    /// carries it or not, depending on the Finder setting). Nil for a loose script.
    public var memberScriptName: String? { projectScriptPath.map(ProjectIndex.displayName(of:)) }
    public var projectCollection: String? { projectScriptPath.flatMap(ProjectPopoverModel.collection(ofPath:)) }
    /// The colour of this script's collection among the project's (membership order, `CollectionPalette`).
    public var projectCollectionColour: UInt32 {
        CollectionPalette.rgb(of: projectCollection, in: CollectionPalette.order(of: (projectIndex?.scripts ?? []).map(\.collection)))
    }
    /// The navigator's project popover (plan step 4): open or not, and what it lists (made when it opens and again when
    /// the project index changes while it is open).
    public var projectPopoverOpen = false
    public var projectPopover: ProjectPopoverModel?
    /// Sheets in this script's OWN companion bible (a loose script's, until a migration; a member's leftover). The Bible
    /// view offers to move them into the project; nothing else reads them.
    public var companionBibleSheets = 0
    /// The project creation / bible merge sheet (state in the window controller's `MigrationModel`).
    public var migrationOpen = false
    /// What the Bible derives its facts from: the project's index with THIS script's live analysis in place of the
    /// indexed one (the text on screen wins, I-P6), or, for a loose script, this script alone.
    public var bibleIndex: ProjectIndex {
        guard let index = projectIndex else { return ProjectIndex(single: analysis) }
        guard let path = projectScriptPath, baselineWords != nil else { return index }
        return index.replacing(path: path, with: analysis)
    }
    /// Called when a new analysis of this script's text was applied (the project index follows the live text).
    public var onAnalysisChanged: (() -> Void)?
    /// What the assistant remembers about this script (mirror of `script.json`'s `assistant`: findings, voice
    /// analyses, structural repetitions, the last rewrite tone), kept by the document.
    public var assistant = AssistantState()
    /// The Export PDF sheet (state in the window controller's `ExportModel`).
    public var exportOpen = false
    /// The Versions sheet (state in the window controller's `VersionsModel`).
    public var versionsOpen = false

    /// The script is locked for production (mirror of `script.json`'s `revision` and the locked draft's name).
    public struct RevisionStatus: Equatable, Sendable {
        public var colour: RevisionColour
        public var lockedAt: Double
        public var baselineName: String
        public init(colour: RevisionColour, lockedAt: Double, baselineName: String) {
            self.colour = colour
            self.lockedAt = lockedAt
            self.baselineName = baselineName
        }
    }
    public var revision: RevisionStatus?
    /// UTF-16 offsets of the source lines that differ from the locked draft (what the editor marks with `*`).
    public var revisedOffsets: [Int] = []
    public var paletteOpen = false {
        didSet { if paletteOpen != oldValue, paletteOpen { paletteQuery = "" } }
    }
    public var paletteQuery = ""
    /// Height of the native tab bar when the window shows one (the toolbar sits below it).
    public var topInset: CGFloat = 0
    /// Incremented to move the keyboard focus to the navigator filter (⌘⇧O).
    public var filterFocusRequest = 0
    public var colourMode: SceneColourMode = .intExt {
        didSet { if colourMode != oldValue { reanalyze(); viewChoicesChanged() } }
    }
    public var format: PageFormat = .letter {
        didSet { if format != oldValue { reanalyze() } }
    }
    /// Estimated screenplay minutes of one page (Settings > General; the runtime tags follow it).
    public var minutesPerPage: Double = 1 {
        didSet { if minutesPerPage != oldValue { reanalyze() } }
    }

    /// Delay between the last edit and the analysis (it runs off the main actor).
    public var analysisDelay: Duration = .milliseconds(250)

    private var task: Task<Void, Never>?
    private var latest: LexDocument?

    public init() {}

    // MARK: Text -> analysis

    /// Called after every text change with a snapshot of the lexed document. The analysis runs in a
    /// detached task, a newer edit supersedes it.
    public func textChanged(_ document: LexDocument) {
        latest = document
        schedule(after: analysisDelay)
    }

    /// Analyses `document` right now (open, tests) and waits for the result.
    public func analyzeNow(_ document: LexDocument) async {
        latest = document
        task?.cancel()
        analysisGeneration += 1
        let generation = analysisGeneration
        let (format, mode, minutes) = (self.format, self.colourMode, self.minutesPerPage)
        let result = await Task.detached(priority: .userInitiated) { ScriptAnalysis(document: document, format: format, colourMode: mode, minutesPerPage: minutes) }.value
        if generation == analysisGeneration { apply(result) }
    }

    private func apply(_ result: ScriptAnalysis) {
        if baselineWords == nil { baselineWords = result.stats.words }
        analysis = result
        analysisRevision += 1
        onAnalysisChanged?()
    }

    private func reanalyze() {
        if latest != nil { schedule(after: .zero) }
    }

    private func schedule(after delay: Duration) {
        task?.cancel()
        analysisGeneration += 1
        let generation = analysisGeneration
        let (format, mode, minutes) = (self.format, self.colourMode, self.minutesPerPage)
        guard let document = latest else { return }
        task = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            if Task.isCancelled { return }
            let result = await Task.detached(priority: .userInitiated) { ScriptAnalysis(document: document, format: format, colourMode: mode, minutesPerPage: minutes) }.value
            guard let self, !Task.isCancelled, generation == self.analysisGeneration else { return }
            self.apply(result)
        }
    }

    // MARK: Caret

    public func caretMoved(to offset: Int) { if offset != caret { caret = offset } }

    public var currentSceneIndex: Int? { analysis.sceneIndex(at: caret) }
    public var currentScene: OutlineScene? { currentSceneIndex.map { analysis.scenes[$0] } }

    /// "p. 2 / 8"
    public var pageStatus: String {
        let labels = analysis.pageLabels
        guard !labels.isEmpty else { return Loc.format("status.page", "1", "1") }
        return Loc.format("status.page", labels[min(analysis.pageIndex(at: caret), labels.count - 1)], "\(labels.count)")
    }

    /// "Sc. 3 / 22"
    public var sceneStatus: String {
        Loc.format("status.scene", currentScene?.number ?? "–", "\(analysis.scenes.count)")
    }

    // MARK: Navigator

    /// Navigator rows for the current filter (accents and case ignored). Section headers stay when any
    /// of their scenes remain, or when their own title matches.
    public var visibleItems: [OutlineItem] {
        let f = navigatorFilter.trimmingCharacters(in: .whitespaces)
        if f.isEmpty { return analysis.items }
        var out: [OutlineItem] = []
        var pending: OutlineItem?
        for item in analysis.items {
            switch item {
            case .section(let s):
                if foldedIncludes(s.title + " " + s.synopsis, f) { out.append(item); pending = nil } else { pending = item }
            case .scene(let s):
                if foldedIncludes(s.heading + " " + s.synopsis + " " + s.number, f) {
                    if let p = pending { out.append(p); pending = nil }
                    out.append(item)
                }
            }
        }
        return out
    }

    public var visibleCharacters: [OutlineCharacter] {
        let f = navigatorFilter.trimmingCharacters(in: .whitespaces)
        return f.isEmpty ? analysis.characters : analysis.characters.filter { foldedIncludes($0.name, f) }
    }

    public var visibleLocations: [OutlineLocation] {
        let f = navigatorFilter.trimmingCharacters(in: .whitespaces)
        return f.isEmpty ? analysis.locations : analysis.locations.filter { foldedIncludes($0.name, f) }
    }

    // MARK: Palette

    public func paletteSections(query: String, enabled: (AppCommand) -> Bool = { _ in true }) -> [PaletteSection] {
        PaletteEngine.sections(query: query, scenes: analysis.scenes, characters: analysis.characters, enabled: enabled, canAsk: isProjectMember)
    }

    // MARK: Toolbar subtitle

    /// "Spin-off · Draft 3 · edited" (the collection of a project's script, the title page's revision, then the save state).
    public var subtitle: String {
        let state = Loc.string(isEdited ? "toolbar.edited" : "toolbar.saved")
        return [projectCollection, analysis.subtitle.isEmpty ? nil : analysis.subtitle, state].compactMap { $0 }.joined(separator: " · ")
    }

    public var title: String { documentName }
}
