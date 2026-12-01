import Foundation
import FountainCore
import Testing
@testable import FountainStore

// Plan step 2, part B: project discovery (I-P1) and membership (I-P2) on real temporary directories.

private func mkdir(_ url: URL) throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
private func touch(_ url: URL, _ text: String = "x") throws {
    try mkdir(url.deletingLastPathComponent())
    try Data(text.utf8).write(to: url)
}
private func link(_ url: URL, to target: URL) throws {
    try mkdir(url.deletingLastPathComponent())
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
}

/// Directory URLs compare unequal with and without a trailing slash: compare what matters, the paths.
private func flat(_ d: ProjectDiscovery) -> String {
    switch d {
    case .project(let root, let name): return "project \(root.path) \(name)"
    case .ambiguous(let folder, let names): return "ambiguous \(folder.path) \(names.joined(separator: "|"))"
    case .loose: return "loose"
    }
}
private func project(_ root: URL, _ name: String) -> String { "project \(root.path) \(name)" }

@Suite struct ProjectLocatorTests {
    /// A scratch tree whose paths are already resolved (the temporary directory is itself behind /var -> /private/var).
    static func tree() throws -> URL { try Scratch.directory().resolvingSymlinksInPath() }

    @Test func theNearestProjectWins() throws {
        let base = try Self.tree(); defer { try? FileManager.default.removeItem(at: base) }
        try mkdir(base.appendingPathComponent("Outer.fountainproject"))
        try mkdir(base.appendingPathComponent("sub/Inner.fountainproject"))
        let script = base.appendingPathComponent("sub/deep/er/s.fountain")
        try touch(script)
        #expect(flat(ProjectLocator.find(forScript: script, home: base)) == project(base.appendingPathComponent("sub"), "Inner.fountainproject"))
        // A script above the inner project belongs to the outer one.
        let top = base.appendingPathComponent("top.fountain"); try touch(top)
        #expect(flat(ProjectLocator.find(forScript: top, home: base)) == project(base, "Outer.fountainproject"))
        // A script in the project's own folder.
        let beside = base.appendingPathComponent("sub/b.fountain"); try touch(beside)
        #expect(flat(ProjectLocator.find(forScript: beside, home: base)) == project(base.appendingPathComponent("sub"), "Inner.fountainproject"))
    }

