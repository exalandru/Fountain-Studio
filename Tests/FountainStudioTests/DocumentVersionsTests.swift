import AppKit
import FountainAppModel
import FountainCore
import FountainStore
import Foundation
import Testing
@testable import FountainEditor
@testable import FountainStudio

/// Versions and production revisions through the real NSDocument: every change goes through `updateCompanions`, a restore is
/// one text edit and one undo step, a lock is numbering + a version + the revision in `project.json`.
@MainActor
@Suite(.serialized) struct DocumentVersionsTests {
    static let type = FountainDocument.fountainType
    static let text = "Title: Le Phare\n\nINT. HALL - JOUR\n\nJulie attend.\n\nJULIE\nOn y va ?\n\nEXT. RUE - NUIT\n\nIl pleut.\n"

    func open(_ dir: URL, text: String = DocumentVersionsTests.text) throws -> (FountainDocument, URL) {
        let url = dir.appendingPathComponent("s.fountain")
        try Data(text.utf8).write(to: url)
        return (try Self.open(url), url)
    }

    /// Opens a document that never asks the author anything: a test deletes its folder while the document still holds changes,
    /// and the presenter would otherwise raise the "reload companions?" alert, a modal loop that stops the whole test process.
    static func open(_ url: URL) throws -> FountainDocument {
        let doc = try DocumentCompanionTests.open(url)
        doc.confirmCompanionReload = { _ in false }
        return doc
    }

    func save(_ doc: FountainDocument, _ url: URL) throws {
        try doc.writeSafely(to: url, ofType: Self.type, for: .saveOperation)
    }

    func scratch() throws -> URL { try DocumentCompanionTests.scratch() }

    @Test func takeRenameDeleteGoThroughTheCompanionDoorAndSurviveASave() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try open(dir)
        let layout = CompanionLayout(script: url)
        let entry = try #require(doc.takeVersion(named: "Avant l’acte III"))
        DocumentTests.settle()
        #expect(doc.isDocumentEdited && doc.companionsDirty.contains(.versions), "a version is a companion change")
        #expect(!FileManager.default.fileExists(atPath: layout.folder.path), "nothing on disk before the save")
        try save(doc, url)
        #expect(try Data(contentsOf: layout.versionsFolder.appendingPathComponent(entry.file)) == Data(Self.text.utf8))
        #expect(CompanionStore.load(layout).set.versions.versions.map(\.name) == ["Avant l’acte III"])

        #expect(doc.renameVersion(id: entry.id, to: "Acte 3"))
        try save(doc, url)
        let renamed = try #require(CompanionStore.load(layout).set.versions.versions.first)
        #expect(renamed.name == "Acte 3" && renamed.file != entry.file)
        #expect(!FileManager.default.fileExists(atPath: layout.versionsFolder.appendingPathComponent(entry.file).path), "the old file left")
        #expect(try Data(contentsOf: layout.versionsFolder.appendingPathComponent(renamed.file)) == Data(Self.text.utf8))

