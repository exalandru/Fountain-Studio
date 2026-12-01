import AppKit
import FountainAppModel
import FountainCore
import FountainStore
import Foundation
import ImageIO
import Testing
@testable import FountainEditor
@testable import FountainStudio

/// Step 7 through the real NSDocument: Bible edits (one undo step each, images included) and the Board / Timeline
/// choices stored per script. Since plan step 3b the bible belongs to the PROJECT (Q2): the bible tests run on a MEMBER
/// script (a temporary project around the temporary script; its edits are the project's, written by `flush`), and a loose
/// script's bible edits are refused (tests at the end). Every test works on a copy in a unique directory.
/// (No `#expect` on the document or controller objects themselves.)
@MainActor
@Suite(.serialized) struct DocumentBibleTests {
    static let type = FountainDocument.fountainType
    static let script = "INT. CAFE - DAY\n\nJULIE\nHi.\n\nEXT. STREET - NIGHT\n\nMARC\nRun.\n"

    /// `member`: a project (`P.fountainproject`) is created in `dir` first, so the script is one of its members.
    static func make(_ dir: URL, seed: Bool = false, member: Bool = true) async throws -> (FountainDocument, URL) {
        let url = dir.appendingPathComponent("s.fountain")
        if member { try ProjectStore.create(in: dir, name: "P", io: StoreIO()) }
        try Data(script.utf8).write(to: url)
        if seed { try DocumentCompanionTests.seedCompanions(for: url) }
        let doc = try FountainDocument(contentsOf: url, ofType: type)
        await doc.session.analyzeNow(doc.controller.lex)
        return (doc, url)
    }

    /// The script's save, then the project's own write (they are two calls, I-P5).
    static func save(_ doc: FountainDocument, _ url: URL) throws {
        try doc.writeSafely(to: url, ofType: type, for: .saveOperation)
        try doc.projectSession?.flush()
    }

    /// The project made around `dir` by `make`.
    static func projectLayout(_ dir: URL) -> ProjectLayout { ProjectLayout(root: dir, folderName: "P.fountainproject") }

