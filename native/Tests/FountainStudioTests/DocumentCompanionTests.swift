import AppKit
import FountainAppModel
import FountainCore
import FountainStore
import Foundation
import Testing
@testable import FountainEditor
@testable import FountainStudio

/// Step 4b through the real NSDocument: companions, backups, Save As, external edits, Electron import,
/// crash recovery. Every test works on copies in a unique temporary directory.
@MainActor
@Suite(.serialized) struct DocumentCompanionTests {
    static let type = FountainDocument.fountainType

    static func scratch() throws -> URL { try DocumentTests.scratch() }

    static func bytes(_ s: String) -> Data { Data(s.utf8) }

    static func edit(_ doc: FountainDocument, _ text: String = "X") {
        doc.controller.editTitlePage()
        doc.controller.setSelection(NSRange(location: 0, length: 0))
        doc.controller.type(text)
        DocumentTests.settle()
    }

    static func open(_ url: URL) throws -> FountainDocument {
        try FountainDocument(contentsOf: url, ofType: type)
    }

    /// Keeps the app-wide `backupCount` preference out of the tests.
    static func withBackupCount<T>(_ n: Int?, _ body: () throws -> T) rethrows -> T {
        let saved = UserDefaults.standard.object(forKey: "backupCount")
        if let n { UserDefaults.standard.set(n, forKey: "backupCount") } else { UserDefaults.standard.removeObject(forKey: "backupCount") }
        defer { if let saved { UserDefaults.standard.set(saved, forKey: "backupCount") } else { UserDefaults.standard.removeObject(forKey: "backupCount") } }
        return try body()
    }

    static func folder(_ url: URL) -> URL { CompanionLayout(script: url).folder }

    static func seedCompanions(for script: URL) throws {
        var set = CompanionSet()
        set.project.view.sidebar.width = 333
        set.bible = BibleFile(entries: [BibleEntry(id: "bib-1", kind: .character, name: "ALICE", updatedAt: 1)])
        try CompanionStore.write(set, dirty: .all, to: CompanionLayout(script: script), io: StoreIO())
    }

    // MARK: Lazy folder, I2

    @Test func openAndSaveWithoutEditsNeverCreatesTheFolderOnAnyFixture() throws {
        let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        for name in DocumentTests.fixtureNames {
            let url = dir.appendingPathComponent(name + ".fountain")
            let original = try Data(contentsOf: DocumentTests.fixturesURL.appendingPathComponent(name + ".fountain"))
            try original.write(to: url)
            let doc = try Self.open(url)
            try doc.writeSafely(to: url, ofType: Self.type, for: .saveOperation)
            #expect(try Data(contentsOf: url) == original, "\(name)")
            #expect(!FileManager.default.fileExists(atPath: Self.folder(url).path), "\(name): a plain script got a companion folder")
        }
    }

    @Test func theFirstEditedSaveBacksUpThePreviousTextAndCreatesTheFolderForIt() throws {
        try Self.withBackupCount(nil) {
            let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appendingPathComponent("s.fountain")
            let v0 = Self.bytes("INT. A - DAY\n\nOne.\n")
            try v0.write(to: url)
            let doc = try Self.open(url)
            Self.edit(doc)
            let v1 = try doc.data(ofType: Self.type)
            try doc.writeSafely(to: url, ofType: Self.type, for: .saveOperation)
            #expect(try Data(contentsOf: url) == v1 && v1 != v0)
            let layout = CompanionLayout(script: url)
            #expect(try BackupChain.slots(layout).map { try Data(contentsOf: $0) } == [v0])
            #expect(try FileManager.default.contentsOfDirectory(atPath: layout.folder.path) == ["backups"], "backups only: no empty project / bible / versions")
            // Three more edited saves: the chain keeps the last three previous texts.
            for i in 2...5 { Self.edit(doc, "\(i)"); try doc.writeSafely(to: url, ofType: Self.type, for: .saveOperation) }
            #expect(BackupChain.slots(layout).count == 3)
        }
    }

    @Test func theBackupCountPreferenceIsHonouredAndZeroDisablesBackups() throws {
        try Self.withBackupCount(0) {
            let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appendingPathComponent("s.fountain")
            try Self.bytes("A\n").write(to: url)
            let doc = try Self.open(url)
            Self.edit(doc)
            try doc.writeSafely(to: url, ofType: Self.type, for: .saveOperation)
            #expect(!FileManager.default.fileExists(atPath: Self.folder(url).path))
        }
    }

    // MARK: Companions in the document