    @Test func twoProjectsInOneFolderStopTheWalk() throws {
        let base = try Self.tree(); defer { try? FileManager.default.removeItem(at: base) }
        try mkdir(base.appendingPathComponent("Outer.fountainproject"))
        try mkdir(base.appendingPathComponent("sub/B.fountainproject"))
        try mkdir(base.appendingPathComponent("sub/a.FOUNTAINPROJECT"))
        let script = base.appendingPathComponent("sub/x/s.fountain"); try touch(script)
        #expect(flat(ProjectLocator.find(forScript: script, home: base))
            == "ambiguous \(base.appendingPathComponent("sub").path) B.fountainproject|a.FOUNTAINPROJECT")
    }

    @Test func noProjectIsALooseScript() throws {
        let base = try Self.tree(); defer { try? FileManager.default.removeItem(at: base) }
        try mkdir(base.appendingPathComponent("notes.fountainproject.txt"))
        try mkdir(base.appendingPathComponent("A.fountainstudio"))
        let script = base.appendingPathComponent("a/s.fountain"); try touch(script)
        #expect(flat(ProjectLocator.find(forScript: script, home: base)) == "loose")
    }

    @Test func theSuffixIsCaseInsensitiveAndOnlyDirectoriesCount() throws {
        let base = try Self.tree(); defer { try? FileManager.default.removeItem(at: base) }
        let script = base.appendingPathComponent("a/s.fountain"); try touch(script)
        try touch(base.appendingPathComponent("a/File.fountainproject"), "a plain file")
        #expect(flat(ProjectLocator.find(forScript: script, home: base)) == "loose")
        try mkdir(base.appendingPathComponent("Mixed.FountainProject"))
        #expect(flat(ProjectLocator.find(forScript: script, home: base)) == project(base, "Mixed.FountainProject"))
    }

    @Test func aSymlinkedProjectFolderIsIgnored() throws {
        let base = try Self.tree(); defer { try? FileManager.default.removeItem(at: base) }
        let elsewhere = base.appendingPathComponent("elsewhere/Real.fountainproject"); try mkdir(elsewhere)
        try link(base.appendingPathComponent("work/Linked.fountainproject"), to: elsewhere)
        let script = base.appendingPathComponent("work/s.fountain"); try touch(script)
        #expect(flat(ProjectLocator.find(forScript: script, home: base)) == "loose")
    }

    @Test func aSymlinkedAncestorIsNotFollowedWhileWalking() throws {
        let base = try Self.tree(); defer { try? FileManager.default.removeItem(at: base) }
        // `base/project/` holds a project and a link `Link -> base/other/real`; the script is reached through it.
        try mkdir(base.appendingPathComponent("project/P.fountainproject"))
        let real = base.appendingPathComponent("other/real")
        try touch(real.appendingPathComponent("s.fountain"))
        try link(base.appendingPathComponent("project/Link"), to: real)
        let viaLink = base.appendingPathComponent("project/Link/s.fountain")
        #expect(FileManager.default.fileExists(atPath: viaLink.path))
        // The script is resolved once, to where it really is: the walk goes up from there, not through the link.
        #expect(flat(ProjectLocator.find(forScript: viaLink, home: base)) == "loose")
        // The real location inside the project is found.
        try touch(base.appendingPathComponent("project/in/s.fountain"))
        #expect(flat(ProjectLocator.find(forScript: base.appendingPathComponent("project/in/s.fountain"), home: base)) == project(base.appendingPathComponent("project"), "P.fountainproject"))
    }

    @Test func theWalkStopsAfterHome() throws {
        let base = try Self.tree(); defer { try? FileManager.default.removeItem(at: base) }
        // A project ABOVE home is never found.
        try mkdir(base.appendingPathComponent("Above.fountainproject"))
        let home = base.appendingPathComponent("home")
        let script = home.appendingPathComponent("work/s.fountain"); try touch(script)
        #expect(flat(ProjectLocator.find(forScript: script, home: home)) == "loose")
        // A project in home itself is found (home is included).
        try mkdir(home.appendingPathComponent("Mine.fountainproject"))
        #expect(flat(ProjectLocator.find(forScript: script, home: home)) == project(home, "Mine.fountainproject"))
        // Without that bound the outer one would have been the answer for a script outside home.
        let outside = base.appendingPathComponent("elsewhere/s.fountain"); try touch(outside)
        #expect(flat(ProjectLocator.find(forScript: outside, home: home)) == project(base, "Above.fountainproject"))
    }

    @Test func aHomeGivenThroughALinkStillBounds() throws {
        let base = try Self.tree(); defer { try? FileManager.default.removeItem(at: base) }
        try mkdir(base.appendingPathComponent("Above.fountainproject"))
        let home = base.appendingPathComponent("home"); try mkdir(home)
        let alias = base.appendingPathComponent("alias"); try link(alias, to: home)
        let script = home.appendingPathComponent("s.fountain"); try touch(script)
        #expect(flat(ProjectLocator.find(forScript: script, home: alias)) == "loose")
    }

    @Test func theWalkEndsAtTheVolumeRoot() {
        // A script directly under "/" : the chain is ["/"], nothing above it, and it terminates.
        #expect(ProjectLocator.find(forScript: URL(fileURLWithPath: "/no-such-script.fountain"), home: URL(fileURLWithPath: "/nonexistent-home")) == .loose)
    }
}

