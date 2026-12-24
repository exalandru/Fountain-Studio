import AppKit
import FountainAppModel
import FountainEditor

/// Boxes an `AppCommand` for `NSMenuItem.representedObject`.
final class CommandBox: NSObject {
    let command: AppCommand
    init(_ command: AppCommand) { self.command = command }
}

extension DocumentWindowController: NSMenuItemValidation {
    /// Runs a command on this window. The menu bar, the toolbar and the palette all come here.
    func perform(_ command: AppCommand) {
        let tv = controller.textView
        switch command {
        case .newDocument: NSDocumentController.shared.newDocument(nil)
        case .openDocument: NSDocumentController.shared.openDocument(nil)
        case .save: document_?.save(nil)
        case .saveAs: document_?.saveAs(nil)
        case .revert: document_?.revertToSaved(nil)
        case .exportPDF: openExport()
        case .createProjectHere: createProjectHere()
        case .showVersions: session.versionsOpen ? closeVersions() : openVersions()
        case .lockProduction: document_?.lockForProduction()
        case .issueRevision: document_?.issueRevision()
        case .unlockProduction: document_?.unlockProduction()
        case .find, .replace:
            window?.makeFirstResponder(tv)
            let item = NSMenuItem()
            item.tag = command == .find ? 1 : 12  // NSTextFinder.Action.showFindInterface / showReplaceInterface
            tv.performTextFinderAction(item)
        case .showView(let v):
            session.view = v
            if v == .script { window?.makeFirstResponder(tv) }
        case .toggleNavigator:
            if session.view != .script { session.view = .script; session.showNavigator = true } else { session.showNavigator.toggle() }
        case .toggleInspector: session.inspectorShown.toggle()
        case .focusMode: setFocus(!session.focusMode)
        case .typewriterMode: controller.options.typewriter.toggle(); displayChanged()
        case .toggleNotes: controller.options.showNotes.toggle(); displayChanged()
        case .toggleBoneyard: controller.options.showBoneyard.toggle(); displayChanged()
        case .toggleSynopses: controller.options.showSynopses.toggle(); displayChanged()
        case .toggleSections: controller.options.showSections.toggle(); displayChanged()
        case .toggleSectionsAndSynopses:
            let on = !(controller.options.showSections && controller.options.showSynopses)
            controller.options.showSections = on
            controller.options.showSynopses = on
            displayChanged()
        case .toggleSceneNumbers: controller.options.showSceneNumbers.toggle(); displayChanged()
        case .toggleFormatted: controller.options.formatted.toggle(); displayChanged()
        case .paperNight: controller.options.paper = .night; displayChanged()
        case .paperWhite: controller.options.paper = .white; displayChanged()
        case .zoomIn: setZoom(ZoomSteps.larger(than: controller.options.zoom))
        case .zoomOut: setZoom(ZoomSteps.smaller(than: controller.options.zoom))
        case .actualSize: setZoom(1)
        case .formatBold: format(.bold)
        case .formatItalic: format(.italic)
        case .formatUnderline: format(.underline)
        case .setElement(let e):
            if session.view == .script, controller.setElement(BarElement.allCases[e.rawValue - 1]) {
                window?.makeFirstResponder(tv)
            }
        case .commandPalette: session.paletteOpen.toggle()
        case .showAssistant:
            if session.view == .bible || session.view == .ideas { session.view = .script }
            session.showInspector = true
            session.inspectorTab = .assistant
        case .assistantSettings: openAssistantSettings()
        case .runSynonyms: assistant.openTool(.synonyms)
        case .runRewrite: assistant.openTool(.rewrite)
        case .runAsk: assistant.openTool(.ask)
        case .readAloud: readAloud.toggle()
        case .readScene: readAloud.start(.sceneStart)
        case .readSelection: readAloud.start(.selection)
        case .readPrevious: readAloud.previous()
        case .readNext: readAloud.next()
        case .readStop: readAloud.stop()
        case .readingVoices: readAloud.openVoices()
        }
    }