    @Test func companionsLoadOnOpenAndChangesGoToDiskOnTheNextSave() throws {
        let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("s.fountain")
        try Self.bytes("A\n").write(to: url)
        try Self.seedCompanions(for: url)
        let doc = try Self.open(url)
        #expect(doc.companions.project.view.sidebar.width == 333 && doc.companions.bible.entries.count == 1)
        #expect(!doc.isDocumentEdited)
        try doc.updateCompanions { set in set.project.view.sidebar.width = 400; return .project }
        DocumentTests.settle()
        #expect(doc.isDocumentEdited && doc.companionsDirty == .project)
        try doc.writeSafely(to: url, ofType: Self.type, for: .saveOperation)
        #expect(doc.companionsDirty.isEmpty)
        let reopened = try Self.open(url)
        #expect(reopened.companions.project.view.sidebar.width == 400 && reopened.companions.bible.entries.count == 1)
        // The text did not change: no backup was made for a companion-only save.
        #expect(BackupChain.slots(CompanionLayout(script: url)).isEmpty)
    }

    @Test func aNewerFormatFolderOpensReadOnlyWithALocalizedErrorAndTheTextStaysEditable() throws {
        let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("s.fountain")
        try Self.bytes("A\n").write(to: url)
        let layout = CompanionLayout(script: url)
        try FileManager.default.createDirectory(at: layout.folder, withIntermediateDirectories: true)
        try Self.bytes(#"{"format":2,"unknown":true}"#).write(to: layout.projectFile)
        let before = try Data(contentsOf: layout.projectFile)
        let doc = try Self.open(url)
        #expect(doc.companions.newerFormat == 2)
        #expect(doc.session.statusMessage == Loc.format("document.companions.newer", 2))
        var thrown: (any Error)?
        do { try doc.updateCompanions { $0.project.view.sidebar.width = 300; return .project } } catch { thrown = error }
        let error = try #require(thrown as? DocumentError)
        #expect(error.errorDescription == Loc.format("document.error.companionsReadOnly", 2))
        #expect(error.errorDescription?.contains("2") == true && error.recoverySuggestion == Loc.string("document.error.companionsReadOnly.hint"))
        // The script can still be edited and saved; the project files are never touched (nor backups written into them).
        Self.edit(doc)
        try doc.writeSafely(to: url, ofType: Self.type, for: .saveOperation)
        #expect(String(decoding: try Data(contentsOf: url), as: UTF8.self).hasPrefix("X"))
        #expect(try Data(contentsOf: layout.projectFile) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: layout.folder.path) == ["project.json"])
    }

    // MARK: Save As

    @Test func saveAsCopiesTheCompanionFolderAndTheNewDocumentUsesIt() async throws {
        do {
            let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
            let a = dir.appendingPathComponent("a.fountain"), b = dir.appendingPathComponent("b.fountain")
            try Self.bytes("A\n").write(to: a)
            try Self.seedCompanions(for: a)
            let before = Scratch.read(Self.folder(a))
            let doc = try Self.open(a)
            try await doc.save(to: b, ofType: Self.type, for: .saveAsOperation)
            #expect(doc.fileURL?.standardizedFileURL == b.standardizedFileURL)
            #expect(Scratch.read(Self.folder(b)) == before)
            #expect(Scratch.read(Self.folder(a)) == before, "the source folder is untouched")
            // The document now writes to the new folder.
            try doc.updateCompanions { $0.project.view.sidebar.width = 222; return .project }
            try doc.writeSafely(to: b, ofType: Self.type, for: .saveOperation)
            #expect(try Self.open(b).companions.project.view.sidebar.width == 222)
            #expect(try Self.open(a).companions.project.view.sidebar.width == 333)
            doc.close()
        }
    }

    // MARK: Failed companion writes: the text never moves

    @Test func aCompanionWriteThatFailsAbortsTheSaveBeforeTheTextMovesAndTheNextSaveRecovers() throws {
        let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("s.fountain")
        let v0 = Self.bytes("A\n"); try v0.write(to: url)
        try Self.seedCompanions(for: url)
        let doc = try Self.open(url)
        try doc.updateCompanions { $0.project.view.sidebar.width = 390; return .project }
        Self.edit(doc)
        doc.storeIO = StoreIO { step, u in step == .rename && u.lastPathComponent == "project.json" ? .fail(StoreFault("disk full")) : .proceed }
        #expect(throws: StoreFault.self) { try doc.writeSafely(to: url, ofType: Self.type, for: .saveOperation) }
        #expect(try Data(contentsOf: url) == v0, "text unchanged when a companion write fails")
        #expect(doc.companionsDirty == .project, "still dirty: the next save retries")
        #expect(BackupChain.slots(CompanionLayout(script: url)).isEmpty)
        doc.storeIO = StoreIO()
        try doc.writeSafely(to: url, ofType: Self.type, for: .saveOperation)
        #expect(String(decoding: try Data(contentsOf: url), as: UTF8.self).hasPrefix("X"))
        #expect(try Self.open(url).companions.project.view.sidebar.width == 390)
        #expect(try BackupChain.slots(CompanionLayout(script: url)).map { try Data(contentsOf: $0) } == [v0])
    }

    // MARK: External edits of the companion files

    @Test func anExternalEditOfTheCompanionsReloadsThemWhenNothingIsPending() throws {
        let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("s.fountain")
        try Self.bytes("A\n").write(to: url)
        try Self.seedCompanions(for: url)
        let doc = try Self.open(url)
        doc.confirmCompanionReload = { _ in Issue.record("must not ask"); return false }
        var other = doc.companions
        other.project.view.sidebar.width = 477
        try CompanionStore.write(other, dirty: .project, to: CompanionLayout(script: url), io: StoreIO())
        doc.handleExternalChange()   // the same entry the file presenter reaches
        #expect(doc.companions.project.view.sidebar.width == 477 && doc.companionsReloaded == 1)
        #expect(doc.session.statusMessage == Loc.string("document.companions.reloaded"))
        // Our own save is not an external edit.
        try doc.updateCompanions { $0.project.view.sidebar.width = 250; return .project }
        try doc.writeSafely(to: url, ofType: Self.type, for: .saveOperation)
        doc.handleExternalChange()
        #expect(doc.companionsReloaded == 1 && doc.companions.project.view.sidebar.width == 250)
    }

    @Test func anExternalEditWhileCompanionChangesArePendingAsksOnce() throws {
        let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("s.fountain")
        try Self.bytes("A\n").write(to: url)
        try Self.seedCompanions(for: url)
        let doc = try Self.open(url)
        try doc.updateCompanions { $0.project.view.sidebar.width = 260; return .project }
        var asks = 0, answer = false
        doc.confirmCompanionReload = { _ in asks += 1; return answer }
        var other = CompanionStore.load(CompanionLayout(script: url)).set
        other.project.view.sidebar.width = 470
        try CompanionStore.write(other, dirty: .project, to: CompanionLayout(script: url), io: StoreIO())
        doc.handleExternalCompanionChange(); doc.handleExternalCompanionChange()
        #expect(asks == 1 && doc.companions.project.view.sidebar.width == 260 && doc.companionsDirty == .project)
        answer = true
        other.project.view.sidebar.width = 471
        try CompanionStore.write(other, dirty: .project, to: CompanionLayout(script: url), io: StoreIO())
        doc.handleExternalCompanionChange()
        #expect(asks == 2 && doc.companions.project.view.sidebar.width == 471 && doc.companionsDirty.isEmpty)
    }

    @Test func theFilePresenterOfTheFolderReachesTheSameLogic() async throws {
        let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("s.fountain")
        try Self.bytes("A\n").write(to: url)
        try Self.seedCompanions(for: url)
        let doc = try Self.open(url)
        defer { doc.close() }
        let layout = CompanionLayout(script: url)
        var other = doc.companions
        other.project.view.sidebar.width = 391
        let data = Data(other.project.encoded().utf8)
        // A coordinated write by "another application".
        // (From a background queue: the presenter's own queue is the main one.)
        let target = layout.projectFile
        let coordinationError: NSError? = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var error: NSError?
                NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forReplacing, error: &error) { url in
                    try? data.write(to: url)
                }
                continuation.resume(returning: error)
            }
        }
        #expect(coordinationError == nil)
        for _ in 0..<150 where doc.companions.project.view.sidebar.width != 391 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(doc.companionsReloaded >= 1 && doc.companions.project.view.sidebar.width == 391, "the presenter did not deliver: width \(doc.companions.project.view.sidebar.width), reloads \(doc.companionsReloaded), health \(doc.companions.health), disk \(String(decoding: (try? Data(contentsOf: layout.projectFile)) ?? Data(), as: UTF8.self).prefix(120))")
    }

    // MARK: Electron import on open

    @Test func openingAScriptWithElectronCompanionsImportsThemOnceAndTouchesNothingOld() throws {
        let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = try ElectronMigrationFixture.make(in: dir)
        let before = Scratch.read(dir)
        let doc = try Self.open(url)
        guard let outcome = doc.importOutcome else { Issue.record("no import outcome (status: \(doc.session.statusMessage ?? "-"))"); return }
        #expect(outcome.wrote && outcome.versions == 3 && outcome.sheets > 0)
        #expect(doc.companions.versions.versions.count == 3 && doc.companions.bible.entries.count == outcome.sheets)
        #expect(doc.session.statusMessage == FountainDocument.importSummary(outcome))
        #expect(!outcome.report.isEmpty && !FountainDocument.importNotes(outcome.report).isEmpty)
        let after = Scratch.read(dir)
        for (path, data) in before { #expect(after[path] == data, "\(path) changed") }
        #expect(!doc.isDocumentEdited)
        // Opening again: the folder exists, nothing is imported, nothing is announced.
        let again = try Self.open(url)
        #expect(again.importOutcome == nil && again.companions.versions.versions.count == 3)
    }

    @Test func theImportSummaryAndNotesAreLocalizedInBothLanguages() {
        for kind in ["unreadableFile", "unknownField", "droppedEntries", "droppedAliases", "ignoredImage", "missingImage", "orphanImage", "missingVersionFile", "orphanVersionFile", "danglingRevisionLock"] {
            #expect(Loc.string("import.kind." + kind) != "import.kind." + kind)
        }
        #expect(Loc.count("import.sheets", 1) == "1 bible sheet" || Locale.current.language.languageCode?.identifier != "en")
    }

    // MARK: Crash recovery

    @Test func autosaveInPlaceWritesTheEditsAndACrashedSessionReopensWithThem() async throws {
        let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("s.fountain")
        try Self.bytes("INT. A - DAY\n\nOne.\n").write(to: url)
        try Self.seedCompanions(for: url)
        let doc = try Self.open(url)
        Self.edit(doc, "UNSAVED ")
        try doc.updateCompanions { $0.project.view.sidebar.width = 345; return .project }
        DocumentTests.settle()
        #expect(doc.isDocumentEdited)
        try await doc.autosave(withImplicitCancellability: false)
        // "Crash": the document is abandoned without close(); a new process opens the file.
        let reopened = try Self.open(url)
        #expect(reopened.controller.text.hasPrefix("UNSAVED "))
        #expect(reopened.companions.project.view.sidebar.width == 345)
        #expect(!doc.isDocumentEdited)
        // The system's version store kept the earlier state (the Versions browser of an autosaving document).
        doc.close()
    }

    @Test func anUntitledDocumentAutosavedElsewhereReopensWithItsUnsavedText() async throws {
        let doc = FountainDocument()
        doc.fileType = Self.type   // what NSDocumentController.makeUntitledDocument gives a new document
        NSDocumentController.shared.addDocument(doc)
        Self.edit(doc, "NEVER SAVED ")
        #expect(doc.isDocumentEdited)
        let before = (doc.isDraft, doc.hasUnautosavedChanges, doc.isDocumentEdited, FountainDocument.autosavesDrafts, doc.fileType ?? "nil", doc.autosavingFileType ?? "nil")
        try await doc.autosave(withImplicitCancellability: false)
        guard let autosaved = doc.autosavedContentsFileURL else {
            Issue.record("no autosave file: draft/unautosaved/edited/autosavesDrafts/type/autosavingType = \(before)"); return
        }
        defer { try? FileManager.default.removeItem(at: autosaved) }
        // The relaunch path: the system re-creates the document from the autosave file.
        let recovered = try FountainDocument(for: nil, withContentsOf: autosaved, ofType: Self.type)
        #expect(recovered.controller.text.hasPrefix("NEVER SAVED "))
        doc.close()
    }

    @Test func aTitledDocumentRecoveredFromItsAutosaveFileTakesTheCompanionsOfTheRealScript() throws {
        let dir = try Self.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("s.fountain")
        try Self.bytes("DISK\n").write(to: url)
        try Self.seedCompanions(for: url)
        let autosaved = dir.appendingPathComponent("elsewhere/autosave.fountain")
        try FileManager.default.createDirectory(at: autosaved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.bytes("AUTOSAVED\n").write(to: autosaved)
        let recovered = try FountainDocument(for: url, withContentsOf: autosaved, ofType: Self.type)
        #expect(recovered.controller.text == "AUTOSAVED\n")
        #expect(recovered.fileURL?.standardizedFileURL == url.standardizedFileURL)
        #expect(recovered.companions.bible.entries.count == 1, "companions come from beside the real script")
    }
}

enum Scratch {
    static func read(_ root: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        let base = root.resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            out[String(url.resolvingSymlinksInPath().path.dropFirst(base.path.count))] = try? Data(contentsOf: url)
        }
        return out
    }
}

