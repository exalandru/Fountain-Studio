import Foundation

// The only door to the disk for everything the Store writes (invariant I3). Every primitive goes
// through `StoreIO`, which can be given a fault hook: tests fail, truncate or "kill" the process at any
// step and assert what is left on disk. In the app the hook is nil and the primitives are plain POSIX.

/// The primitive operations of a write sequence.
public enum StoreStep: String, Sendable {
    case createDirectory, writeFile, syncFile, rename, syncDirectory, remove, copy
}

/// What a fault hook decides for one primitive.
public enum FaultAction: Sendable {
    case proceed
    /// The operation does not happen; the error is thrown.
    case fail(StoreFault)
    /// A write/copy that stores only the first `bytes` bytes, then fails (a disk filling up).
    case partial(bytes: Int)
}

public struct StoreFault: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

public enum StoreIOError: Error, Equatable, Sendable {
    case posix(operation: String, path: String, code: Int32)
}

public final class StoreIO: @unchecked Sendable {
    public typealias Hook = @Sendable (StoreStep, URL) -> FaultAction

    private let lock = NSLock()
    private var hook: Hook?
    private var steps: [String] = []

    public init(hook: Hook? = nil) { self.hook = hook }

    public func setHook(_ hook: Hook?) {
        lock.lock(); defer { lock.unlock() }
        self.hook = hook
    }

    /// `step path` for every primitive attempted, in order (the fault tests enumerate it).
    public var trace: [String] {
        lock.lock(); defer { lock.unlock() }
        return steps
    }

    private func gate(_ step: StoreStep, _ url: URL) throws -> FaultAction {
        lock.lock()
        steps.append("\(step.rawValue) \(url.lastPathComponent)")
        let hook = self.hook
        lock.unlock()
        let action = hook?(step, url) ?? .proceed
        if case .fail(let fault) = action { throw fault }
        return action
    }

    private func posix(_ operation: String, _ url: URL, _ code: Int32 = errno) -> StoreIOError {
        .posix(operation: operation, path: url.path, code: code)
    }

    // MARK: Primitives

    public func createDirectory(_ url: URL) throws {
        _ = try gate(.createDirectory, url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// Creates `url` (it must not exist) and writes `data`. NOT durable until `syncFile`.
    public func writeFile(_ url: URL, _ data: Data) throws {
        let action = try gate(.writeFile, url)
        var payload = data
        var failure: StoreFault?
        if case .partial(let n) = action {
            payload = data.prefix(max(0, min(n, data.count)))
            failure = StoreFault("disk full after \(payload.count) bytes")
        }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { throw posix("open", url) }
        var offset = 0
        var code: Int32 = 0
        payload.withUnsafeBytes { raw in
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 { if errno == EINTR { continue }; code = errno; return }
                offset += n
            }
        }
        close(fd)
        if code != 0 { throw posix("write", url, code) }
        if let failure { throw failure }
    }

    public func syncFile(_ url: URL) throws {
        _ = try gate(.syncFile, url)
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw posix("open", url) }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw posix("fsync", url) }
    }

    /// Atomic replace (rename(2): the target is the old file or the new one, never a mix).
    public func rename(_ from: URL, _ to: URL) throws {
        _ = try gate(.rename, to)
        guard Darwin.rename(from.path, to.path) == 0 else { throw posix("rename", to) }
    }

    /// Persists a directory entry after a rename. Best effort in the callers, as in the Electron build.
    public func syncDirectory(_ url: URL) throws {
        _ = try gate(.syncDirectory, url)
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw posix("open", url) }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw posix("fsync", url) }
    }

    /// Removes a file or a folder; a missing item is not an error.
    public func remove(_ url: URL) throws {
        _ = try gate(.remove, url)
        do { try FileManager.default.removeItem(at: url) } catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    /// Copies a file (`partial` stores a prefix then fails) or a whole folder.
    public func copy(_ from: URL, _ to: URL) throws {
        let action = try gate(.copy, to)
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: from.path, isDirectory: &isDirectory)
        if case .partial(let n) = action, !isDirectory.boolValue {
            let data = try Data(contentsOf: from)
            let fd = open(to.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if fd >= 0 {
                let prefix = data.prefix(max(0, min(n, data.count)))
                prefix.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
                close(fd)
            }
            throw StoreFault("disk full while copying")
        }
        try FileManager.default.copyItem(at: from, to: to)
    }

    // MARK: Compositions

    public func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
}

/// The write the Electron build used (`atomic.ts`): a sibling temporary, flushed, renamed over the target,
/// the directory flushed. The target is the previous file or the complete new one; a failed attempt removes
/// its temporary (a killed process leaves a `.name.<id>.tmp` the next save sweeps).
public enum AtomicFile {
    public static func write(_ data: Data, to url: URL, io: StoreIO) throws {
        let directory = url.deletingLastPathComponent()
        try io.createDirectory(directory)
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp")
        do {
            try io.writeFile(temporary, data)
            try io.syncFile(temporary)
        } catch {
            try? io.remove(temporary)
            throw error
        }
        do {
            try io.rename(temporary, url)
        } catch {
            try? io.remove(temporary)
            throw error
        }
        try? io.syncDirectory(directory)
    }

    /// True for the names `write` gives its temporaries.
    public static func isTemporary(_ name: String) -> Bool { name.hasPrefix(".") && name.hasSuffix(".tmp") }
}
