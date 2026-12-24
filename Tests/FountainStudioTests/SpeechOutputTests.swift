import AVFoundation
import CoreAudio
import Foundation
import Testing

@testable import FountainStudio

// The real loudspeaker path, at volume 0 and with silent samples: nothing is heard.

private let hasOutputDevice: Bool = {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
    return status == noErr && device != kAudioObjectUnknown
}()

@MainActor
@Suite(.serialized) struct SpeechOutputTests {
    private final class Ends { var count = 0 }

    @Test(.enabled(if: hasOutputDevice, "this machine has no audio output device"))
    func aClipPlaysToItsEndOncePausedAndResumedAndNeverAfterStop() async throws {
        let output = EngineSpeechOutput(volume: 0)
        defer { output.stop() }
        let buffer = try decodeSpeechAudio(speechWAV([Float](repeating: 0, count: 4_000), sampleRate: 16_000))
        let ends = Ends()
        try output.play(buffer) { ends.count += 1 }
        output.pause()
        try await Task.sleep(for: .milliseconds(500))
        #expect(ends.count == 0)
        try output.resume()
        for _ in 0..<300 where ends.count == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(ends.count == 1)
        try output.play(buffer) { ends.count += 1 }
        output.stop()
        try await Task.sleep(for: .milliseconds(400))
        #expect(ends.count == 1)
    }
}
