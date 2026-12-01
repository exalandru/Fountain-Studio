import AppKit
import FountainAppModel
import FountainCore
import FountainStore

/// The project's Brief, World and assistant switches, and the relations of a sheet: every edit goes through the project
/// session (its undo manager, its write), like the sheets', and a loose script has none to edit (no door is open).
extension FountainDocument {
    @discardableResult
    func editManifest(_ actionKey: String, images: [BibleImageChange] = [], _ change: (inout ManifestFile) -> Bool) -> Bool {
        guard let projectSession else {
            session.statusMessage = Loc.string("bible.loose.refused")
            return false
        }
        return projectSession.editManifest(actionKey, images: images, change)
    }

    @discardableResult
    func editWorld(_ actionKey: String, _ change: (inout WorldFile) -> Bool) -> Bool {
        guard let projectSession else {
            session.statusMessage = Loc.string("bible.loose.refused")
            return false
        }
        return projectSession.editWorld(actionKey, change)
    }

    // MARK: Brief

    func setLogline(_ text: String) { editManifest("brief.undo.logline") { BriefEdits.setLogline(&$0, text) } }

    func setCollectionNote(_ folder: String, note: String) { editManifest("brief.undo.collection") { BriefEdits.setCollection(&$0, folder: folder, note: note) } }

    func setCollectionFormat(_ folder: String, format: String) { editManifest("brief.undo.collection") { BriefEdits.setCollection(&$0, folder: folder, format: format) } }

    func addTheme(title: String, text: String) { editManifest("brief.undo.theme.add") { BriefEdits.addTheme(&$0, title: title, text: text) } }

    func setTheme(at index: Int, title: String, text: String) { editManifest("brief.undo.theme") { BriefEdits.setTheme(&$0, at: index, title: title, text: text) } }

    func removeTheme(at index: Int) { editManifest("brief.undo.theme.remove") { BriefEdits.removeTheme(&$0, at: index) } }

    func moveTheme(from: Int, to: Int) { editManifest("brief.undo.theme.move") { BriefEdits.moveTheme(&$0, from: from, to: to) } }

    func addTone(_ keyword: String) { editManifest("brief.undo.tone.add") { BriefEdits.addTone(&$0, keyword) } }

    func removeTone(_ keyword: String) { editManifest("brief.undo.tone.remove") { BriefEdits.removeTone(&$0, keyword) } }

    func addReference(title: String, year: String, note: String) { editManifest("brief.undo.reference.add") { BriefEdits.addReference(&$0, title: title, year: year, note: note) } }

    func setReference(at index: Int, title: String, year: String, note: String) {
        editManifest("brief.undo.reference") { BriefEdits.setReference(&$0, at: index, title: title, year: year, note: note) }
    }

    func removeReference(at index: Int) { editManifest("brief.undo.reference.remove") { BriefEdits.removeReference(&$0, at: index) } }

    /// The switch of one part of "What the assistant sees": one undo step.
    func setContextSwitch(_ key: ContextPartKey, on: Bool) { editManifest("sees.undo.switch") { BriefEdits.setSwitch(&$0, key, on: on) } }

    // MARK: Mood images

    /// Shrinks and re-encodes `source` (the portrait normaliser and its 2 MB rule), then stores it in `moods/` and names it in the
    /// Brief, in one undo step. A failure says so in the status bar; nothing is written.
    func addMoodImage(from source: Data) {
        guard projectSession.map({ !$0.isReadOnly }) ?? false else {
            session.statusMessage = projectSession?.readOnlyMessage ?? Loc.string("bible.loose.refused")
            return
        }
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<BiblePortrait.Output, BiblePortrait.Failure> in
                do { return .success(try BiblePortrait.normalise(source)) } catch { return .failure(error as? BiblePortrait.Failure ?? .unreadable) }
            }.value
            guard let self else { return }
            switch result {
            case .failure(let failure): self.session.statusMessage = Loc.string(failure == .tooLarge ? "bible.image.tooLarge" : "bible.image.unreadable")
            case .success(let output): self.storeMoodImage(output)
            }
        }
    }

    func storeMoodImage(_ output: BiblePortrait.Output) {
        let name = moodImageName(id: BriefEdits.newMoodID(), ext: output.ext)
        editManifest("brief.undo.mood.add", images: [BibleImageChange(name: name, data: output.data)]) { BriefEdits.addMood(&$0, name: name) }
    }

    func removeMoodImage(_ name: String) {
        editManifest("brief.undo.mood.remove", images: [BibleImageChange(name: name, data: nil)]) { BriefEdits.removeMood(&$0, name: name) }
    }

    // MARK: World

    func addRule(_ text: String) { editWorld("world.undo.rule.add") { WorldEdits.addRule(&$0, text: text) } }
    func setRule(_ id: String, text: String) { editWorld("world.undo.rule") { WorldEdits.setRule(&$0, id: id, text: text) } }
    func deleteRule(_ id: String) { editWorld("world.undo.rule.remove") { WorldEdits.deleteRule(&$0, id: id) } }
    func moveRule(_ id: String, onto target: String) { editWorld("world.undo.rule.move") { WorldEdits.moveRule(&$0, id: id, onto: target) } }

    func addEvent(label: String, title: String, text: String) { editWorld("world.undo.event.add") { WorldEdits.addEvent(&$0, label: label, title: title, text: text) } }
    func setEvent(_ id: String, label: String? = nil, title: String? = nil, text: String? = nil) {
        editWorld("world.undo.event") { WorldEdits.setEvent(&$0, id: id, label: label, title: title, text: text) }
    }
    func deleteEvent(_ id: String) { editWorld("world.undo.event.remove") { WorldEdits.deleteEvent(&$0, id: id) } }
    func addEventSheet(_ id: String, sheet: String) { editWorld("world.undo.event.sheet") { WorldEdits.addEventSheet(&$0, id: id, sheet: sheet) } }
    func removeEventSheet(_ id: String, sheet: String) { editWorld("world.undo.event.sheet") { WorldEdits.removeEventSheet(&$0, id: id, sheet: sheet) } }
    func removeEventSource(_ id: String, at index: Int) { editWorld("world.undo.event.source") { WorldEdits.removeEventSource(&$0, id: id, at: index) } }

    // MARK: Relations

    func addRelation(_ id: String, to target: String) { editBible("relation.undo.add") { RelationEdits.add(&$0, id: id, target: target) } }
    func setRelation(_ id: String, to target: String, text: String) { editBible("relation.undo.edit") { RelationEdits.setText(&$0, id: id, target: target, text: text) } }
    func removeRelation(_ id: String, to target: String) { editBible("relation.undo.remove") { RelationEdits.remove(&$0, id: id, target: target) } }
}
