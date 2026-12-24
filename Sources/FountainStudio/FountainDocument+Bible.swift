import AppKit
import FountainAppModel
import FountainCore
import FountainStore
import ImageIO

/// A portrait file to write (`data`) or remove (nil), by its name inside `bible/`.
struct BibleImageChange {
    var name: String
    var data: Data?
}

/// The Bible's edits. The bible belongs to the PROJECT (plan Q2): a member's edit goes through the project session (its
/// undo manager, its write), and a loose script has no bible to edit: every edit is refused (no door is open).
extension FountainDocument {
    /// The sheets this script works on: the project's for a member, nothing for a loose script.
    private var currentBible: BibleFile { projectSession?.bible ?? BibleFile() }
    var isBibleEditable: Bool { projectSession.map { !$0.isReadOnly } ?? false }

    /// The bytes of a portrait of the project's bible: a write still waiting for the next flush, else the file in
    /// `bible/`. A loose script has none.
    func bibleImageData(_ name: String) -> Data? { projectSession?.imageData(name) }

    private static let thumbnails: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        return cache
    }()

    /// The portrait scaled to `maxPixel` on its longest edge (cached; the gallery asks on every redraw).
    func bibleThumbnail(_ name: String, maxPixel: Int) -> NSImage? {
        thumbnail(name, folder: "bible", maxPixel: maxPixel) { bibleImageData(name) }
    }

    /// A mood image of the Brief, scaled the same way.
    func moodThumbnail(_ name: String, maxPixel: Int) -> NSImage? {
        thumbnail(name, folder: "moods", maxPixel: maxPixel) { projectSession?.moodData(name) }
    }

    private func thumbnail(_ name: String, folder: String, maxPixel: Int, data: () -> Data?) -> NSImage? {
        let key = "\(ObjectIdentifier(self).hashValue)|\(folder)|\(name)|\(maxPixel)|\(session.bibleImageRevision)" as NSString
        if let hit = Self.thumbnails.object(forKey: key) { return hit }
        guard let data = data(),
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ] as CFDictionary)
        else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        Self.thumbnails.setObject(image, forKey: key)
        return image
    }

    // MARK: Editing

    /// Applies `change` to the bible; false (and no undo step) when it changes nothing or cannot be done.
    @discardableResult
    func editBible(_ actionKey: String, images: [BibleImageChange] = [], _ change: (inout BibleFile) -> Bool) -> Bool {
        guard let projectSession else {
            session.statusMessage = Loc.string("bible.loose.refused")
            return false
        }
        return projectSession.editBible(actionKey, images: images, change)
    }

    /// Creates a sheet (or finds the one that already has the name) and selects it.
    @discardableResult
    func createBibleEntry(kind: BibleEntryKind, name: String) -> String? {
        let analysis = session.analysis
        var created: String?
        let applied = editBible("bible.undo.add") { bible in
            let before = bible.entries.count
            created = BibleEdits.add(&bible, kind: kind, name: name, analysis: analysis)
            return bible.entries.count != before
        }
        // Nothing was added (the name already has a sheet, or the project is read-only): the existing sheet, if any.
        if !applied { created = currentBible.entries.first { $0.kind == kind && BibleModel.covered($0).contains(BibleModel.key(name)) }?.id }
        if let created { session.bibleSelection = created; session.bibleTab = BibleTab(kind: kind); session.showSheetInspector = true }
        return created
    }

    func renameBibleEntry(_ id: String, to name: String) {
        editBible("bible.undo.rename") { BibleEdits.rename(&$0, id: id, to: name) }
    }

    func addBibleAlias(_ id: String, _ alias: String) {
        editBible("bible.undo.alias") { BibleEdits.addAlias(&$0, id: id, alias: alias) }
    }

    func removeBibleAlias(_ id: String, _ alias: String) {
        editBible("bible.undo.alias") { BibleEdits.removeAlias(&$0, id: id, alias: alias) }
    }

    func setBibleField(_ id: String, field: String, text: String) {
        editBible("bible.undo.field") { BibleEdits.setField(&$0, id: id, field: field, text: text) }
    }

    func deleteBibleEntry(_ id: String) {
        guard let entry = currentBible.entries.first(where: { $0.id == id }) else { return }
        let images = entry.image.map { [BibleImageChange(name: $0, data: nil)] } ?? []
        if editBible("bible.undo.delete", images: images, { BibleEdits.delete(&$0, id: id) != nil }), session.bibleSelection == id {
            session.bibleSelection = nil
        }
    }

    func removeBiblePortrait(_ id: String) {
        guard let name = currentBible.entries.first(where: { $0.id == id })?.image else { return }
        editBible("bible.undo.portrait", images: [BibleImageChange(name: name, data: nil)]) {
            BibleEdits.setImage(&$0, id: id, image: nil)
        }
    }

    /// Downscales and re-encodes `source` (off the main thread), then stores it as the portrait of the sheet.
    /// A failure says so in the status bar; nothing is written.
    func setBiblePortrait(_ id: String, from source: Data) {
        guard isBibleEditable else {
            session.statusMessage = projectSession?.readOnlyMessage ?? Loc.string("bible.loose.refused")
            return
        }
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<BiblePortrait.Output, BiblePortrait.Failure> in
                do { return .success(try BiblePortrait.normalise(source)) } catch { return .failure(error as? BiblePortrait.Failure ?? .unreadable) }
            }.value
            guard let self else { return }
            switch result {
            case .failure(let failure):
                self.session.statusMessage = Loc.string(failure == .tooLarge ? "bible.image.tooLarge" : "bible.image.unreadable")
            case .success(let output):
                self.storeBiblePortrait(id, output)
            }
        }
    }

    func storeBiblePortrait(_ id: String, _ output: BiblePortrait.Output) {
        guard let entry = currentBible.entries.first(where: { $0.id == id }) else { return }
        let name = bibleImageName(id: id, ext: output.ext)
        var images = [BibleImageChange(name: name, data: output.data)]
        if let old = entry.image, old != name { images.append(BibleImageChange(name: old, data: nil)) }
        editBible("bible.undo.portrait", images: images) { bible in
            // The picture of the sheet changed even when the name did not: always an edit.
            guard let i = bible.entries.firstIndex(where: { $0.id == id }) else { return false }
            bible.entries[i].image = name
            bible.entries[i].updatedAt = BibleEdits.now()
            return true
        }
    }
}
