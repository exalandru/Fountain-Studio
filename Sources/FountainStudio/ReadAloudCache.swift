import CryptoKit
import FountainAI
import Foundation

/// Clips already received, one file each, named by what they depend on and nothing else (R7). Audio only: no key, no
/// text. At most `limit` bytes; the one used longest ago goes first.
struct ReadAloudCache: Sendable {
    let folder: URL
    var limit = 500 * 1024 * 1024

    /// `~/Library/Caches/<bundle id>/ReadAloud/`.
    static func standard() -> ReadAloudCache {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let app = Bundle.main.bundleIdentifier ?? "com.exalandru.fountainstudio"
        return ReadAloudCache(folder: caches.appending(path: app, directoryHint: .isDirectory).appending(path: "ReadAloud", directoryHint: .isDirectory))
    }

    /// SHA-256 of provider, model, voice, spoken text, direction and language; for a server of the author's, of its
    /// origin too (`server`), since its voices and models belong to it.
    static func name(provider: SpeechProvider, request: SpeechRequest, server: String? = nil) -> String {
        var fields = [provider.rawValue, request.model, request.voice, request.text, request.cues.map(\.rawValue).joined(separator: ","), request.language ?? ""]
        if let server { fields.append(server) }
        // Length-prefixed: two different lists can never give the same bytes.
        var bytes = Data()
        for field in fields { bytes.append(Data("\(field.utf8.count):\(field)".utf8)) }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func clip(_ name: String) -> Data? {
        let file = folder.appending(path: name)
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    /// A clip that cannot be written is simply not kept.
    func store(_ data: Data, _ name: String) {
        guard data.count <= limit else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? data.write(to: folder.appending(path: name), options: .atomic)) != nil else { return }
        trim(keeping: name)
    }

    func remove(_ name: String) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }

    /// Bytes kept.
    func size() -> Int { files().reduce(0) { $0 + $1.size } }

    func clear() {
        for file in files() { try? FileManager.default.removeItem(at: file.url) }
    }

    private func files() -> [(url: URL, size: Int, used: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true else { return nil }
            return (url, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }
    }

    private func trim(keeping name: String) {
        let all = files().sorted { $0.used < $1.used }
        var total = all.reduce(0) { $0 + $1.size }
        for file in all where total > limit && file.url.lastPathComponent != name {
            if (try? FileManager.default.removeItem(at: file.url)) != nil { total -= file.size }
        }
    }
}
