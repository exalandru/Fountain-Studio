import FountainAppModel
import FountainCore
import Foundation

/// Creates scripts and collections inside a project folder (plan step 4). The only code that makes them: always
/// through `NSFileCoordinator` (other apps and the file presenters see an ordinary coordinated write) and never over
/// an existing item. The new script is an EMPTY file: that is exactly what `File > New` writes for a text nobody
/// typed in (the document writes the editor's text, which is empty).
enum ProjectFolderOps {
    enum Failure: Error, LocalizedError, Equatable {
        case name(ProjectNameError)
        case disk(String)

        var errorDescription: String? {
            switch self {
            case .name(let e): return e.message
            case .disk(let message): return message
            }
        }
    }

    /// The names inside `folder` (empty when it cannot be listed).
    static func entries(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    /// `<root>/<collection>/<name>.fountain` (the root when `collection` is nil). The folder must exist already.
    static func createScript(named typed: String, collection: String?, root: URL) -> Result<URL, Failure> {
        let folder = collection.map { root.appendingPathComponent($0, isDirectory: true) } ?? root
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failure(.disk(Loc.format("project.create.noFolder", folder.lastPathComponent)))
        }
        switch ProjectNaming.scriptName(typed, existing: entries(in: folder)) {
        case .failure(let e): return .failure(.name(e))
        case .success(let name):
            let url = folder.appendingPathComponent(name + ".fountain")
            return write(url, directory: false)
        }
    }

    /// `<root>/<name>/`, an empty folder: a collection.
    static func createCollection(named typed: String, root: URL) -> Result<URL, Failure> {
        switch ProjectNaming.collectionName(typed, existing: entries(in: root)) {
        case .failure(let e): return .failure(.name(e))
        case .success(let name): return write(root.appendingPathComponent(name, isDirectory: true), directory: true)
        }
    }

    private static func write(_ url: URL, directory: Bool) -> Result<URL, Failure> {
        var coordinationError: NSError?
        var outcome: Result<URL, Failure> = .failure(.disk(Loc.format("project.create.failed", url.lastPathComponent)))
        // On the calling (main) thread: safe because no presenter of the app answers on the main queue (they are
        // delivered on `FilePresenterQueue.make()` and hop to the main actor afterwards): a coordinator held by the main
        // thread therefore never waits for an answer only the main thread could give.
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { target in
            do {
                if directory {
                    // Not `withIntermediateDirectories`: an existing folder is a refusal, not a success.
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                } else {
                    try Data().write(to: target, options: [.withoutOverwriting])
                }
                outcome = .success(target)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                outcome = .failure(.name(.exists))
            } catch {
                outcome = .failure(.disk(error.localizedDescription))
            }
        }
        if let coordinationError { return .failure(.disk(coordinationError.localizedDescription)) }
        return outcome
    }
}

/// The queue every file presenter of the app is delivered on. NEVER `OperationQueue.main`: a coordinated write made by
/// the main thread (Step 4's "New script", or any other) would then wait for a presenter that waits for the main thread,
/// and so would every other process's write against a presented item (measured: ~70 s). The presenters only hop to the
/// main actor (asynchronously) once they are called.
enum FilePresenterQueue {
    static func make(_ name: String) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = name
        queue.maxConcurrentOperationCount = 1
        return queue
    }
}