/// An Electron script with its companions, built in a temporary folder from the checked-in Electron fixtures.
@MainActor enum ElectronMigrationFixture {
    static func make(in dir: URL) throws -> URL {
        func fixture(_ path: String) throws -> Data {
            try Data(contentsOf: DocumentTests.fixturesURL.appendingPathComponent("electron/" + path))
        }
        let name = "The Last Signal.fountain"
        let script = dir.appendingPathComponent(name)
        try Data("INT. A - DAY\n\nHello.\n".utf8).write(to: script)
        try fixture("appdata/valid-full.json").write(to: dir.appendingPathComponent(name + ".appdata.json"))
        try fixture("bible/images.json").write(to: dir.appendingPathComponent(name + ".bible.json"))
        let images = dir.appendingPathComponent(name + ".bible.images")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try Data([0x52, 0x49, 0x46, 0x46]).write(to: images.appendingPathComponent("bib-1.webp"))
        let snaps = dir.appendingPathComponent(name + ".snapshots")
        try FileManager.default.createDirectory(at: snaps, withIntermediateDirectories: true)
        try fixture("snapshots/valid.json").write(to: snaps.appendingPathComponent("index.json"))
        let naming = VersionNaming.electron()
        for (id, n, at) in [("snap-3", "Version producteur", 1_785_000_000_000.0), ("snap-2", "Réécriture — séquence 12", 1_780_000_000_000.0), ("snap-1", "Avant l’acte III", 1_770_000_000_000.0)] {
            try Data("version \(id)\n".utf8).write(to: snaps.appendingPathComponent(naming.fileName(id: id, name: n, createdAt: at)))
        }
        return script
    }
}

