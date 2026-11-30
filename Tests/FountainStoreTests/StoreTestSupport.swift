import Foundation
import FountainCore
@testable import FountainStore

/// A fault plan over the primitives of a `StoreIO`, counted from 0 across the whole sequence.
final class Faults: @unchecked Sendable {
    enum Mode: Sendable {
        /// The process dies at operation k: that operation and every later one (cleanups included) fail.
        case kill(Int)
        /// Only operation k fails; the code gets to clean up.
        case failOnly(Int)
        /// Operation k, a write or a copy, stores `bytes` bytes then fails (disk full); later ops proceed.
        case partial(Int, bytes: Int)
    }
    private let lock = NSLock()
    private var counter = 0
    let mode: Mode
    init(_ mode: Mode) { self.mode = mode }

    func io() -> StoreIO {
        StoreIO { [self] step, _ in
            lock.lock()
            let index = counter
            counter += 1
            lock.unlock()
            switch mode {
            case .kill(let k): return index >= k ? .fail(StoreFault("killed at \(k)")) : .proceed
            case .failOnly(let k): return index == k ? .fail(StoreFault("failed at \(k)")) : .proceed
            case .partial(let k, let bytes):
                guard index == k else { return .proceed }
                return step == .writeFile || step == .copy ? .partial(bytes: bytes) : .fail(StoreFault("failed at \(k)"))
            }
        }
    }
}

enum Scratch {
    static func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fs-store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Every regular file under `root`, relative path -> bytes.
    static func snapshot(_ root: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        let root = root.resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let url as URL in walker {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                out[String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count))] = try? Data(contentsOf: url)
            }
        }
        return out
    }
}

func bytes(_ s: String) -> Data { Data(s.utf8) }
