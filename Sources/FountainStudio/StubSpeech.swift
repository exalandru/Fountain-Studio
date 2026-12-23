import FountainAI
import Foundation

/// Canned answers for speech (captures only, with `--ai-stub`): voice lists in each provider's wire format, a short
/// silence for a line. `--speech-stub-fail=network|key` makes every line fail instead, `--speech-stub-hang` never answers.
enum StubSpeech {
    static func transport() -> StubTransport {
        let failure = CommandLine.arguments.lazy.compactMap { $0.hasPrefix("--speech-stub-fail=") ? String($0.dropFirst(19)) : nil }.first
        let hang = CommandLine.arguments.contains("--speech-stub-hang")
        return StubTransport { plan, _ in
            if plan.url.contains("/voices") { return .json(voices(plan.url)) }
            if failure == "network" { return .init(failure: .notConnectedToInternet) }
            if failure == "key" { return .init(status: 401, chunks: [Data("{}".utf8)]) }
            let audio = speechWAV([Float](repeating: 0, count: 22_050 * 120), sampleRate: 22_050)
            if hang { return .init(hangs: true) }
            return plan.url.contains("mistral") ? .json("{\"audio_data\":\"\(audio.base64EncodedString())\"}") : .init(chunks: [audio])
        }
    }

    private static func voices(_ url: String) -> String {
        if url.contains("elevenlabs") {
            return "{\"voices\":[" + [("rachel", "Rachel", "american"), ("george", "George", "british"), ("alice", "Alice", "british")]
                .map { "{\"voice_id\":\"\($0.0)\",\"name\":\"\($0.1)\",\"labels\":{\"accent\":\"\($0.2)\",\"language\":\"en\"}}" }.joined(separator: ",") + "]}"
        }
        // Mistral's shape; the names are the mockup's, illustrative.
        let presets = [("oliver", "Oliver", "en_gb", "male"), ("jane", "Jane", "en_gb", "female"), ("harriet", "Harriet", "en_gb", "female"),
                       ("david", "David", "en_gb", "male"), ("sky", "Sky", "en_gb", "female"), ("paul", "Paul", "en_us", "male")]
        return "{\"data\":[" + presets.map { "{\"slug\":\"\($0.0)\",\"name\":\"\($0.1)\",\"languages\":[\"\($0.2)\"],\"gender\":\"\($0.3)\"}" }.joined(separator: ",") + "]}"
    }
}