    /// B / I / U on the selection; an empty selection only says so in the status bar.
    func format(_ mark: InlineMark) {
        guard session.view == .script else { return }
        window?.makeFirstResponder(controller.textView)
        if controller.applyFormat(mark) == .emptySelection {
            session.statusMessage = Loc.string("formatting.selectText")
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                session.statusMessage = nil
            }
        }
        selectionChanged()
    }

    /// Zoom of the desk: stored once (`display.zoom`) and applied to every window.
    func setZoom(_ value: Double) {
        controller.options.zoom = ZoomSteps.nearest(value)
        displayChanged()
        NotificationCenter.default.post(name: .preferencesChanged, object: nil)
    }

    /// Mirrors the editor options into the session (the popover reads them) and remembers them.
    func displayChanged() {
        mirrorDisplay()
        DisplayDefaults.save(controller.options)
    }

    /// Mirrors the editor options into the session without storing anything.
    func mirrorDisplay() {
        let o = controller.options
        var d = session.display
        d.typewriter = o.typewriter
        d.sceneNumbers = o.showSceneNumbers
        d.sectionsAndSynopses = o.showSections && o.showSynopses
        d.notes = o.showNotes
        d.boneyard = o.showBoneyard
        d.formatted = o.formatted
        d.zoom = o.zoom
        d.paperWhite = o.paper == .white
        session.display = d
    }

    /// Selection tool state: shown above a non-empty selection of the script view.
    func selectionChanged() {
        let r = controller.textView.selectedRange()
        let show = r.length > 0 && session.view == .script && !session.focusMode
        guard show else {
            if session.hasSelection { session.hasSelection = false }
            if !session.litMarks.isEmpty { session.litMarks = [] }
            return
        }
        session.litMarks = Set(controller.activeMarks.map { $0 == .bold ? "bold" : $0 == .italic ? "italic" : "underline" })
        if let rect = controller.selectionAnchor() { session.selectionAnchor = rect }
        session.hasSelection = true
    }

    func setFocus(_ on: Bool) {
        guard session.focusMode != on else { return }
        controller.dismissPeek()
        if on { session.view = .script }
        session.focusMode = on
        controller.options.focus = on
        window?.makeFirstResponder(controller.textView)
    }

    func isEnabled(_ command: AppCommand) -> Bool {
        switch command {
        case .setElement: return session.view == .script
        case .formatBold, .formatItalic, .formatUnderline: return session.view == .script
        case .zoomIn: return session.view == .script && controller.options.zoom < ZoomSteps.maximum - 0.0001
        case .zoomOut: return session.view == .script && controller.options.zoom > ZoomSteps.minimum + 0.0001
        case .actualSize: return session.view == .script && abs(controller.options.zoom - 1) > 0.0001
        case .save, .saveAs: return true
        case .createProjectHere: return document_.map { $0.fileURL != nil && $0.projectSession == nil } ?? false
        case .lockProduction: return session.revision == nil
        case .issueRevision, .unlockProduction: return session.revision != nil
        case .revert: return document_.map { $0.fileURL != nil && $0.isDocumentEdited } ?? false
        case .readSelection: return session.view == .script && controller.textView.selectedRange().length > 0
        case .readPrevious, .readNext, .readStop: return readAloud.isActive
        default: return true
        }
    }

    func isChecked(_ command: AppCommand) -> Bool? {
        let o = controller.options
        switch command {
        case .toggleNotes: return o.showNotes
        case .toggleBoneyard: return o.showBoneyard
        case .toggleSynopses: return o.showSynopses
        case .toggleSections: return o.showSections
        case .toggleSceneNumbers: return o.showSceneNumbers
        case .toggleFormatted: return o.formatted
        case .typewriterMode: return o.typewriter
        case .focusMode: return session.focusMode
        case .toggleNavigator: return session.showNavigator && session.view == .script
        case .toggleInspector: return session.inspectorShown
        case .showView(let v): return session.view == v
        case .toggleSectionsAndSynopses: return o.showSections && o.showSynopses
        case .paperNight: return o.paper == .night
        case .paperWhite: return o.paper == .white
        default: return nil
        }
    }

    /// The caret moves to `offset` (navigator, palette); the editor scrolls there. Leaves Board / Timeline / Bible.
    func goTo(offset: Int) {
        if session.view != .script { session.view = .script }
        controller.reveal(offset: offset)
    }

    /// The Ideas view with `id` selected (the Context tab's related ideas): the filters are cleared so that the card shows.
    func showIdea(_ id: String) {
        session.ideasKindFilter = .all
        session.ideasCollection = nil
        session.ideasSelection = id
        perform(.showView(.ideas))
    }

    /// A scene of another script of the project (the Bible's "Appears in"): that script opens like any other (a tab of
    /// this window, or its own window when it is already open) and its caret goes to the scene. A scene of this
    /// script just goes there.
    func openScene(inScript path: String, offset: Int) {
        guard let document = document_, let project = document.projectSession, !path.isEmpty, path != document.projectPath else {
            goTo(offset: offset)
            return
        }
        let url = project.layout.root.appendingPathComponent(path)
        openDocument(url) { opened, error in
            guard let opened = opened as? FountainDocument, let wc = opened.shellWindowController else {
                if let error { NSApp.presentError(error) }
                return
            }
            // A script that has just been opened is laid out first (a no-op when it already is).
            Task { @MainActor in
                await opened.controller.layOutWholeDocument()
                wc.goTo(offset: offset)
            }
        }
    }

    /// A click on a Board card or a Timeline scene: the caret goes to the scene's heading, the view stays
    /// (the inspector and the status bar follow the caret).
    func selectScene(offset: Int) {
        controller.textView.setSelectedRange(NSRange(location: offset, length: 0))
        session.caretMoved(to: offset)
    }

    /// A drop on the Board / Timeline (I4): ONE text edit through the editor, undoable with ⌘Z. The
    /// analysis is refreshed at once so the cards settle without waiting for the typing delay.
    @discardableResult
    func moveScene(id: String, relativeTo anchor: String, after: Bool, label: String) -> Bool {
        guard let caret = controller.moveScene(id: id, relativeTo: anchor, after: after, actionName: Loc.string("board.moveScene"))
        else { return false }
        session.caretMoved(to: caret)
        session.statusMessage = Loc.format("board.moved", label)
        Task { @MainActor in
            await session.analyzeNow(controller.lex)
            try? await Task.sleep(for: .seconds(3))
            session.statusMessage = nil
        }
        return true
    }

    // MARK: Menu bar

    @objc func performCommand(_ sender: NSMenuItem) {
        if let box = sender.representedObject as? CommandBox { perform(box.command) }
    }

    @objc func focusNavigatorFilter(_ sender: Any?) {
        session.view = .script
        session.showNavigator = true
        session.filterFocusRequest += 1
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let box = item.representedObject as? CommandBox {
            if let checked = isChecked(box.command) { item.state = checked ? .on : .off }
            if box.command == .readAloud {
                item.title = Loc.string(!readAloud.isActive ? "menu.playback.read" : readAloud.isRunning ? "menu.playback.pause" : "menu.playback.resume")
            }
            return isEnabled(box.command)
        }
        if item.action == #selector(focusNavigatorFilter(_:)) { return true }
        // Paste reaches the window controller only when nothing editable has the focus: it is for the Bible's portraits.
        if item.action == #selector(paste(_:)) { return canPasteImage }
        return responds(to: item.action)
    }
}