    /// A noisy gradient PNG (a photograph-like source), through the real normaliser.
    static func portrait(width: Int = 900, height: Int = 600) throws -> BiblePortrait.Output {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let pixels = try #require(context.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
        var seed: UInt64 = 7
        for i in 0..<(width * height) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let noise = UInt8(truncatingIfNeeded: seed >> 56) & 0x3f
            pixels[i * 4] = UInt8(i % width * 255 / width) &+ noise
            pixels[i * 4 + 1] = UInt8(i / width * 255 / height) &+ noise
            pixels[i * 4 + 2] = noise &* 3
            pixels[i * 4 + 3] = 255
        }
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return try BiblePortrait.normalise(out as Data)
    }

    /// Each author action is its own run loop event, hence its own undo group; a test must let the loop turn between them.
    static func step() { DocumentTests.settle() }

    static func undo(_ doc: FountainDocument) { DocumentTests.settle(); doc.undoManager?.undo(); DocumentTests.settle() }
    static func redo(_ doc: FountainDocument) { doc.undoManager?.redo(); DocumentTests.settle() }
    /// The bible's undo is the PROJECT's stack (D-C).
    static func undoBible(_ doc: FountainDocument) { DocumentTests.settle(); doc.projectSession?.undoManager.undo(); DocumentTests.settle() }
    static func redoBible(_ doc: FountainDocument) { doc.projectSession?.undoManager.redo(); DocumentTests.settle() }

    // MARK: Entries

    @Test func aNewSheetIsOneUndoStepAndTheFolderAppearsWithTheSave() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try await Self.make(dir)
        defer { doc.close() }
        let layout = Self.projectLayout(dir)
        let id = doc.createBibleEntry(kind: .character, name: "julie")
        #expect(id != nil)
        #expect(doc.session.bible.entries.map(\.name) == ["JULIE"], "the script's spelling wins")
        #expect(doc.session.bibleSelection == id)
        // (3a: a member's bible edit is the PROJECT's change, not an edit of the script.)
        #expect(!doc.isDocumentEdited && doc.projectSession?.hasPendingChanges == true)
        #expect(!FileManager.default.fileExists(atPath: layout.bibleFile.path), "nothing on disk before the save")

        Self.undoBible(doc)
        #expect(doc.session.bible.entries.isEmpty)
        Self.redoBible(doc)
        #expect(doc.session.bible.entries.map(\.name) == ["JULIE"])

        try Self.save(doc, url)
        let onDisk = try BibleFile(decoding: String(decoding: try Data(contentsOf: layout.bibleFile), as: UTF8.self))
        #expect(onDisk.entries.map(\.name) == ["JULIE"])
        #expect(try Data(contentsOf: url) == Data(Self.script.utf8), "the script is untouched")
    }

    @Test func eachEditIsOneUndoStepThatRestoresTheSheet() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try await Self.make(dir)
        defer { doc.close() }
        let id = try #require(doc.createBibleEntry(kind: .character, name: "JULIE"))
        Self.step()
        doc.addBibleAlias(id, "LA FILLE")
        Self.step()
        doc.setBibleField(id, field: "role", text: "Lead")
        Self.step()
        doc.renameBibleEntry(id, to: "JULIE M.")
        Self.step()
        func entry() -> BibleEntry? { doc.session.bible.entries.first }
        #expect(entry()?.name == "JULIE M." && entry()?.aliases == ["LA FILLE"] && entry()?.fields["role"] == "Lead")
        Self.undoBible(doc)
        #expect(entry()?.name == "JULIE")
        Self.undoBible(doc)
        #expect(entry()?.fields["role"] == nil)
        Self.undoBible(doc)
        #expect(entry()?.aliases == [])
        Self.redoBible(doc)
        #expect(entry()?.aliases == ["LA FILLE"])
        // An edit that changes nothing registers nothing.
        let before = doc.projectSession?.undoManager.canUndo
        doc.setBibleField(id, field: "role", text: "")
        doc.addBibleAlias(id, "la fille")
        #expect(doc.projectSession?.undoManager.canUndo == before)
    }

    // MARK: Portraits

    @Test func aPortraitIsWrittenUnderTheCapAndTheUndoRestoresTheFileAsItWas() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try await Self.make(dir)
        defer { doc.close() }
        let layout = Self.projectLayout(dir)
        let id = try #require(doc.createBibleEntry(kind: .character, name: "JULIE"))
        let first = try Self.portrait()
        Self.step()
        doc.storeBiblePortrait(id, first)
        Self.step()
        let name = try #require(doc.session.bible.entries.first?.image)
        #expect(isBibleImageName(name, id: id))
        #expect(doc.bibleImageData(name) == first.data, "readable before the save")
        try Self.save(doc, url)
        let written = try Data(contentsOf: layout.bibleFolder.appendingPathComponent(name))
        #expect(written == first.data && written.count <= CompanionStore.maxImageBytes)

        // Remove, then undo: the same bytes are back, the entry points at them again.
        doc.removeBiblePortrait(id)
        Self.step()
        #expect(doc.session.bible.entries.first?.image == nil)
        #expect(doc.bibleImageData(name) == nil)
        try Self.save(doc, url)
        #expect(!FileManager.default.fileExists(atPath: layout.bibleFolder.appendingPathComponent(name).path))
        Self.undoBible(doc)
        #expect(doc.session.bible.entries.first?.image == name)
        try Self.save(doc, url)
        #expect(try Data(contentsOf: layout.bibleFolder.appendingPathComponent(name)) == first.data)
    }

    @Test func deletingASheetRemovesItsPortraitAndUndoBringsBothBack() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try await Self.make(dir)
        defer { doc.close() }
        let layout = Self.projectLayout(dir)
        let id = try #require(doc.createBibleEntry(kind: .character, name: "JULIE"))
        let portrait = try Self.portrait()
        Self.step()
        doc.storeBiblePortrait(id, portrait)
        Self.step()
        let name = try #require(doc.session.bible.entries.first?.image)
        try Self.save(doc, url)

        doc.deleteBibleEntry(id)
        Self.step()
        #expect(doc.session.bible.entries.isEmpty && doc.session.bibleSelection == nil)
        try Self.save(doc, url)
        #expect(!FileManager.default.fileExists(atPath: layout.bibleFolder.appendingPathComponent(name).path), "no orphan picture is left")
        Self.undoBible(doc)
        #expect(doc.session.bible.entries.map(\.id) == [id])
        try Self.save(doc, url)
        #expect(try Data(contentsOf: layout.bibleFolder.appendingPathComponent(name)) == portrait.data)
    }

    @Test func aPictureAddedAndRemovedBeforeTheSaveLeavesNoFile() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try await Self.make(dir)
        defer { doc.close() }
        let layout = Self.projectLayout(dir)
        let id = try #require(doc.createBibleEntry(kind: .location, name: "CAFE"))
        doc.storeBiblePortrait(id, try Self.portrait())
        doc.deleteBibleEntry(id)
        try Self.save(doc, url)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: layout.bibleFolder.path)) ?? []
        #expect(files.isEmpty, "the removal wins over the pending write: \(files)")
    }

    @Test func replacingAPortraitWithAnotherFormatRemovesTheOldFile() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try await Self.make(dir)
        defer { doc.close() }
        let layout = Self.projectLayout(dir)
        let id = try #require(doc.createBibleEntry(kind: .character, name: "JULIE"))
        let heic = try Self.portrait()
        doc.storeBiblePortrait(id, heic)
        let oldName = try #require(doc.session.bible.entries.first?.image)
        try Self.save(doc, url)
        // The same sheet, a different extension (a PNG): the HEIC file must not stay behind.
        let png = BiblePortrait.Output(data: heic.data, ext: oldName.hasSuffix(".heic") ? "png" : "heic", width: heic.width, height: heic.height)
        doc.storeBiblePortrait(id, png)
        let newName = try #require(doc.session.bible.entries.first?.image)
        #expect(newName != oldName)
        try Self.save(doc, url)
        let files = try FileManager.default.contentsOfDirectory(atPath: layout.bibleFolder.path)
        #expect(files == [newName])
    }

    @Test func aProjectOfANewerFormatRefusesBibleEdits() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("s.fountain")
        try Data(Self.script.utf8).write(to: url)
        // (3b: the bible's format is the PROJECT's: a newer `bible.json` in the project folder.)
        let layout = try ProjectStore.create(in: dir, name: "P", io: StoreIO())
        try Data(#"{"format":2}"#.utf8).write(to: layout.bibleFile)
        let doc = try FountainDocument(contentsOf: url, ofType: Self.type)
        await doc.session.analyzeNow(doc.controller.lex)
        #expect(doc.session.bibleReadOnly)
        #expect(doc.createBibleEntry(kind: .character, name: "JULIE") == nil)
        #expect(doc.session.bible.entries.isEmpty)
        #expect(doc.session.statusMessage == Loc.format("project.error.readOnly", 2))
        try Self.save(doc, url)
        #expect(try Data(contentsOf: layout.bibleFile) == Data(#"{"format":2}"#.utf8))
        doc.close()
    }

    // MARK: A loose script has no bible (Q2)

    @Test func aLooseScriptRefusesEveryBibleEditAndKeepsItsCompanionBibleUntouched() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try await Self.make(dir, seed: true, member: false)
        defer { doc.close() }
        let layout = CompanionLayout(script: url)
        let before = try Data(contentsOf: layout.bibleFile)
        #expect(doc.projectSession == nil && !doc.isBibleEditable)
        #expect(doc.session.bible.entries.isEmpty && doc.session.bibleReadOnly, "the view shows no sheet of the companion")
        #expect(doc.session.companionBibleSheets == 1, "…but knows it is there, for the empty state")
        #expect(doc.createBibleEntry(kind: .character, name: "JULIE") == nil)
        #expect(doc.session.statusMessage == Loc.string("bible.loose.refused"))
        doc.renameBibleEntry("bib-1", to: "ALICIA")
        doc.addBibleAlias("bib-1", "ALI")
        doc.setBibleField("bib-1", field: "role", text: "Lead")
        doc.deleteBibleEntry("bib-1")
        doc.storeBiblePortrait("bib-1", try Self.portrait())
        doc.removeBiblePortrait("bib-1")
        #expect(doc.session.bible.entries.isEmpty)
        #expect(!doc.isDocumentEdited && doc.companionsDirty.isEmpty && doc.companionChanges.isEmpty, "nothing was queued anywhere")
        try Self.save(doc, url)
        #expect(try Data(contentsOf: layout.bibleFile) == before, "the companion bible is untouched on disk")
        #expect(doc.bibleImageData("bib-1.png") == nil)
    }

    // MARK: Board / Timeline choices

    @Test func aViewChoiceNeverCreatesTheFolderOfAScriptThatHasNone() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try await Self.make(dir)
        defer { doc.close() }
        let layout = CompanionLayout(script: url)
        doc.session.boardGrouping = .location
        doc.session.timelineLanes = .colour
        doc.session.boardFilter = "cafe"
        DocumentTests.settle()
        #expect(!doc.isDocumentEdited, "a view choice alone does not make the script 'edited'")
        #expect(doc.companionsDirty.isEmpty)
        try Self.save(doc, url)
        #expect(!FileManager.default.fileExists(atPath: layout.folder.path))
        #expect(try Data(contentsOf: url) == Data(Self.script.utf8))
    }

    @Test func aChoiceHeldInMemoryGoesToDiskWithTheNextCompanionWrite() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try await Self.make(dir)
        defer { doc.close() }
        let layout = CompanionLayout(script: url)
        doc.session.boardGrouping = .character
        doc.session.colourMode = .timeOfDay
        try doc.updateCompanions { _ in .bible }  // another companion write carries the held choices along
        try Self.save(doc, url)
        let project = try ScriptFile(decoding: String(decoding: try Data(contentsOf: layout.scriptFile), as: UTF8.self))
        #expect(project.view.corkboard.grouping == .character)
        #expect(project.view.corkboard.colorMode == .timeOfDay)
        #expect(project.view.timeline.colorMode == .timeOfDay)
    }

    @Test func choicesOfAScriptWithAFolderAreWrittenAndComeBackOnOpen() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try await Self.make(dir, seed: true)
        defer { doc.close() }
        doc.session.boardGrouping = .location
        doc.session.boardFilter = "rue é"
        doc.session.timelineLanes = .locations
        doc.session.colourMode = .none
        DocumentTests.settle()
        #expect(doc.isDocumentEdited && doc.companionsDirty == .project)
        try Self.save(doc, url)

        let again = try FountainDocument(contentsOf: url, ofType: Self.type)
        #expect(again.session.boardGrouping == .location)
        #expect(again.session.boardFilter == "rue é")
        #expect(again.session.timelineLanes == .locations)
        #expect(again.session.colourMode == SceneColourMode.none)
        // The other project values and the seeded sheet are untouched.
        #expect(again.companions.project.view.sidebar.width == 333)
        #expect(again.companions.bible.entries.map(\.name) == ["ALICE"])
        // Another script is not affected.
        let other = dir.appendingPathComponent("o.fountain")
        try Data(Self.script.utf8).write(to: other)
        let fresh = try FountainDocument(contentsOf: other, ofType: Self.type)
        #expect(fresh.session.boardGrouping == .act && fresh.session.timelineLanes == .characters)
    }

    @Test func restoringTheChoicesOnOpenIsNotAnEdit() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, url) = try await Self.make(dir, seed: true)
        defer { doc.close() }
        doc.session.boardGrouping = .character
        try Self.save(doc, url)
        let again = try FountainDocument(contentsOf: url, ofType: Self.type)
        DocumentTests.settle()
        #expect(again.session.boardGrouping == .character)
        #expect(!again.isDocumentEdited && again.companionsDirty.isEmpty)
    }

    // MARK: The door

    @Test func theNewestPendingOperationOnAFileWins() async throws {
        let dir = try DocumentTests.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, _) = try await Self.make(dir)
        defer { doc.close() }
        var files = CompanionFileChanges()
        files.writes = [(path: "bible/x.png", data: Data([1]))]
        try doc.updateCompanions({ _ in [] }, files: files)
        var gone = CompanionFileChanges()
        gone.removals = ["bible/x.png"]
        try doc.updateCompanions({ _ in [] }, files: gone)
        #expect(doc.companionChanges.writes.isEmpty && doc.companionChanges.removals == ["bible/x.png"])
        var again = CompanionFileChanges()
        again.writes = [(path: "bible/x.png", data: Data([2]))]
        try doc.updateCompanions({ _ in [] }, files: again)
        #expect(doc.companionChanges.removals.isEmpty && doc.companionChanges.writes.map(\.data) == [Data([2])])
    }
}
