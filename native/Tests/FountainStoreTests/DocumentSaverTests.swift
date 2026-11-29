import Foundation
import FountainCore
import Testing
@testable import FountainStore

@Suite struct BackupChainTests {
    func make() throws -> (URL, URL, CompanionLayout) {
        let dir = try Scratch.directory()
        let script = dir.appendingPathComponent("s.fountain")
        return (dir, script, CompanionLayout(script: script))
    }

    func save(_ script: URL, _ text: String, keep: Int = 3, io: StoreIO = StoreIO()) throws -> DocumentSaveResult {
        try DocumentSaver.save(DocumentSaveRequest(script: script, newText: bytes(text), backupCount: keep), io: io) {
            try AtomicFile.write(bytes(text), to: script, io: io)
        }
    }

    @Test func theChainKeepsTheLastNPreviousTextsNewestFirst() throws {
        let (dir, script, layout) = try make(); defer { try? FileManager.default.removeItem(at: dir) }
        for text in ["t0", "t1", "t2", "t3", "t4", "t5"] { _ = try save(script, text) }
        #expect(try Data(contentsOf: script) == bytes("t5"))
        let slots = BackupChain.slots(layout)
        #expect(try slots.map { try String(contentsOf: $0, encoding: .utf8) } == ["t4", "t3", "t2"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: layout.backupsFolder.path).sorted() == ["backup-1.fountain", "backup-2.fountain", "backup-3.fountain"])
    }

    @Test func theFirstSaveOfANewFileAndASaveThatChangesNothingMakeNoBackup() throws {
        let (dir, script, layout) = try make(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = try save(script, "a")
        #expect(!FileManager.default.fileExists(atPath: layout.folder.path), "nothing to back up: no folder")
        _ = try save(script, "a")
        #expect(!FileManager.default.fileExists(atPath: layout.folder.path), "an unchanged save makes no backup")
        _ = try save(script, "b")
        #expect(BackupChain.slots(layout).count == 1)
    }

    @Test func autosavesRotateAtMostOncePerIntervalAndAnExplicitSaveAlways() throws {
        let (dir, script, layout) = try make(); defer { try? FileManager.default.removeItem(at: dir) }
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func autosave(_ text: String, at minutes: Double) throws {
            _ = try DocumentSaver.save(
                DocumentSaveRequest(script: script, newText: bytes(text), rotationInterval: BackupChain.autosaveInterval,
                                    now: t0.addingTimeInterval(minutes * 60)), io: StoreIO()
            ) { try AtomicFile.write(bytes(text), to: script, io: StoreIO()) }
        }
        func contents() throws -> [String] { try BackupChain.slots(layout).map { try String(contentsOf: $0, encoding: .utf8) } }
        try autosave("a", at: 0)
        try autosave("b", at: 0.1)            // first rotation: no slot yet
        #expect(try contents() == ["a"])
        try autosave("c", at: 0.2); try autosave("d", at: 5); try autosave("e", at: 9.9)
        #expect(try contents() == ["a"], "autosaves inside the interval keep the chain")
        try autosave("f", at: 10.3)           // more than 10 min after the last rotation
        #expect(try contents() == ["e", "a"])
        _ = try DocumentSaver.save(DocumentSaveRequest(script: script, newText: bytes("g"), now: t0.addingTimeInterval(10.4 * 60)), io: StoreIO()) {
            try AtomicFile.write(bytes("g"), to: script, io: StoreIO())
        }
        #expect(try contents() == ["f", "e", "a"], "an explicit save always rotates")
        try autosave("h", at: 15)
        #expect(try contents() == ["f", "e", "a"], "the explicit save restarted the interval")
    }

    @Test func aCountOfZeroKeepsNothingAndTheCountIsClamped() throws {
        let (dir, script, layout) = try make(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = try save(script, "a", keep: 0); _ = try save(script, "b", keep: 0)
        #expect(!FileManager.default.fileExists(atPath: layout.folder.path))
        #expect(BackupChain.clamp(99) == 20 && BackupChain.clamp(-4) == 0 && BackupChain.defaultCount == 3)
        for i in 0..<25 { _ = try save(script, "t\(i)", keep: 99) }
        #expect(BackupChain.slots(layout).count == 20)
    }

    @Test func aFailedPublishLeavesTheChainAndTheTextUntouched() throws {
        let (dir, script, layout) = try make(); defer { try? FileManager.default.removeItem(at: dir) }
        for t in ["a", "b", "c"] { _ = try save(script, t) }
        let before = Scratch.snapshot(dir)
        #expect(throws: StoreFault.self) {
            try DocumentSaver.save(DocumentSaveRequest(script: script, newText: bytes("d")), io: StoreIO()) { throw StoreFault("publish refused") }
        }
        #expect(Scratch.snapshot(dir) == before, "no rotation, no pending copy, no text change")
        _ = layout
    }

    @Test func aKillBetweenPublishAndRotationIsFinishedByRecover() throws {
        let (dir, script, layout) = try make(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = try save(script, "a"); _ = try save(script, "b")   // text b, backup-1 = a
        // Kill: after the publish (create dir..., prepare = 5 steps; companions none; publish = 5 steps) the rotation dies.
        let probe = StoreIO(); let dir2 = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir2) }
        let s2 = dir2.appendingPathComponent("s.fountain"); _ = try save(s2, "a"); _ = try save(s2, "b")
        _ = try save(s2, "c", io: probe)
        let publishEnd = probe.trace.lastIndex { $0 == "rename s.fountain" }! + 1   // + its syncDirectory
        // In the real run the rotation starts at the op after the text's publish.
        let faults = Faults(.kill(publishEnd + 1))
        _ = try save(script, "c", io: faults.io())
        #expect(try Data(contentsOf: script) == bytes("c"))
        #expect(FileManager.default.fileExists(atPath: layout.backupsFolder.appendingPathComponent(BackupChain.pendingName).path), "the pending copy survives the kill")
        BackupChain.recover(text: script, keep: 3, layout: layout, io: StoreIO())
        #expect(try BackupChain.slots(layout).map { try String(contentsOf: $0, encoding: .utf8) } == ["b", "a"])
        #expect(!FileManager.default.fileExists(atPath: layout.backupsFolder.appendingPathComponent(BackupChain.pendingName).path))
    }

