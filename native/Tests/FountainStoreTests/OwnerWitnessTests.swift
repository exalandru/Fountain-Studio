import Foundation
import FountainCore
import Testing
@testable import FountainStore

/// Witness on COPIES of the owner's scripts (Step 4b). Runs only with FS_OWNER_WITNESS=<dir of copies>; it
/// prints counts, never content.
@Suite struct OwnerWitnessTests {
    @Test func importsTheCopiedScriptsAndReportsCounts() throws {
        guard let root = ProcessInfo.processInfo.environment["FS_OWNER_WITNESS"] else { return }
        let fm = FileManager.default
        var total = 0
        for folder in try fm.contentsOfDirectory(atPath: root).sorted() {
            let dir = URL(fileURLWithPath: root).appendingPathComponent(folder)
            for name in try fm.contentsOfDirectory(atPath: dir.path).sorted() where name.hasSuffix(".fountain") {
                let script = dir.appendingPathComponent(name)
                let before = try Scratch.snapshotAll(dir)
                let outcome = try #require(ElectronMigration.importIfNeeded(script: script, io: StoreIO()))
                let (set, _) = CompanionStore.load(CompanionLayout(script: script))
                let a = set.project.assistant
                let findings = a.inconsistencies.items.count + a.repetitions.items.count + a.voiceConsistency.entries.reduce(0) { $0 + $1.value.items.count }
                let after = try Scratch.snapshotAll(dir)
                let untouched = before.allSatisfy { after[$0.key] == $0.value }
                print("WITNESS \(folder): script#\(total + 1) wrote=\(outcome.wrote) bibleEntries=\(set.bible.entries.count) versions=\(set.versions.versions.count) pictures=\(outcome.pictures) voiceAnalyses=\(a.voiceConsistency.entries.count) findings=\(findings) revisionLocked=\(set.project.revision.versionId != nil) reportItems=\(outcome.report.items.count) health=\(set.health.values.map { "\($0)" }.sorted()) oldFilesUntouched=\(untouched) newFiles=\(after.keys.filter { !before.keys.contains($0) }.count)")
                total += 1
            }
        }
        print("WITNESS total scripts=\(total)")
        #expect(total > 0)
    }
}

extension Scratch {
    static func snapshotAll(_ root: URL) throws -> [String: Data] { snapshot(root) }
}
