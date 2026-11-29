import AppKit
import FountainAppModel
import FountainCore
import FountainEditor

enum DocumentError: LocalizedError {
    case notUTF8

    var errorDescription: String? {
        switch self {
        case .notUTF8: return Loc.string("document.error.notUTF8")
        }
    }
    var recoverySuggestion: String? {
        switch self {
        case .notUTF8: return Loc.string("document.error.notUTF8.hint")
        }
    }
}

/// One screenplay: a plain `.fountain` file (D4). The editor's text storage holds exactly the file's
/// text, so the bytes written are the bytes read unless the author edited (I2).
@MainActor
final class FountainDocument: NSDocument {
    let controller: FountainEditorController
    let session = SessionModel()

    /// Asked when the file changed on disk while the document has unsaved edits: true = reload from disk.
    /// A test seam; the app asks with an alert.
    var confirmReload: (FountainDocument) -> Bool = { document in document.askToReload() }

    /// Modification date of the disk version already offered to the author (so one change asks once).
    private var askedAbout: Date?

    override init() {
        // Notes are not laid out in the page (D13; the margin display is Step 3b): hidden unless the author turns them on.
        var options = EditorOptions()
        DisplayDefaults.load(into: &options)
        controller = FountainEditorController(text: "", options: options)
        super.init()
        undoManager = controller.undoManager
        controller.onTextChanged = { [weak self] in self?.textDidChange() }
        // The words at the right of the completion rows come from the UI catalog (EN + FR, I9).
        controller.completionTagLabel = { Loc.string("completion.tag." + $0.rawValue) }
        session.format = controller.options.format
        session.display = Self.display(of: controller.options)
    }

    static func display(of o: EditorOptions) -> SessionModel.Display {
        var d = SessionModel.Display()
        d.typewriter = o.typewriter
        d.sceneNumbers = o.showSceneNumbers
        d.sectionsAndSynopses = o.showSections && o.showSynopses
        d.notes = o.showNotes
        d.boneyard = o.showBoneyard
        d.formatted = o.formatted
        d.paperWhite = o.paper == .white
        return d
    }

    override class var autosavesInPlace: Bool { true }
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { false }

    // MARK: Read / write (I2)

    nonisolated override func read(from data: Data, ofType typeName: String) throws {
        // `canConcurrentlyReadDocuments` is false: NSDocument reads on the main thread.
        try MainActor.assumeIsolated {
            let text = decodeFountainText(data)
            // Invalid UTF-8 would be replaced by U+FFFD and written back as different bytes: refuse instead.
            guard data.elementsEqual(text.utf8) else { throw DocumentError.notUTF8 }
            controller.load(text: text)
            session.documentName = displayName
            session.isEdited = false
            session.textChanged(controller.lex)
        }
    }

    nonisolated override func data(ofType typeName: String) throws -> Data {
        MainActor.assumeIsolated { Data(controller.encodedBytes()) }
    }

    // MARK: State

    private func textDidChange() {
        session.textChanged(controller.lex)
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        session.isEdited = isDocumentEdited
    }

    // MARK: Windows

    override func makeWindowControllers() {
        let wc = DocumentWindowController(document: self)
        addWindowController(wc)
    }

    var shellWindowController: DocumentWindowController? {
        windowControllers.first as? DocumentWindowController
    }

    // MARK: External edits (NSFilePresenter)

    nonisolated override func presentedItemDidChange() {
        // NSDocument's own reaction (silent reload when unedited, a prompt only at the next save when
        // edited) is replaced by one rule: unedited reloads, edited asks now.
        Task { @MainActor in self.handleExternalChange() }
    }

    /// Compares the file on disk with the text held. Public to the tests.
    func handleExternalChange() {
        guard let url = fileURL, let disk = try? Data(contentsOf: url) else { return }
        // (Not `url.resourceValues`: a URL object caches what it read.)
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if disk.elementsEqual(controller.encodedBytes()) {
            fileModificationDate = modified
            return
        }
        if !isDocumentEdited {
            reload(from: url)
        } else if askedAbout != modified {
            askedAbout = modified
            if confirmReload(self) { reload(from: url) }
        }
    }

    private func reload(from url: URL) {
        guard let type = fileType else { return }
        do {
            try revert(toContentsOf: url, ofType: type)
            askedAbout = nil
        } catch {
            presentError(error)
        }
    }

    private func askToReload() -> Bool {
        let alert = NSAlert()
        alert.messageText = Loc.format("document.external.title", displayName ?? "")
        alert.informativeText = Loc.string("document.external.message")
        alert.addButton(withTitle: Loc.string("document.external.keep"))
        alert.addButton(withTitle: Loc.string("document.external.reload"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// Maps the plain Fountain type to `FountainDocument` (the Info.plist names the class too).
@MainActor
final class FountainDocumentController: NSDocumentController {
    override func documentClass(forType typeName: String) -> AnyClass? { FountainDocument.self }
    override var defaultType: String? { FountainDocument.fountainType }
}

extension FountainDocument {
    static let fountainType = "com.exalandru.fountainstudio.fountain-screenplay"
}