/// The Display options, remembered per app (UserDefaults, `display.*`). Settings > Editor stores the same values.
enum DisplayDefaults {
    static let lineBarKey = "display.lineBar"

    static func load(into o: inout EditorOptions, from d: UserDefaults = .standard) {
        func bool(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: "display." + key) as? Bool ?? fallback }
        o.typewriter = bool("typewriter", false)
        o.showSceneNumbers = bool("sceneNumbers", true)
        o.showSections = bool("sections", false)
        o.showSynopses = bool("synopses", false)
        // Notes are never laid out in the page (D13): the option shows their markers and cards in the margin.
        o.showNotes = bool("showNotes", true)
        o.showBoneyard = bool("boneyard", false)
        o.formatted = bool("formatted", true)
        o.paper = (d.string(forKey: "display.paper") == "white") ? .white : .night
        o.zoom = ZoomSteps.nearest(d.object(forKey: "display.zoom") as? Double ?? 1)
    }

    static func loadLineBar(from d: UserDefaults = .standard) -> Bool { d.object(forKey: lineBarKey) as? Bool ?? true }

    static func save(_ o: EditorOptions, to d: UserDefaults = .standard) {
        d.set(o.typewriter, forKey: "display.typewriter")
        d.set(o.showSceneNumbers, forKey: "display.sceneNumbers")
        d.set(o.showSections, forKey: "display.sections")
        d.set(o.showSynopses, forKey: "display.synopses")
        d.set(o.showNotes, forKey: "display.showNotes")
        d.set(o.showBoneyard, forKey: "display.boneyard")
        d.set(o.formatted, forKey: "display.formatted")
        d.set(o.paper == .white ? "white" : "night", forKey: "display.paper")
        d.set(o.zoom, forKey: "display.zoom")
        // The Settings window follows the View menu and the Display popover.
        NotificationCenter.default.post(name: .displayDefaultsSaved, object: d)
    }
}
