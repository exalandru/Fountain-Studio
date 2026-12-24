import AVFoundation
import FountainAI
import Foundation

/// A clip (WAV or MP3, as a provider or a Mac voice gave it) decoded for the player.
func decodeSpeechAudio(_ data: Data, in folder: URL = FileManager.default.temporaryDirectory) throws -> AVAudioPCMBuffer {
    // AVAudioFile reads files, and picks the decoder from the extension.
    let ext = data.starts(with: Array("RIFF".utf8)) ? "wav" : "mp3"
    let file = folder.appending(path: "reading-\(UUID().uuidString).\(ext)")
    defer { try? FileManager.default.removeItem(at: file) }
    // A full disk says nothing about the clip.
    do { try data.write(to: file) } catch { throw SpeechError(.diskFull, error.localizedDescription) }
    do {
        let audio = try AVAudioFile(forReading: file)
        guard audio.length > 0, audio.length < 50_000_000,
            let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))
        else { throw SpeechError(.badAnswer) }
        try audio.read(into: buffer)
        if buffer.frameLength == 0 { throw SpeechError(.badAnswer) }
        return buffer
    } catch let error as SpeechError {
        throw error
    } catch {
        throw SpeechError(.badAnswer)
    }
}

/// What a line with no word ("…", "--") sounds like, with every provider: half a second of silence.
func silentBeat() -> Data { speechWAV([Float](repeating: 0, count: 11_025), sampleRate: 22_050) }

/// 16-bit mono WAV.
func speechWAV(_ samples: [Float], sampleRate: Double) -> Data {
    var data = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let rate = UInt32(sampleRate)
    data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + samples.count * 2))
    data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
    put(rate); put(rate * 2); put(UInt16(2)); put(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); put(UInt32(samples.count * 2))
    for sample in samples { put(Int16(max(-1, min(1, sample)) * 32767)) }
    return data
}