    @Test func aPendingCopyWhoseTextWasNeverPublishedIsDropped() throws {
        let (dir, script, layout) = try make(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = try save(script, "a"); _ = try save(script, "b")
        _ = try BackupChain.prepare(text: script, layout: layout, io: StoreIO())
        BackupChain.recover(text: script, keep: 3, layout: layout, io: StoreIO())
        #expect(try BackupChain.slots(layout).map { try String(contentsOf: $0, encoding: .utf8) } == ["a"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: layout.backupsFolder.path) == ["backup-1.fountain"])
    }

    // MARK: The whole save sequence, killed at every step

    /// Old state: text "old", chain [older], project/bible/versions seeded. New state from `next`.
    @Test func theWholeSaveKilledOrFailedAtAnyStepKeepsTextAndCompanionsConsistentAndTheOldTextRecoverable() throws {
        func scenario() throws -> (URL, CompanionLayout, CompanionSet) {
            let dir = try Scratch.directory()
            let script = dir.appendingPathComponent("s.fountain")
            let layout = CompanionLayout(script: script)
            let old = try CompanionStoreTests.seed(layout)
            _ = try save(script, "older"); _ = try save(script, "old")
            return (script, layout, old)
        }
        let (probeScript, probeLayout, old) = try scenario(); defer { try? FileManager.default.removeItem(at: probeScript.deletingLastPathComponent()) }
        let (new, changes) = CompanionStoreTests.next(from: old)
        let probe = StoreIO()
        func request(_ script: URL) -> DocumentSaveRequest {
            DocumentSaveRequest(script: script, newText: bytes("new"), set: new, dirty: .all, changes: changes)
        }
        _ = try DocumentSaver.save(request(probeScript), io: probe) { try AtomicFile.write(bytes("new"), to: probeScript, io: probe) }
        let steps = probe.trace.count
        #expect(steps > 30)
        // The text publish sits in the middle of the trace.
        let publishStart = probe.trace.firstIndex { $0.hasPrefix("writeFile .s.fountain") }!
        #expect(publishStart > 20, "companions and the pending backup come before the text")
        _ = probeLayout
        var runs = 0
        for k in 0..<steps {
            for faults in [Faults(.kill(k)), Faults(.failOnly(k)), Faults(.partial(k, bytes: 2))] {
                let (script, layout, _) = try scenario(); defer { try? FileManager.default.removeItem(at: script.deletingLastPathComponent()) }
                let io = faults.io()
                do { _ = try DocumentSaver.save(request(script), io: io) { try AtomicFile.write(bytes("new"), to: script, io: io) } } catch {}
                runs += 1
                let label = "\(faults.mode) at step \(k) (\(probe.trace[k]))"
                // The text is the old text or the complete new one.
                let text = try Data(contentsOf: script)
                #expect(text == bytes("old") || text == bytes("new"), "\(label): text is \(String(decoding: text, as: UTF8.self))")
                CompanionStoreTests.assertConsistent(layout, old: old, new: new, label)
                // The previous good text is recoverable: it is the text, the pending copy, or slot 1.
                let pending = layout.backupsFolder.appendingPathComponent(BackupChain.pendingName)
                let held = [script, pending, BackupChain.slots(layout).first].compactMap { $0 }.compactMap { try? Data(contentsOf: $0) }
                #expect(held.contains(bytes("old")), "\(label): the previous text is nowhere")
                // Next launch: recover finishes the rotation; a plain save converges to the new state with the old text as slot 1.
                BackupChain.recover(text: script, keep: 3, layout: layout, io: StoreIO())
                _ = try DocumentSaver.save(request(script), io: StoreIO()) { try AtomicFile.write(bytes("new"), to: script, io: StoreIO()) }
                #expect(try Data(contentsOf: script) == bytes("new"), Comment(rawValue: label))
                let slots = try BackupChain.slots(layout).map { try String(contentsOf: $0, encoding: .utf8) }
                #expect(slots.first == "old", "\(label): slot 1 is \(slots)")
                #expect(!slots.isEmpty && slots.count <= 3)
                CompanionStoreTests.assertConsistent(layout, old: new, new: new, "\(label) after retry")
            }
        }
        #expect(runs == steps * 3)
    }

    @Test func diskFullWhileCopyingTheBackupFailsTheSaveBeforeTheTextMoves() throws {
        let (dir, script, layout) = try make(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = try save(script, "a"); _ = try save(script, "b")
        let probe = StoreIO(); _ = try save(script, "c", io: probe)
        let copyIndex = probe.trace.firstIndex { $0.hasPrefix("copy") }!
        let before = Scratch.snapshot(dir)
        #expect(throws: StoreFault.self) { _ = try save(script, "d", io: Faults(.partial(copyIndex, bytes: 0)).io()) }
        #expect(try Data(contentsOf: script) == bytes("c"))
        #expect(BackupChain.slots(layout).count == 2)
        _ = before
    }
}

@Suite struct SaveAsTests {
    @Test func saveAsCopiesTheFolderAndTheSourceStaysIntact() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.fountain"), b = dir.appendingPathComponent("b.fountain")
        try bytes("text").write(to: a)
        let la = CompanionLayout(script: a)
        let old = try CompanionStoreTests.seed(la)
        try AtomicFile.write(bytes("older"), to: la.backupsFolder.appendingPathComponent("backup-1.fountain"), io: StoreIO())
        try AtomicFile.write(bytes("p"), to: la.backupsFolder.appendingPathComponent(BackupChain.pendingName), io: StoreIO())
        let before = Scratch.snapshot(la.folder)
        _ = try DocumentSaver.save(DocumentSaveRequest(script: b, newText: bytes("text"), set: old, copyCompanionsFrom: a), io: StoreIO()) {
            try bytes("text").write(to: b)
        }
        let lb = CompanionLayout(script: b)
        var expected = before; expected.removeValue(forKey: "/backups/" + BackupChain.pendingName)
        #expect(Scratch.snapshot(lb.folder) == expected, "\(Scratch.snapshot(lb.folder).keys.sorted()) vs \(expected.keys.sorted())")
        #expect(Scratch.snapshot(la.folder) == before)
        #expect(CompanionStore.load(lb).set.versions == old.versions)
    }

    @Test func saveAsOverAScriptThatHasAFolderMovesItAsideNeverDeletesIt() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.fountain"), b = dir.appendingPathComponent("b.fountain")
        try bytes("A").write(to: a); try bytes("B").write(to: b)
        _ = try CompanionStoreTests.seed(CompanionLayout(script: a))
        var other = CompanionSet(); other.project.view.sidebar.width = 444
        try CompanionStore.write(other, dirty: .project, to: CompanionLayout(script: b), io: StoreIO())
        let theirs = Scratch.snapshot(CompanionLayout(script: b).folder)
        _ = try DocumentSaver.save(DocumentSaveRequest(script: b, newText: bytes("A"), copyCompanionsFrom: a), io: StoreIO()) { try bytes("A").write(to: b) }
        #expect(Scratch.snapshot(dir.appendingPathComponent("b.fountainstudio.replaced")) == theirs, "\(Scratch.snapshot(dir.appendingPathComponent("b.fountainstudio.replaced")).keys.sorted()) vs \(theirs.keys.sorted()) \((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])")
        #expect(CompanionStore.load(CompanionLayout(script: b)).set.bible == sampleBible(image: "bib-1.png"))
    }

