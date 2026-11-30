import AppKit
import FountainAppModel
import UniformTypeIdentifiers

/// Portraits arrive by the file panel, a drop, or the pasteboard; every route ends in
/// `FountainDocument.setBiblePortrait`, which shrinks and re-encodes before anything is stored.
extension DocumentWindowController {
    /// Largest source file read into memory (a portrait is shrunk to far less before it is stored).
    static let maxPortraitSource = 64_000_000

    func choosePortrait(for entry: String) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.message = Loc.string("bible.portrait.choose")
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.portrait(fromFile: url, entry: entry) }
        }
    }

    func portrait(fromFile url: URL, entry: String) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= Self.maxPortraitSource, let data = try? Data(contentsOf: url) else {
            session.statusMessage = Loc.string(size > Self.maxPortraitSource ? "bible.image.tooLarge" : "bible.image.unreadable")
            return
        }
        document_?.setBiblePortrait(entry, from: data)
    }

    /// A drop on a card or on the inspector's portrait: a file (from Finder) or image data (from a browser).
    func dropPortrait(_ providers: [NSItemProvider], entry: String) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                    guard let url else { return }
                    Task { @MainActor in self?.portrait(fromFile: url, entry: entry) }
                }
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
                    guard let data else { return }
                    Task { @MainActor in self?.document_?.setBiblePortrait(entry, from: data) }
                }
                return true
            }
        }
        return false
    }

    /// ⌘V in the Bible view (nothing editable has the focus): an image, or the file of one, becomes the portrait
    /// of the selected sheet.
    @objc func paste(_ sender: Any?) {
        guard session.view == .bible, let id = session.bibleSelection, !session.bibleReadOnly else {
            NSSound.beep()
            return
        }
        let board = NSPasteboard.general
        if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first {
            portrait(fromFile: url, entry: id)
        } else if let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
            document_?.setBiblePortrait(id, from: data)
        } else {
            NSSound.beep()
        }
    }
}
