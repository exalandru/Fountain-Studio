import AVFoundation
import FountainAI
import FountainCore
import Foundation

/// The voices of macOS, rendered to memory, never to the loudspeaker. They do not act: a cue only shifts pitch, speed
/// and level.
enum MacVoices {
    static func voices() -> [SpeechVoice] {
        var seen = Set<String>()
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.contains(".siri.") && !$0.identifier.contains(".speech.synthesis.") }
            // The better recording of a name first, the old synthetic family last.
            .sorted { (rank($0), $1.name, $1.identifier) > (rank($1), $0.name, $0.identifier) }
            .filter { seen.insert($0.language + shortName($0)).inserted }
            .map { voice in
                SpeechVoice(
                    id: voice.identifier, name: shortName(voice),
                    detail: Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language, language: voice.language)
            }
    }

    private static func shortName(_ voice: AVSpeechSynthesisVoice) -> String { voice.name.components(separatedBy: " (")[0] }

    private static func rank(_ v: AVSpeechSynthesisVoice) -> Int { v.quality.rawValue * 2 + (v.identifier.contains("eloquence") ? 0 : 1) }

    struct Delivery: Equatable {
        /// `pitchMultiplier`, a factor on the default rate, the volume, and silence before the line in seconds.
        var pitch: Float = 1
        var speed: Float = 1
        var volume: Float = 1
        var leadingSilence = 0.0
    }

    static func delivery(_ cues: [ReadingCue]) -> Delivery {
        var d = Delivery()
        for cue in cues {
            switch cue {
            case .angry: d.pitch *= 1.09; d.speed *= 1.1
            case .excited, .happy: d.pitch *= 1.15; d.speed *= 1.08
            case .surprised: d.pitch *= 1.2
            case .anxious: d.pitch *= 1.08; d.speed *= 1.12; d.volume *= 0.85
            case .sad, .tired: d.pitch *= 0.88; d.speed *= 0.85; d.volume *= 0.75
            case .calm: d.pitch *= 0.95; d.speed *= 0.93
            case .sarcastic: d.pitch *= 0.95; d.speed *= 0.93
            case .amused, .curious: d.pitch *= 1.07
            case .frustrated: d.speed *= 1.07
            case .whisper: d.volume *= 0.45
            case .shout: d.pitch *= 1.1
            case .slow: d.speed *= 0.82
            case .fast: d.speed *= 1.22
            case .pause, .sigh, .laugh, .cry: d.leadingSilence = 0.6
            }
        }
        d.pitch = min(2, max(0.5, d.pitch))
        d.volume = min(1, max(0.1, d.volume))
        return d
    }

    /// One line as a WAV clip. A line without a letter or a digit ("…", "--") is a beat of silence. Cancelling stops
    /// the synthesizer; a voice that stays silent for `timeout` of main-thread time ends with an error.
    static func render(_ text: String, voice: String, cues: [ReadingCue] = [], timeout: Duration = .seconds(30)) async throws -> Data {
        guard let chosen = AVSpeechSynthesisVoice(identifier: voice) else { throw SpeechError(.voiceUnavailable) }
        if !text.contains(where: { $0.isLetter || $0.isNumber }) {
            return speechWAV([Float](repeating: 0, count: 11_025), sampleRate: 22_050)
        }
        let delivery = delivery(cues)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = chosen
        utterance.pitchMultiplier = delivery.pitch
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * delivery.speed))
        utterance.volume = delivery.volume
        let (samples, rate) = try await MacRender().run(utterance, timeout: timeout)
        return speechWAV([Float](repeating: 0, count: Int(delivery.leadingSilence * rate)) + samples, sampleRate: rate)
    }
}

/// One utterance written to memory. All its state is behind the lock.
private final class MacRender: @unchecked Sendable {
    private let synthesizer = AVSpeechSynthesizer()
    private let lock = NSLock()
    private var samples: [Float] = []
    private var sampleRate = 0.0
    private var continuation: CheckedContinuation<([Float], Double), Error>?
    private var finished: Result<([Float], Double), Error>?

    func run(_ utterance: AVSpeechUtterance, timeout: Duration) async throws -> ([Float], Double) {
        nonisolated(unsafe) let utterance = utterance
        let step = max(0.1, Double(timeout.components.seconds) / 3)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<([Float], Double), Error>) in
                lock.lock()
                if let finished {
                    lock.unlock()
                    continuation.resume(with: finished)
                    return
                }
                self.continuation = continuation
                lock.unlock()
                // The synthesizer delivers its buffers on the main queue: it is started and watched there.
                DispatchQueue.main.async { [self] in
                    lock.lock(); let over = finished != nil; lock.unlock()
                    if over { return }
                    synthesizer.write(utterance) { [self] buffer in receive(buffer) }
                    watch(seen: 0, idle: 0, every: step)
                }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    /// Fails after three rounds without a new sample. The rounds run on the main queue, behind any delivery already
    /// waiting there, so a busy main thread is not taken for a silent voice.
    private func watch(seen: Int, idle: Int, every step: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + step) { [weak self] in
            guard let self else { return }
            lock.lock(); let count = samples.count; let over = finished != nil; lock.unlock()
            if over { return }
            let quiet = count == seen ? idle + 1 : 0
            if quiet >= 3 { finish(.failure(SpeechError(.voiceUnavailable))) } else { watch(seen: count, idle: quiet, every: step) }
        }
    }

    private func receive(_ buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        let count = Int(pcm.frameLength)
        // An empty buffer ends the utterance.
        if count == 0 {
            lock.lock(); let all = samples; let rate = sampleRate; lock.unlock()
            finish(all.isEmpty ? .failure(SpeechError(.voiceUnavailable)) : .success((all, rate)))
            return
        }
        let stride = pcm.stride
        var piece = [Float](repeating: 0, count: count)
        if let data = pcm.floatChannelData?[0] {
            for i in 0..<count { piece[i] = data[i * stride] }
        } else if let data = pcm.int16ChannelData?[0] {
            for i in 0..<count { piece[i] = Float(data[i * stride]) / 32768 }
        } else if let data = pcm.int32ChannelData?[0] {
            for i in 0..<count { piece[i] = Float(data[i * stride]) / Float(Int32.max) }
        } else {
            return
        }
        lock.lock()
        samples += piece
        sampleRate = pcm.format.sampleRate
        lock.unlock()
    }

    private func finish(_ result: Result<([Float], Double), Error>) {
        lock.lock()
        guard finished == nil else { lock.unlock(); return }
        finished = result
        let waiting = continuation
        continuation = nil
        lock.unlock()
        if case .failure = result { DispatchQueue.main.async { [self] in _ = synthesizer.stopSpeaking(at: .immediate) } }
        waiting?.resume(with: result)
    }
}
