import AVFoundation
import FountainAI

/// Where a decoded clip goes. The seam that keeps the tests silent.
@MainActor
protocol SpeechOutput: AnyObject {
    var rate: Float { get set }
    /// The sound device changed (headphones unplugged...): what was playing is lost and will not call `done`.
    var interrupted: (@MainActor () -> Void)? { get set }
    /// Plays `buffer`, replacing what was playing; `done` is called when it has been heard to its end, never after
    /// `stop` or another `play`.
    func play(_ buffer: AVAudioPCMBuffer, done: @escaping @MainActor () -> Void) throws
    func pause()
    func resume() throws
    func stop()
}

/// The loudspeaker: player -> time-pitch (speed without a new request) -> mixer.
@MainActor
final class EngineSpeechOutput: SpeechOutput {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var format: AVAudioFormat?
    private var ticket = 0
    var interrupted: (@MainActor () -> Void)?
    private var deviceChanges: Task<Void, Never>?

    /// `volume` 0 is used by captures only: the real engine runs, nothing is heard.
    init(volume: Float = 1) {
        engine.attach(player)
        engine.attach(pitch)
        engine.mainMixerNode.outputVolume = volume
        // The engine stops itself when its device changes; without this the reading would wait for ever.
        let changes = NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange, object: engine).map { _ in () }
        deviceChanges = Task { [weak self] in
            for await _ in changes {
                guard let self else { return }
                self.deviceChanged()
            }
        }
    }

    deinit { deviceChanges?.cancel() }

    private func deviceChanged() {
        ticket += 1
        format = nil
        interrupted?()
    }

    var rate: Float {
        get { pitch.rate }
        set { pitch.rate = newValue }
    }

    func play(_ buffer: AVAudioPCMBuffer, done: @escaping @MainActor () -> Void) throws {
        ticket += 1
        let mine = ticket
        player.stop()
        do {
            if format != buffer.format {
                engine.stop()
                format = nil
                try engine.connectNode(player, to: pitch, format: buffer.format)
                try engine.connectNode(pitch, to: engine.mainMixerNode, format: buffer.format)
                format = buffer.format
            }
            if !engine.isRunning { try engine.start() }
        } catch {
            throw SpeechError(.noOutput, error.localizedDescription)
        }
        player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                // `stop` also calls this: only the clip still current counts.
                if let self, self.ticket == mine { done() }
            }
        }
        do { try player.playAudio() } catch { throw SpeechError(.noOutput, error.localizedDescription) }
    }

    func pause() { player.pause() }

    func resume() throws {
        do {
            if !engine.isRunning { try engine.start() }
            try player.playAudio()
        } catch {
            throw SpeechError(.noOutput, error.localizedDescription)
        }
    }

    func stop() {
        ticket += 1
        player.stop()
        engine.stop()
    }
}