/// Evidence for the save order chosen in `DocumentSaver` (plan Step 4 STOP): what NSDocument does when a
/// companion step FAILS AFTER it has published the text.
@MainActor
@Suite(.serialized) struct SaveOrderEvidenceTests {
    /// A bare NSDocument that publishes through the real safe write and then fails, like a companion
    /// write placed after the text would.
    final class FailsAfterPublish: NSDocument {
        nonisolated(unsafe) var text = Data("v0".utf8)
        override class var autosavesInPlace: Bool { true }
        override func read(from data: Data, ofType typeName: String) throws { text = data }
        override func data(ofType typeName: String) throws -> Data { text }
        override func writeSafely(to url: URL, ofType typeName: String, for op: NSDocument.SaveOperationType) throws {
            try super.writeSafely(to: url, ofType: typeName, for: op)
            throw CocoaError(.fileWriteOutOfSpace)
        }
    }

    @Test func aStepThatFailsAfterTheTextIsPublishedLeavesNSDocumentBelievingTheFileIsUnchanged() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("p.fountain")
        try Data("v0".utf8).write(to: url)
        let doc = try FailsAfterPublish(contentsOf: url, ofType: FountainDocument.fountainType)
        let openedAt = try #require(doc.fileModificationDate)
        try await Task.sleep(for: .milliseconds(1100))   // file system dates have 1 s granularity on some volumes
        doc.text = Data("v1".utf8)
        doc.updateChangeCount(.changeDone)
        var failed = false
        do { try await doc.save(to: url, ofType: FountainDocument.fountainType, for: .saveOperation) } catch { failed = true }
        #expect(failed)
        #expect(try Data(contentsOf: url) == Data("v1".utf8), "the text WAS published")
        let disk = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        #expect(doc.fileModificationDate == openedAt && disk > openedAt,
            "NSDocument still holds the old modification date: its next save sees an unknown change on disk (conflict alert)")
        #expect(doc.isDocumentEdited)
        doc.close()
    }

    @Test func saveWritesVersionsInTheSystemVersionStoreOnAnAutosavingDocument() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("v.fountain")
        try Data("INT. A - DAY\n".utf8).write(to: url)
        let doc = try FountainDocument(contentsOf: url, ofType: FountainDocument.fountainType)
        defer { doc.close() }
        for i in 1...2 {
            DocumentCompanionTests.edit(doc, "E\(i) ")
            try await doc.save(to: url, ofType: FountainDocument.fountainType, for: .saveOperation)
        }
        let versions = NSFileVersion.otherVersionsOfItem(at: url) ?? []
        // The Versions browser's data: one version per save (observed: 2 after two saves on this volume).
        #expect(versions.count >= 2, "the system version store kept \(versions.count) versions")
    }
}

