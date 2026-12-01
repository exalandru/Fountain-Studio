import AppKit
import FountainAppModel
import FountainStore

/// The small name prompt of "New script in …" and "New collection…" (an alert with a text field, like the app's other
/// alerts). `error` is the reason the last try was refused; the prompt comes back with it.
struct NamePrompt {
    var title: String
    var message: String
    var placeholder: String
    var confirm: String
    var error: String?

    @MainActor static func run(_ prompt: NamePrompt) -> String? {
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = prompt.error ?? prompt.message
        alert.addButton(withTitle: prompt.confirm)
        alert.addButton(withTitle: Loc.string("migrate.cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = prompt.placeholder
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
}

/// The project navigation of the window (plan step 4): the popover of the project block, opening a script of the
/// project, a new script, a new collection, Reveal in Finder.
extension DocumentWindowController {
    private var project: ProjectSession? { document_?.projectSession }

    /// `<Name>.fountainproject`, the folder the footer reveals.
    var projectFolderName: String { project?.layout.folderName ?? "" }

    // MARK: Popover

    func toggleProjectPopover() {
        if session.projectPopoverOpen { closeProjectPopover() } else { openProjectPopover() }
    }

    func openProjectPopover() {
        guard project != nil else { return }
        refreshProjectPopover()
        session.projectPopoverOpen = true
    }

    func closeProjectPopover() { session.projectPopoverOpen = false }

    /// Esc: closes the popover when it is open (and no palette is above it) and gives the keyboard back to the editor.
    /// False = nothing to close, the key goes on. Called by the window's Esc key monitor.
    func escapeClosesProjectPopover() -> Bool {
        guard session.projectPopoverOpen, !session.paletteOpen else { return false }
        closeProjectPopover()
        window?.makeFirstResponder(controller.textView)
        return true
    }

    /// Makes the popover's model from the project's index, the file dates and the scripts open in any window. Called when
    /// it opens and whenever the index changes.
    func refreshProjectPopover() {
        guard let project, let name = session.projectName else { session.projectPopover = nil; return }
        var modified: [String: Date] = [:]
        for script in project.index.scripts {
            let url = project.layout.root.appendingPathComponent(script.path)
            modified[script.path] = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        session.projectPopover = ProjectPopoverModel(
            index: project.index, projectName: name, currentPath: session.projectScriptPath,
            openPaths: Set(project.attachedDocuments.compactMap(\.projectPath)), modified: modified)
    }

    /// The project's index was rebuilt: a popover that is open follows it.
    func projectIndexChanged() { if session.projectPopoverOpen { refreshProjectPopover() } }

    // MARK: Opening

    /// A click on a script of the popover: it opens as a tab of this window, or is brought to the front when a window
    /// already shows it. The script of this window just closes the popover.
    func openProjectScript(_ path: String) {
        closeProjectPopover()
        guard let document = document_, let project = document.projectSession, path != document.projectPath else { return }
        openDocument(project.layout.root.appendingPathComponent(path)) { opened, error in
            if let error { NSApp.presentError(error); return }
            (opened as? FountainDocument)?.shellWindowController?.window?.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: New script, new collection

    /// "New script in <collection>…": asks for a name (asks again when the name is refused) and creates it.
    func newScript(in collection: String?) {
        closeProjectPopover()
        guard project != nil else { return }
        let title = collection ?? Loc.string("project.root.name")
        var prompt = NamePrompt(
            title: Loc.format("project.newScript.title", title), message: Loc.string("project.newScript.message"),
            placeholder: Loc.string("project.newScript.placeholder"), confirm: Loc.string("project.newScript.confirm"))
        while let typed = askName(prompt) {
            switch createScript(named: typed, in: collection) {
            case .success: return
            case .failure(let failure): prompt.error = failure.errorDescription
            }
        }
    }

    /// Creates `<collection>/<name>.fountain` and opens it as a tab of this window; it joins the project's session when
    /// it opens. The one path of the prompt, the capture hook and the tests.
    @discardableResult
    func createScript(named typed: String, in collection: String?) -> Result<URL, ProjectFolderOps.Failure> {
        guard let project else { return .failure(.disk(Loc.string("project.create.noProject"))) }
        let result = ProjectFolderOps.createScript(named: typed, collection: collection, root: project.layout.root)
        if case .success(let url) = result {
            project.scriptsChanged()
            openDocument(url) { opened, error in
                if let error { NSApp.presentError(error); return }
                (opened as? FountainDocument)?.shellWindowController?.window?.makeKeyAndOrderFront(nil)
            }
        }
        return result
    }

    /// "New collection…": asks for a folder name, creates it, then asks for the first script of it straight away (the
    /// prompt is chained: a collection nobody can see is of no use, the project lists collections by their scripts).
    func newCollection() {
        closeProjectPopover()
        guard project != nil else { return }
        var prompt = NamePrompt(
            title: Loc.string("project.newCollection.title"), message: Loc.string("project.newCollection.message"),
            placeholder: Loc.string("project.newCollection.placeholder"), confirm: Loc.string("project.newCollection.confirm"))
        while let typed = askName(prompt) {
            switch createCollection(named: typed) {
            case .success(let url):
                newScript(in: url.lastPathComponent)
                return
            case .failure(let failure): prompt.error = failure.errorDescription
            }
        }
    }

    @discardableResult
    func createCollection(named typed: String) -> Result<URL, ProjectFolderOps.Failure> {
        guard let project else { return .failure(.disk(Loc.string("project.create.noProject"))) }
        let result = ProjectFolderOps.createCollection(named: typed, root: project.layout.root)
        if case .success = result { project.scriptsChanged() }
        return result
    }

    // MARK: Finder

    /// "Reveal “<project>.fountainproject” in Finder".
    func revealProject() {
        closeProjectPopover()
        guard let project else { return }
        NSWorkspace.shared.activateFileViewerSelecting([project.layout.folder])
    }
}
