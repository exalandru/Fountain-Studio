import Foundation
import Testing
@testable import FountainStore

/// I3 on the write primitive: fail, kill or fill the disk at every step.
@Suite struct AtomicFileTests {
    @Test func writesAndLeavesNoTemporary() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.json")
        let io = StoreIO()
        try AtomicFile.write(bytes("one"), to: url, io: io)
        try AtomicFile.write(bytes("two"), to: url, io: io)
        #expect(try Data(contentsOf: url) == bytes("two"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["a.json"])
        #expect(io.trace.map { $0.split(separator: " ")[0] }.prefix(5) == ["createDirectory", "writeFile", "syncFile", "rename", "syncDirectory"])
    }

    /// Runs the write once clean to learn its steps, then once per step per fault mode.
    @Test func everyStepAndEveryModeLeavesTheOldFileOrTheCompleteNewOne() throws {
        let old = bytes(String(repeating: "old ", count: 500)), new = bytes(String(repeating: "new ", count: 700))
        func run(_ faults: Faults?) throws -> (Data?, [String], Bool) {
            let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appendingPathComponent("a.json")
            try old.write(to: url)
            let io = faults?.io() ?? StoreIO()
            var threw = false
            do { try AtomicFile.write(new, to: url, io: io) } catch { threw = true }
            return (try? Data(contentsOf: url), (try? FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()) ?? [], threw)
        }
        let clean = StoreIO()
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        try AtomicFile.write(new, to: dir.appendingPathComponent("a.json"), io: clean)
        let steps = clean.trace.count
        #expect(steps == 5)
        var cases = 0
        for k in 0..<steps {
            for faults in [Faults(.kill(k)), Faults(.failOnly(k)), Faults(.partial(k, bytes: 7)), Faults(.partial(k, bytes: 0))] {
                let (data, names, threw) = try run(faults)
                cases += 1
                #expect(data == old || data == new, "mode \(faults.mode) step \(k): the file is neither the old nor the new one")
                // syncDirectory (the last step) is best effort after the rename: the write counts as done.
                if k < 4 { #expect(threw && data == old, "mode \(faults.mode) step \(k): a failed write must keep the old file") }
                else { #expect(data == new) }
                if case .failOnly = faults.mode { #expect(names == ["a.json"], "step \(k): temporary left behind: \(names)") }
                if case .partial = faults.mode { #expect(names == ["a.json"], "step \(k): temporary left behind: \(names)") }
                if case .kill = faults.mode { #expect(names.filter { !AtomicFile.isTemporary($0) } == ["a.json"]) }
            }
        }
        #expect(cases == 20)
    }

    @Test func aKilledSaveLeavesATemporaryTheNextSweepRemovesOnceItIsOld() throws {
        let dir = try Scratch.directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let layout = CompanionLayout(script: dir.appendingPathComponent("s.fountain"))
        try? AtomicFile.write(bytes("x"), to: layout.projectFile, io: Faults(.kill(3)).io())
        let left = try FileManager.default.contentsOfDirectory(atPath: layout.folder.path)
        #expect(left.count == 1 && AtomicFile.isTemporary(left[0]))
        CompanionStore.sweepTemporaries(layout, io: StoreIO())
        #expect(try FileManager.default.contentsOfDirectory(atPath: layout.folder.path).count == 1, "a recent temporary may be a write in progress")
        CompanionStore.sweepTemporaries(layout, now: Date().addingTimeInterval(120), io: StoreIO())
        #expect(try FileManager.default.contentsOfDirectory(atPath: layout.folder.path).isEmpty)
    }
}
