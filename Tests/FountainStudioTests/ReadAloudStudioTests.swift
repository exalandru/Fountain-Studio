import AVFoundation
import FountainAI
import FountainAppModel
import FountainCore
import Foundation
import Testing

@testable import FountainStudio

// Read aloud, the app's side: the Mac voices really render (to memory, nothing is played), clips are decoded and kept,
// voices are suggested. No window, no network, no Keychain, no preferences.

struct ReadAloudStudioTests {
    static let hasMacVoice = !MacVoices.voices().isEmpty

    @Test(.enabled(if: hasMacVoice, "this machine has no Mac voice")) func aMacVoiceRendersAClip() async throws {
        let voices = MacVoices.voices()
        let voice = voices.first { $0.language?.hasPrefix("en") == true } ?? voices[0]
        let data = try await MacVoices.render("The light is counting.", voice: voice.id)
        let buffer = try decodeSpeechAudio(data)
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        #expect(duration > 0.2)
        let samples = try #require(buffer.floatChannelData?[0])
        #expect((0..<Int(buffer.frameLength)).contains { abs(samples[$0]) > 0.01 })
    }

    @Test(.enabled(if: hasMacVoice, "this machine has no Mac voice")) func cancellingAMacRenderEndsIt() async {
        let voice = MacVoices.voices()[0].id
        let task = Task { try await MacVoices.render(String(repeating: "A long line. ", count: 200), voice: voice) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func aLineWithNothingToSayIsABeatAndAnUnknownVoiceIsSaid() async throws {
        await #expect(throws: SpeechError(.voiceUnavailable)) { _ = try await MacVoices.render("Hi.", voice: "no.such.voice") }
        if let voice = MacVoices.voices().first {
            let buffer = try decodeSpeechAudio(try await MacVoices.render("…", voice: voice.id))
            #expect(buffer.frameLength > 0)
        }
    }

    @Test func cuesShiftTheDelivery() {
        #expect(MacVoices.delivery([]) == MacVoices.Delivery())
        #expect(MacVoices.delivery([.whisper]).volume < 1)
        #expect(MacVoices.delivery([.sad, .slow]).speed < MacVoices.delivery([.sad]).speed)
        #expect(MacVoices.delivery([.pause]).leadingSilence > 0)
    }

    @Test func aClipIsDecodedAndAnythingElseIsRefused() throws {
        let buffer = try decodeSpeechAudio(speechWAV([Float](repeating: 0.5, count: 2_400), sampleRate: 24_000))
        #expect(buffer.frameLength == 2_400)
        #expect(buffer.format.sampleRate == 24_000)
        #expect(throws: SpeechError(.badAnswer)) { _ = try decodeSpeechAudio(Data("not audio".utf8)) }
    }

    /// Minor 11: a clip that cannot be written is not a bad clip.
    @Test func aFullDiskIsNotTakenForBadAudio() {
        let nowhere = FileManager.default.temporaryDirectory.appending(path: "fs-no-such-\(UUID().uuidString)/folder")
        do {
            _ = try decodeSpeechAudio(speechWAV([0, 0], sampleRate: 8_000), in: nowhere)
            Issue.record("nothing was thrown")
        } catch { #expect((error as? SpeechError)?.code == .diskFull) }
    }

    /// Minor 13: two servers whose addresses have the same letters and digits do not share clips.
    @Test func theCacheNameHoldsTheServersOriginInTheHash() {
        let request = SpeechRequest(model: "m", voice: "v", text: "Hi.")
        let one = ReadAloudCache.name(provider: .local, request: request, server: "http://10.1.11.1:8080")
        let two = ReadAloudCache.name(provider: .local, request: request, server: "http://10.11.1.1:8080")
        #expect(one != two && one.count == 64 && two.count == 64)
    }

    /// Minor 6.
    @Test @MainActor func eachErrorSaysWhatCanBeDone() {
        #expect(speechFailure(SpeechError(.unreachable), provider: .local).hint == Loc.string("speech.hint.unreachableLocal"))
        #expect(speechFailure(SpeechError(.unreachable), provider: .mistral).hint == Loc.string("speech.hint.unreachable"))
        #expect(speechFailure(SpeechError(.voiceUnavailable), provider: .mistral).fix == .voices)
        #expect(speechFailure(SpeechError(.noOutput), provider: .mistral).title == Loc.string("speech.error.noOutput"))
    }

    // MARK: Cache

    private func cache(limit: Int = 1_000) -> ReadAloudCache {
        ReadAloudCache(folder: FileManager.default.temporaryDirectory.appending(path: "fs-readaloud-\(UUID().uuidString)"), limit: limit)
    }

    @Test func theNameChangesWithEachFieldAndWithNothingElse() {
        let base = SpeechRequest(model: "m", voice: "v", text: "Hello.", cues: [.sad], language: "en")
        let name = ReadAloudCache.name(provider: .mistral, request: base)
        #expect(name.count == 64)
        #expect(name == ReadAloudCache.name(provider: .mistral, request: base))
        var changed: [String] = [ReadAloudCache.name(provider: .google, request: base)]
        for change: (inout SpeechRequest) -> Void in [
            { $0.model = "m2" }, { $0.voice = "v2" }, { $0.text = "Hello" }, { $0.cues = [] }, { $0.language = nil },
            // Field borders cannot be confused.
            { $0.model = "mv"; $0.voice = "" },
        ] {
            var r = base
            change(&r)
            changed.append(ReadAloudCache.name(provider: .mistral, request: r))
        }
        #expect(Set(changed + [name]).count == changed.count + 1)
    }

    @Test func theOldestUsedClipGoesFirst() throws {
        let cache = cache(limit: 250)
        defer { try? FileManager.default.removeItem(at: cache.folder) }
        let clip = Data(repeating: 1, count: 100)
        cache.store(clip, "a")
        cache.store(clip, "b")
        for (name, age) in [("a", -200.0), ("b", -100.0)] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: age)], ofItemAtPath: cache.folder.appending(path: name).path)
        }
        #expect(cache.clip("a") == clip)  // now the newest
        cache.store(clip, "c")
        #expect(cache.clip("b") == nil)
        #expect(cache.clip("a") != nil && cache.clip("c") != nil)
        #expect(cache.size() == 200)
        cache.store(Data(count: 300), "too-big")
        #expect(cache.clip("too-big") == nil)
        cache.clear()
        #expect(cache.size() == 0)
    }

    @Test func theCacheHoldsTheAudioAndNoKey() async throws {
        let cache = cache()
        defer { try? FileManager.default.removeItem(at: cache.folder) }
        let audio = speechWAV([0, 0.1], sampleRate: 8_000)
        let stub = StubTransport { _, _ in .init(chunks: [audio]) }
        let request = SpeechRequest(model: "eleven_v4", voice: "v", text: "Hi.")
        let data = try await SpeechClient(transport: stub).speak(request, provider: .elevenlabs, localAddress: "", key: "SECRET-KEY")
        cache.store(data, ReadAloudCache.name(provider: .elevenlabs, request: request))
        let files = try FileManager.default.contentsOfDirectory(atPath: cache.folder.path)
        #expect(files.count == 1)
        #expect(try Data(contentsOf: cache.folder.appending(path: files[0])) == audio)
        #expect(ReadAloudCache.standard().folder.path.hasSuffix("/ReadAloud"))
    }

    // MARK: Voices

    @Test func voicesAreSuggestedTheSameWayEachTime() {
        let voices = [("b", "fr_fr"), ("a", "fr-FR"), ("c", "en_us")].map { SpeechVoice(id: $0.0, name: $0.0, language: $0.1) }
        let first = suggestedVoices(for: ["", "MARA", "JONAS"], voices: voices, language: "fr")
        #expect(first == ["": "a", "MARA": "b", "JONAS": "a"])
        #expect(suggestedVoices(for: ["", "MARA", "JONAS"], voices: voices.reversed(), language: "fr") == first)
        // A choice is kept and counts as used; no voice of the language = all of them.
        #expect(suggestedVoices(for: ["", "MARA"], voices: voices, chosen: ["MARA": "a"], language: "fr") == ["": "b", "MARA": "a"])
        #expect(suggestedVoices(for: [""], voices: voices, language: "de") == ["": "a"])
        #expect(suggestedVoices(for: [""], voices: [], language: nil).isEmpty)
    }

    @Test func theScriptsLanguageIsTold() {
        let units = readingUnits(parseScreenplay("INT. MAISON - JOUR\n\nElle attend devant la fenêtre depuis ce matin, sans dire un mot.\n"))
        #expect(scriptLanguage(units) == "fr")
        #expect(scriptLanguage([]) == nil)
    }

    @Test func everySpeechErrorHasItsMessage() {
        for code in SpeechError.Code.allCases {
            let key = SpeechError(code).messageKey
            #expect(Loc.string(key) != key, "\(key)")
        }
    }
}