@Suite struct ProjectScannerTests {
    /// The tree of the plan's witness: versions, backups, hidden folder, a package, a symlink loop, a nested project, two collections.
    static func fixture() throws -> URL {
        let root = try Scratch.directory().resolvingSymlinksInPath()
        try touch(root.appendingPathComponent("Proj.fountainproject/manifest.json"), "{}")
        try touch(root.appendingPathComponent("Proj.fountainproject/notes.fountain"))
        try touch(root.appendingPathComponent("top.fountain"))
        try touch(root.appendingPathComponent("readme.txt"))
        try touch(root.appendingPathComponent("Main story/A.fountain"))
        try touch(root.appendingPathComponent("Main story/Sub/C.fountain"))
        try touch(root.appendingPathComponent("Main story/A.fountainstudio/script.json"))
        try touch(root.appendingPathComponent("Main story/A.fountainstudio/versions/20260101-0000-v-a.fountain"))
        try touch(root.appendingPathComponent("Main story/A.fountainstudio/backups/backup-1.fountain"))
        try touch(root.appendingPathComponent("Spin-off/B.fountain"))
        try touch(root.appendingPathComponent("Spin-off/B 2.FOUNTAIN"))
        try touch(root.appendingPathComponent(".hidden/H.fountain"))
        try touch(root.appendingPathComponent("Pack.rtfd/TXT.rtf"))
        try touch(root.appendingPathComponent("Pack.rtfd/Inside.fountain"))
        try touch(root.appendingPathComponent("Nested/N.fountain"))
        try touch(root.appendingPathComponent("Nested/Deep/D.fountain"))
        try touch(root.appendingPathComponent("Nested/Inner.fountainproject/manifest.json"), "{}")
        // A loop and a link to a script.
        try link(root.appendingPathComponent("Main story/loop"), to: root)
        try link(root.appendingPathComponent("Main story/up"), to: root.deletingLastPathComponent())
        try link(root.appendingPathComponent("Spin-off/link.fountain"), to: root.appendingPathComponent("top.fountain"))
        return root
    }

    @Test func theFixtureTreeGivesTheMembersOfIPTwo() throws {
        let root = try Self.fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let result = ProjectScanner.scan(root: root)
        // Core's order: the root's scripts, then each collection, by file name; the extension is case-sensitive.
        #expect(result.members.map(\.relativePath) == ["top.fountain", "Main story/A.fountain", "Main story/Sub/C.fountain", "Spin-off/B.fountain"])
        #expect(Set(result.members.compactMap(\.collection)) == ["Main story", "Spin-off"])
        #expect(result.members.first?.collection == nil, "the root's scripts come first")
        let reasons = Dictionary(uniqueKeysWithValues: result.excluded.map { ($0.path, $0.reason) })
        #expect(reasons["Proj.fountainproject"] == .projectFolder)
        #expect(reasons["Main story/A.fountainstudio"] == .companionFolder)
        #expect(reasons[".hidden"] == .hidden)
        #expect(reasons["Pack.rtfd"] == .package)
        #expect(reasons["Main story/loop"] == .symlink && reasons["Main story/up"] == .symlink && reasons["Spin-off/link.fountain"] == .symlink)
        #expect(reasons["Nested"] == .nestedProject)
        // Nothing of the excluded subtrees leaked in.
        for member in result.members {
            for banned in ["versions", "backups", ".hidden", "Pack.rtfd", "Nested", "Inner", "Proj.fountainproject", "loop"] {
                #expect(!member.relativePath.contains(banned), "\(member.relativePath)")
            }
        }
    }

    @Test func aRtfdIsAPackageAndTheLoopDoesNotHangTheListing() throws {
        let root = try Self.fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let all = ProjectScanner.entries(root: root, prune: false)
        let pack = try #require(all.first { $0.components == ["Pack.rtfd"] })
        #expect(pack.isPackage && pack.isDirectory)
        let loop = try #require(all.first { $0.components == ["Main story", "loop"] })
        #expect(loop.isSymlink && !loop.isDirectory)
        #expect(!all.contains { $0.components.count > 2 && $0.components[1] == "loop" }, "a symlink is listed and never descended")
        #expect(all.contains { $0.components == [".hidden"] && $0.isHidden })
    }

    @Test func prunedAndUnprunedListingsGiveTheSameMembers() throws {
        let root = try Self.fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let pruned = ProjectScanner.scan(root: root, prune: true)
        let full = ProjectScanner.scan(root: root, prune: false)
        #expect(pruned.members == full.members)
        #expect(pruned.excluded.sorted { $0.path < $1.path } == full.excluded.sorted { $0.path < $1.path })
        let a = ProjectScanner.entries(root: root, prune: true), b = ProjectScanner.entries(root: root, prune: false)
        #expect(a.count < b.count, "pruning actually skips the descent (\(a.count) < \(b.count))")
        #expect(!a.contains { $0.components.starts(with: ["Main story", "A.fountainstudio", "versions"]) })
        #expect(b.contains { $0.components.starts(with: ["Main story", "A.fountainstudio", "versions"]) })
    }

    @Test func aMissingRootListsNothing() {
        let result = ProjectScanner.scan(root: URL(fileURLWithPath: "/no/such/folder-\(UUID().uuidString)"))
        #expect(result == ProjectMembership())
    }
}