        #expect(doc.deleteVersion(id: entry.id))
        try save(doc, url)
        #expect(CompanionStore.load(layout).set.versions.versions.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: layout.versionsFolder.appendingPathComponent(renamed.file).path))
    }

    @Test func aVersionTakenBeforeTheFirstSaveWaitsAndCanBeReadBack() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try open(dir)
        let entry = try #require(doc.takeVersion(named: "x"))
        #expect(doc.versionText(entry) == Self.text, "readable from the pending write")
    }

    @Test func anUnsavedDocumentCannotTakeAVersion() throws {
        let doc = FountainDocument()
        doc.confirmCompanionReload = { _ in false }
        #expect(doc.takeVersion(named: "x") == nil)
        #expect(doc.session.statusMessage == Loc.string("versions.error.unsaved"))
    }

    @Test func theFiftyFirstVersionIsRefusedWithAMessage() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try open(dir)
        for k in 0..<maxVersions { #expect(doc.takeVersion(named: "v\(k)") != nil) }
        #expect(doc.takeVersion(named: "one more") == nil)
        #expect(doc.session.statusMessage == String(format: Loc.string("versions.error.limit"), maxVersions))
        #expect(doc.companions.versions.versions.count == maxVersions)
    }

    @Test func aNewerFormatProjectRefusesVersionChanges() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("s.fountain")
        try Data(Self.text.utf8).write(to: url)
        let layout = CompanionLayout(script: url)
        try FileManager.default.createDirectory(at: layout.folder, withIntermediateDirectories: true)
        try Data("{\"format\":9}".utf8).write(to: layout.projectFile)
        let doc = try Self.open(url)
        #expect(doc.takeVersion(named: "x") == nil)
        #expect(doc.companions.versions.versions.isEmpty)
    }

    @Test func restoringAVersionIsOneTextEditAndOneUndoStep() async throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try open(dir)
        let entry = try #require(doc.takeVersion(named: "base"))
        let c = doc.controller
        c.undoManager.groupsByEvent = false
        let ns = c.text as NSString
        let r = ns.range(of: "Il pleut.")
        #expect(c.applyTextEdits([TextEdit(range: r.location..<NSMaxRange(r), replacement: "Il neige.")], caret: 0, actionName: "Edit"))
        let edited = c.text
        let model = VersionsModel(document: doc)
        model.selectedID = entry.id
        for _ in 0..<200 where model.comparison == nil { try await Task.sleep(for: .milliseconds(20)) }
        let comparison = try #require(model.comparison)
        #expect(comparison.modified == 1)
        let undoDepthBefore = c.undoManager.canUndo
        #expect(model.restoreVersion())
        #expect(c.text == Self.text, "the whole text is the version's")
        c.undoManager.undo()
        #expect(c.text == edited, "ONE undo brings the edited text back")
        c.undoManager.undo()
        #expect(c.text == Self.text, "the next undo is the earlier edit, not a leftover step of the restore")
        _ = undoDepthBefore
    }

    @Test func restoringOneSceneChangesOnlyThatScene() async throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try open(dir)
        let entry = try #require(doc.takeVersion(named: "base"))
        let c = doc.controller
        c.undoManager.groupsByEvent = false
        var ns = c.text as NSString
        for (from, to) in [("Il pleut.", "Il neige."), ("Julie attend.", "Julie dort.")] {
            let r = ns.range(of: from)
            #expect(c.applyTextEdits([TextEdit(range: r.location..<NSMaxRange(r), replacement: to)], caret: 0, actionName: "Edit"))
            ns = c.text as NSString
        }
        let model = VersionsModel(document: doc)
        model.selectedID = entry.id
        for _ in 0..<200 where model.comparison == nil { try await Task.sleep(for: .milliseconds(20)) }
        model.selectedRow = model.comparison?.rows.firstIndex { $0.heading.contains("RUE") }
        #expect(model.canRestoreScene)
        let before = c.text
        #expect(model.restoreScene())
        #expect(c.text.contains("Il pleut.") && c.text.contains("Julie dort."), "only the street scene is back")
        c.undoManager.undo()
        #expect(c.text == before)
    }

    @Test func lockNumbersTheScenesTakesAVersionAndStoresTheRevision() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try open(dir)
        doc.controller.undoManager.groupsByEvent = false
        doc.lockForProduction()
        #expect(doc.controller.text.contains("INT. HALL - JOUR #1#") && doc.controller.text.contains("EXT. RUE - NUIT #2#"))
        let r = doc.companions.project.revision
        let locked = try #require(doc.lockedVersion)
        #expect(r.versionId == locked.id && r.colour == .blue && r.lockedAt == locked.date)
        #expect(doc.versionText(locked) == doc.controller.text, "the locked draft is the NUMBERED text")
        #expect(doc.session.revision?.colour == .blue && doc.controller.revision?.baseline == doc.controller.text)
        #expect(doc.controller.undoManager.undoActionName == Loc.string("revision.undo.lock"))
        // The numbering is one undo step.
        doc.controller.undoManager.undo()
        #expect(doc.controller.text == Self.text)
        doc.controller.undoManager.redo()
        try save(doc, url)
        let reopened = try Self.open(url)
        #expect(reopened.companions.project.revision.versionId == locked.id && reopened.session.revision?.colour == .blue)
        #expect(reopened.controller.revision != nil, "the editor shows the revision again after a reopen")
    }

    @Test func changedLinesAreMarkedAfterTheLockAndIssueMovesTheColourOn() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try open(dir)
        let c = doc.controller
        c.undoManager.groupsByEvent = false
        doc.lockForProduction()
        c.updateRevisionMarksNow()
        #expect(c.revisedLines.isEmpty)
        // A new scene without a number, then the revision is issued: it gets its letter and a version.
        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
        c.type("\nINT. CAVE - NUIT\n\nRien.\n")
        c.updateRevisionMarksNow()
        #expect(!c.revisedLines.isEmpty)
        let lockedBefore = doc.companions.project.revision.versionId
        var colours: [RevisionColour] = [doc.companions.project.revision.colour]
        doc.issueRevision()
        colours.append(doc.companions.project.revision.colour)
        #expect(colours == [.blue, .pink], "the sequence of production colours: blue, pink, yellow...")
        #expect(doc.companions.project.revision.versionId != lockedBefore)
        #expect(doc.controller.text.contains("INT. CAVE - NUIT #3#"), "the new scene is numbered (scenes 1 and 2 keep their numbers)")
        #expect(doc.companions.versions.versions.count == 2)
        let issued = try #require(doc.companions.versions.versions.first)
        #expect(issued.name == String(format: Loc.string("revision.issueName"), Loc.string("revision.colour.blue")))
        c.updateRevisionMarksNow()
        #expect(c.revisedLines.isEmpty, "the issued text is the new locked draft: nothing is marked")
        // The colour sequence of Electron.
        var walk: [RevisionColour] = [.blue]
        for _ in 0..<8 { walk.append(walk.last!.next) }
        #expect(walk == [.blue, .pink, .yellow, .green, .goldenrod, .buff, .salmon, .cherry, .blue])
    }

    @Test func unlockKeepsTheNumbersAndTheVersionsAndClearsTheMarks() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try open(dir)
        doc.controller.undoManager.groupsByEvent = false
        doc.lockForProduction()
        let numbered = doc.controller.text
        doc.unlockProduction()
        #expect(doc.companions.project.revision.versionId == nil && doc.companions.project.revision.lockedAt == nil)
        #expect(doc.controller.text == numbered, "the numbers stay in the screenplay")
        #expect(doc.companions.versions.versions.count == 1, "the locked draft stays in the versions")
        #expect(doc.session.revision == nil && doc.controller.revision == nil)
    }

    @Test func theLockedDraftCannotBeDeletedWhileLocked() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try open(dir)
        doc.lockForProduction()
        let locked = try #require(doc.lockedVersion)
        #expect(!doc.deleteVersion(id: locked.id))
        #expect(doc.companions.versions.versions.contains { $0.id == locked.id })
    }

    @Test func lockIsRefusedOnAnUnsavedDocumentOrWhenAlreadyLocked() throws {
        let fresh = FountainDocument()
        fresh.confirmCompanionReload = { _ in false }
        fresh.lockForProduction()
        #expect(fresh.session.revision == nil)
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try open(dir)
        doc.lockForProduction()
        let first = doc.companions.project.revision.versionId
        doc.lockForProduction()
        #expect(doc.companions.project.revision.versionId == first && doc.companions.versions.versions.count == 1)
        doc.issueRevision()
        doc.unlockProduction()
        doc.issueRevision()
        #expect(doc.session.statusMessage == Loc.string("revision.notLocked"))
    }

    @Test func aDamagedIndexBlocksTakingAndRepairRestoresIt() throws {
        let dir = try scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try open(dir)
        let entry = try #require(doc.takeVersion(named: "keep"))
        try save(doc, url)
        let layout = CompanionLayout(script: url)
        try Data("{ broken".utf8).write(to: layout.versionsIndexFile)
        let damaged = try Self.open(url)
        #expect(damaged.versionsIndexDamaged && damaged.companions.versions.versions.isEmpty)
        #expect(damaged.takeVersion(named: "blocked") == nil)
        #expect(damaged.session.statusMessage == Loc.string("versions.error.damaged"))
        #expect(damaged.repairVersions())
        #expect(!damaged.versionsIndexDamaged && damaged.companions.versions.versions.map(\.id) == [entry.id])
        #expect(try Data(contentsOf: layout.versionsFolder.appendingPathComponent("index.json.damaged")) == Data("{ broken".utf8))
        #expect(damaged.takeVersion(named: "after") != nil)
    }
}
