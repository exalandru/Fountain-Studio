import Foundation

/// A preference suite of this test run. It is a path in the temporary folder, so that no file is ever made in
/// `~/Library/Preferences` (cfprefsd writes a removed domain's file back, even after the process is gone); the domain
/// and its file are removed when the run ends.
func testSuite(_ prefix: String) -> String {
    let folder = FileManager.default.temporaryDirectory.appending(path: "fs-test-preferences", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = folder.appending(path: prefix + "." + UUID().uuidString).path
    TestSuites.shared.add(name)
    return name
}

private final class TestSuites: @unchecked Sendable {
    static let shared = TestSuites()
    private let lock = NSLock()
    private var names: [String] = []

    private init() {
        atexit { TestSuites.shared.removeAll() }
    }

    func add(_ name: String) { lock.withLock { names.append(name) } }

    private func removeAll() {
        for name in lock.withLock({ names }) {
            UserDefaults.standard.removePersistentDomain(forName: name)
            CFPreferencesAppSynchronize(name as CFString)
            try? FileManager.default.removeItem(atPath: name + ".plist")
        }
    }
}
