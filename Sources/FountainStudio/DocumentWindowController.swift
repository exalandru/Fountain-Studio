import AppKit
import FountainAppModel
import FountainCore
import FountainEditor
import SwiftUI

/// The window of one screenplay: hidden title bar, traffic lights inside the 52 pt toolbar the shell
/// draws, native window tabs.
@MainActor
final class DocumentWindowController: NSWindowController, NSWindowDelegate {
    let editorHost: EditorHostView
    private var hosting: NSHostingView<ShellRoot>?

    /// The document owns its window controllers: this reference is not retained.
    weak var document_: FountainDocument?
    /// Held directly: window callbacks (`windowDidUpdate`) can arrive while the document is going away.
    let session: SessionModel
    let controller: FountainEditorController
    /// State of the Export PDF sheet while it is open.
    var exportModel: ExportModel?
    /// State of the Versions sheet while it is open.
    var versionsModel: VersionsModel?
    /// The project creation / bible merge sheet (`MigrationModel`), while `session.migrationOpen`.
    var migrationModel: MigrationModel?
    /// How another script of the project is opened (the Bible's "Appears in"): the document controller. A test seam.
    var openDocument: (URL, @escaping @MainActor (NSDocument?, (any Error)?) -> Void) -> Void = { url, done in
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
            MainActor.assumeIsolated { done(document, error) }
        }
    }
    /// How a name for a new script or collection is asked (plan step 4): an alert with a text field. A test seam.
    var askName: @MainActor (NamePrompt) -> String? = { NamePrompt.run($0) }
    /// The assistant of this window: the inspector tab, the selection tools. Created on first use.
    private(set) lazy var assistant = AssistantController(window: self)
    /// Reading aloud in this window: the player, the bar, the voices. Created on first use.
    private(set) lazy var readAloud = ReadAloudController(window: self)
    /// The Context tab's model, following the caret (plan step 5).
    let context = ContextFollower()
    /// "Ask the universe" (plan step 7): the question, the answers of this session. Created on first use.
    private(set) lazy var ask = AskController(window: self)
    private(set) lazy var canonReview = CanonController(window: self)
    /// The Ideas view: the cards' edits and the sparring partner (plan step 9).
    private(set) lazy var ideasBoard = IdeasController(window: self)
    /// What the last peek cost, from the ⌘-click to the card's model (plan step 5: instant, measured).
    var lastPeekModelTime: Duration?

    static let defaultSize = NSSize(width: 1440, height: 900)

    init(document: FountainDocument) {
        document_ = document
        session = document.session
        controller = document.controller
        editorHost = EditorHostView(controller: document.controller, showsLineBar: false)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0x0d / 255, green: 0x11 / 255, blue: 0x17 / 255, alpha: 1)
        window.minSize = NSSize(width: 960, height: 600)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = Self.tabbingIdentifier
        window.setFrameAutosaveName("")
        super.init(window: window)
        window.delegate = self
        shouldCascadeWindows = true

        let hostingView = NSHostingView(rootView: ShellRoot(session: document.session, actions: self))
        hostingView.sizingOptions = []
        window.contentView = hostingView
        hosting = hostingView

        // The editor's textual find bar (⌘F, ⌥⌘F); the shell's line bar replaces the editor's own.
        let textView = document.controller.textView
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        document.controller.onSelectionOrTextChanged = { [weak self] in
            guard let self else { return }
            self.session.caretMoved(to: self.controller.textView.selectedRange().location)
            self.readAloud.authorMoved()
            self.selectionChanged()
            self.session.currentElement = self.controller.currentElement.flatMap { BarElement.allCases.firstIndex(of: $0) }.flatMap { LineElementCommand(rawValue: $0 + 1) }
        }
        document.controller.onSheetGeometryChanged = { [weak self] left, width in
            self?.session.sheetLeading = left
            self?.session.sheetWidth = width
        }
        // The script view owns the keyboard; the other views must not leave it to the editor underneath
        // (⌘V in the Bible would paste into the hidden script).
        session.onViewChanged = { [weak self] view in
            guard let self else { return }
            self.controller.dismissPeek()
            self.readAloud.viewChanged(view)
            guard let window = self.window, !self.session.paletteOpen else { return }
            if view == .script { window.makeFirstResponder(self.controller.textView) } else { window.makeFirstResponder(window.contentView) }
        }
        installPeek()
        session.documentName = document.displayName ?? ""
        window.center()
        positionTrafficLights()
        // Esc closes a peek, then the project popover, then leaves Focus mode (`escapePressed`).
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.window === self.window else { return false }
                return self.escapePressed()
            }
            return handled ? nil : event
        }
        tabObservation = window.tabGroup?.observe(\.isTabBarVisible) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.positionTrafficLights() }
        }
        tabGroupObservation = window.observe(\.tabGroup) { [weak self] w, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tabObservation = w.tabGroup?.observe(\.isTabBarVisible) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.positionTrafficLights() }
                }
                self.positionTrafficLights()
            }
        }
        // Settings (⌘,): the display options, the line bar, spelling and the runtime estimate follow the stored values.
        applyPreferences()
        preferencesObserver = NotificationCenter.default.addObserver(forName: .preferencesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPreferences() }
        }
    }

    private var preferencesObserver: NSObjectProtocol?

    /// Esc in this window (the key monitor): closes a peek first (plan step 5), then the project popover (giving the
    /// keyboard back to the editor), then leaves Focus. False: the key goes on (the palette, a sheet, the editor).
    func escapePressed() -> Bool {
        if controller.dismissPeek() { return true }
        if escapeClosesProjectPopover() { return true }
        if escapeClosesReading() { return true }
        guard session.focusMode, !session.paletteOpen else { return false }
        setFocus(false)
        return true
    }

    /// Esc and reading aloud: the open popover first, then the reading itself. A completion popup, a tool popover, the
    /// find bar and the sheets keep their own Esc.
    private func escapeClosesReading() -> Bool {
        if readAloud.menu != nil { readAloud.menu = nil; return true }
        if readAloud.voices != nil { readAloud.closeVoices(); return true }
        if readAloud.firstUse != nil { readAloud.dismissFirstUse(); return true }
        if readAloud.optionsOpen { readAloud.optionsOpen = false; return true }
        guard readAloud.isActive, !session.paletteOpen, !session.exportOpen, !session.versionsOpen, !session.migrationOpen,
            !controller.isCompletionVisible, assistant.tool == nil, window?.attachedSheet == nil,
            window?.firstResponder === controller.textView || window?.firstResponder === window?.contentView || window?.firstResponder === window
        else { return false }
        readAloud.stop()
        return true
    }

    /// Re-reads the preferences into this window: the same stored values the View menu writes.
    func applyPreferences() {
        let prefs = Preferences.shared
        prefs.reload()
        var o = controller.options
        DisplayDefaults.load(into: &o)
        if o != controller.options { controller.options = o }
        session.display.lineBar = prefs.lineBar
        session.minutesPerPage = prefs.minutesPerPage
        mirrorDisplay()
        applySpelling()
    }

    /// The spell checker's language is the app's: this window's own (found from its text under `auto`) is set when it applies.
    func applySpelling() {
        SpellingChoice.apply(Preferences.shared.spelling, to: controller.textView, text: controller.text)
    }

    private var keyMonitor: Any?
    private var tabObservation: NSKeyValueObservation?
    private var tabGroupObservation: NSKeyValueObservation?

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The title of the window (Window menu, Mission Control, the tab): "Script — Project" for a project's script.
    override func windowTitle(forDocumentDisplayName displayName: String) -> String {
        ProjectTitles.windowTitle(script: session.memberScriptName ?? displayName, project: session.projectName)
    }

    override func synchronizeWindowTitleWithDocumentName() {
        super.synchronizeWindowTitleWithDocumentName()
        session.documentName = document_?.displayName ?? ""
    }

    // MARK: Traffic lights (centred in the 52 pt toolbar)

    func windowWillClose(_ notification: Notification) {
        readAloud.close()
        assistant.cancelAll()
        ask.cancel()
        canonReview.cancel()
        ideasBoard.cancelAll()
        if let preferencesObserver { NotificationCenter.default.removeObserver(preferencesObserver) }
        preferencesObserver = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// The tab bar appears and disappears without a notification of its own: follow it on every update cycle.
    func windowDidUpdate(_ notification: Notification) {
        let before = session.topInset
        updateTabBarInset()
        if session.topInset != before { positionTrafficLights() }
    }

    /// Undo / Redo follow the view (D-C). Script, Board and Timeline: their edits live in the editor's undo manager.
    /// Bible and Ideas, for a script that belongs to a project: the project's edits, ONE stack shared by every window of it
    /// (a bible edit never sits in a script's undo history).
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        if session.view == .bible || session.view == .ideas, let project = document_?.projectSession { return project.undoManager }
        return controller.undoManager
    }

    func windowDidResize(_ notification: Notification) { positionTrafficLights() }
    func windowDidBecomeKey(_ notification: Notification) {
        positionTrafficLights()
        applySpelling()
    }
    func windowDidEndLiveResize(_ notification: Notification) { positionTrafficLights() }
    func windowDidExitFullScreen(_ notification: Notification) { positionTrafficLights() }

    /// The tab bar (several documents in one window) sits in the title bar area, above our toolbar.
    func updateTabBarInset() {
        guard let window else { return }
        let visible = window.tabGroup?.isTabBarVisible ?? false
        let delta = window.frame.height - window.contentLayoutRect.height
        // With a tab bar the content area starts under BOTH the title bar row and the tab bar: the shell's toolbar
        // goes below them (the content view extends under the transparent title bar).
        let inset: CGFloat = visible ? max(0, delta) : 0
        if session.topInset != inset { session.topInset = inset }
    }


    func positionTrafficLights() {
        guard let window else { return }
        updateTabBarInset()
        // With a tab bar the lights stay where AppKit puts them (above the toolbar).
        if session.topInset > 0 { return }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        guard let close = window.standardWindowButton(.closeButton), let bar = close.superview else { return }
        let barHeight = bar.frame.height
        let wanted = (Theme.toolbarH - close.frame.height) / 2
        var x: CGFloat = 20
        for k in kinds {
            guard let b = window.standardWindowButton(k) else { continue }
            // Titlebar view is bottom-anchored at the window's top edge: y from its bottom.
            b.setFrameOrigin(NSPoint(x: x, y: barHeight - wanted - b.frame.height))
            x += b.frame.width + 8
        }
    }

    // MARK: Showing: lay the document out first (D20), then show

    private var shown = false
    override func showWindow(_ sender: Any?) {
        if shown { super.showWindow(sender); return }
        shown = true
        window?.contentView?.layoutSubtreeIfNeeded()
        Task { @MainActor in
            await controller.layOutWholeDocument(onNeedsIndicator: { self.display(sender) })
            display(sender)
        }
    }

    static let tabbingIdentifier = "io.fountainstudio.document"

    /// The frontmost other document window: the host of a new tab.
    private var tabHost: NSWindow? {
        guard let window else { return nil }
        return NSApp.orderedWindows.first {
            $0 !== window && $0.isVisible && !$0.isMiniaturized && $0.tabbingIdentifier == Self.tabbingIdentifier
                && $0.windowController is DocumentWindowController
        }
    }

    private func display(_ sender: Any?) {
        // New, Open, Open Recent and a drop open as a tab of the frontmost document window, whatever the system's
        // "Prefer tabs" setting says: the window is attached explicitly before it is shown.
        if let window, window.tabGroup?.windows.count ?? 1 <= 1, let host = tabHost {
            host.addTabbedWindow(window, ordered: .above)
        }
        super.showWindow(sender)
        positionTrafficLights()
        window?.makeFirstResponder(controller.textView)
    }
}