    @Test func aFailedSaveAsLeavesNoHalfFolderAtTheDestination() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.fountain"), b = dir.appendingPathComponent("b.fountain")
        try bytes("A").write(to: a)
        let old = try CompanionStoreTests.seed(CompanionLayout(script: a))
        let probe = StoreIO()
        _ = try DocumentSaver.save(DocumentSaveRequest(script: b, newText: bytes("A"), set: old, copyCompanionsFrom: a), io: probe) { try bytes("A").write(to: b) }
        try FileManager.default.removeItem(at: b); try FileManager.default.removeItem(at: CompanionLayout(script: b).folder)
        let before = Scratch.snapshot(CompanionLayout(script: a).folder)
        for k in 0..<probe.trace.count {
            for faults in [Faults(.kill(k)), Faults(.failOnly(k))] {
                do { _ = try DocumentSaver.save(DocumentSaveRequest(script: b, newText: bytes("A"), set: old, copyCompanionsFrom: a), io: faults.io()) { try bytes("A").write(to: b) } } catch {}
                let folder = CompanionLayout(script: b).folder
                if FileManager.default.fileExists(atPath: folder.path) {
                    #expect(Scratch.snapshot(folder) == before, "step \(k): the destination folder exists but is not the complete copy")
                }
                #expect(Scratch.snapshot(CompanionLayout(script: a).folder) == before)
                try? FileManager.default.removeItem(at: b); try? FileManager.default.removeItem(at: folder)
                for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where n.hasPrefix(".") { try? FileManager.default.removeItem(at: dir.appendingPathComponent(n)) }
            }
        }
    }

    @Test func renamingTheScriptMovesTheFolderAndRefusesToOverwriteOne() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.fountain"), b = dir.appendingPathComponent("b.fountain")
        _ = try CompanionStoreTests.seed(CompanionLayout(script: a))
        let before = Scratch.snapshot(CompanionLayout(script: a).folder)
        try CompanionFolder.move(from: a, to: b, io: StoreIO())
        #expect(Scratch.snapshot(CompanionLayout(script: b).folder) == before)
        #expect(!FileManager.default.fileExists(atPath: CompanionLayout(script: a).folder.path))
        _ = try CompanionStoreTests.seed(CompanionLayout(script: a))
        #expect(throws: CompanionFolder.Failure.destinationExists) { try CompanionFolder.move(from: a, to: b, io: StoreIO()) }
        try CompanionFolder.move(from: dir.appendingPathComponent("none.fountain"), to: dir.appendingPathComponent("zz.fountain"), io: StoreIO())
    }
}
