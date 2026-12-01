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

    /// Whether ⌘V has a target in the Bible view: the Brief takes mood images, the sheets' segments take the portrait of the
    /// selected sheet.
    var canPasteImage: Bool {
        guard session.view == .bible, !session.bibleReadOnly else { return false }
        return session.bibleTab == .brief || (session.bibleTab.isGallery && session.bibleSelection != nil)
    }

    /// ⌘V in the Bible view (nothing editable has the focus): an image, or the file of one, becomes a mood image of the
    /// Brief, or the portrait of the selected sheet.
    @objc func paste(_ sender: Any?) {
        guard canPasteImage else {
            NSSound.beep()
            return
        }
        let target: (Data) -> Void
        let fromFile: (URL) -> Void
        if session.bibleTab == .brief {
            target = { [weak self] in self?.document_?.addMoodImage(from: $0) }
            fromFile = { [weak self] in self?.moodImage(fromFile: $0) }
        } else if let id = session.bibleSelection {
            target = { [weak self] in self?.document_?.setBiblePortrait(id, from: $0) }
            fromFile = { [weak self] in self?.portrait(fromFile: $0, entry: id) }
        } else {
            NSSound.beep()
            return
        }
        let board = NSPasteboard.general
        if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first {
            fromFile(url)
        } else if let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
            target(data)
        } else {
            NSSound.beep()
        }
    }

    // MARK: Mood images of the Brief (same normaliser, same 2 MB rule as portraits; stored in `moods/`)

    func chooseMoodImage() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.message = Loc.string("brief.mood.choose")
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.moodImage(fromFile: url) }
        }
    }

    func moodImage(fromFile url: URL) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= Self.maxPortraitSource, let data = try? Data(contentsOf: url) else {
            session.statusMessage = Loc.string(size > Self.maxPortraitSource ? "bible.image.tooLarge" : "bible.image.unreadable")
            return
        }
        document_?.addMoodImage(from: data)
    }

    /// A drop on the Brief's mood grid: a file (from Finder) or image data (from a browser).
    func dropMoodImage(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                    guard let url else { return }
                    Task { @MainActor in self?.moodImage(fromFile: url) }
                }
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
                    guard let data else { return }
                    Task { @MainActor in self?.document_?.addMoodImage(from: data) }
                }
                return true
            }
        }
        return false
    }
}
