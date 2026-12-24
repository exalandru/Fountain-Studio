import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import Foundation
import SwiftUI
import Testing

@testable import FountainStudio

// What the independent review of read aloud and the AI settings found, on the app's side: one witness each. Silent
// output, stub transport, memory keys.

@MainActor
extension ReadAloudControllerTests {
    private func files(_ rig: Rig) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: rig.speech.cache.folder, includingPropertiesForKeys: nil)) ?? []
    }

    /// M1: an answer that is not audio is never kept.
    @Test func aBadAnswerIsNotCachedAndRetryAsksAgain() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        let good = rig.speech.client
        let bad = StubTransport { plan, _ in
            plan.url.contains("/voices")
                ? .json("{\"data\":[{\"slug\":\"a\",\"name\":\"Ann\",\"languages\":[\"en_us\"]}]}")
                : .json("{\"audio_data\":\"\(Data("<html>loading</html>".utf8).base64EncodedString())\"}")
        }
        rig.speech.client = SpeechClient(transport: bad)
        rig.reading.toggle()
        await Self.until { rig.reading.failure != nil }
        #expect(rig.reading.failure != nil && files(rig).isEmpty)
        rig.speech.client = good
        rig.reading.retry()
        await Self.until { rig.output.holds }
        #expect(rig.reading.failure == nil && rig.output.holds)
    }

    /// M1: a damaged file in the cache is deleted and asked for once again.
    @Test func aDamagedClipIsAskedForOnceAgain() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        rig.reading.toggle()
        await Self.settle(rig)
        rig.reading.stop()
        let sent = rig.spoken.count
        #expect(!files(rig).isEmpty)
        for file in files(rig) { try Data("damaged".utf8).write(to: file) }
        rig.reading.toggle()
        await Self.until { rig.output.holds || rig.reading.failure != nil }
        await Self.settle(rig)
        #expect(rig.reading.failure == nil && rig.output.holds)
        #expect(rig.spoken.count == sent * 2)
        #expect(files(rig).allSatisfy { (try? Data(contentsOf: $0).starts(with: Array("RIFF".utf8))) == true })
    }

    /// M2: Revert to Saved and a change on disk replace the text without the editor's edit path.
    @Test func aReloadOfTheTextPausesTheReading() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        rig.reading.toggle()
        await Self.settle(rig)
        let sent = rig.spoken.count
        try rig.doc.read(from: Data("INT. ATTIC - DAY\n\nDust.\n".utf8), ofType: FountainDocument.fountainType)
        #expect(rig.reading.player.stale && !rig.reading.isRunning && !rig.output.holds)
        #expect(rig.doc.controller.readingMark == nil)
        await Self.settle(rig)
        #expect(rig.spoken.count == sent)
        rig.reading.resume()
        #expect(rig.reading.currentUnit?.text == "INT. ATTIC - DAY")
    }

    /// M5: what is being typed belongs to the provider the field was opened for.
    @Test func aModelBeingTypedStaysWithItsProvider() async throws {
        let rig = try await Self.rig(.local)
        defer { rig.finish() }
        let model = SpeechSettingsModel(service: rig.speech)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: SpeechSettingsBlock(model: model).frame(width: 720))
        window.contentView = host
        defer { window.close() }
        func pump() async {
            for _ in 0..<10 {
                host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        await pump()
        model.typingModel = true
        await pump()
        let field = try #require(fields(host).first { $0.isEditable && !($0 is NSSecureTextField) && $0.stringValue.isEmpty })
        window.makeFirstResponder(field)
        await pump()
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("kokoro", replacementRange: NSRange(location: NSNotFound, length: 0))
        await pump()
        model.setProvider(.mistral)
        await pump()
        #expect(rig.speech.store.load().models == ["local": "kokoro"])
    }

    /// M5, the key: the reading bar changes the provider while a key is typed in Settings.
    @Test func aKeyBeingTypedStaysWithItsProvider() async throws {
        let rig = try await Self.rig(key: false)
        defer { rig.finish() }
        let model = SpeechSettingsModel(service: rig.speech)
        model.keyDraft = "TEST-MISTRAL-KEY"
        var next = rig.speech.store.load()
        next.provider = .elevenlabs
        rig.speech.store.save(next)
        model.refresh()
        model.commit()
        #expect(rig.keys.speechKey(for: "elevenlabs") == nil)
        #expect(rig.keys.speechKey(for: "mistral") == "TEST-MISTRAL-KEY")
        await Self.settle(rig)
        #expect(!rig.stub.requests.contains { $0.plan.url.contains("elevenlabs") })
    }

    /// Minors 8 and 10: an output that fails is said as such, and no further line is asked for.
    @Test func anOutputThatFailsIsSaidAndNothingMoreIsAsked() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        rig.output.failsToPlay = true
        rig.reading.toggle()
        await Self.until { rig.reading.failure != nil }
        await Self.settle(rig)
        #expect(rig.spoken.count == 1)
        #expect(rig.reading.failure?.title == Loc.format("speech.error.noOutput", "Mistral"))
        rig.output.failsToPlay = false
        rig.reading.retry()
        await Self.until { rig.output.holds }
        rig.reading.pause()
        rig.output.failsToResume = true
        rig.reading.resume()
        #expect(rig.reading.failure != nil && !rig.reading.isRunning)
    }

    /// Minor 12.
    @Test func aSampleInAnotherWindowPausesTheReading() async throws {
        let first = try await Self.rig()
        defer { first.finish() }
        first.reading.toggle()
        await Self.until { first.output.holds }
        let second = try await Self.rig()
        defer { second.finish() }
        second.reading.sample("Hello.", role: "", voice: "a", settings: second.speech.store.load()) { _ in }
        #expect(first.reading.isActive && !first.reading.isRunning)
        await Self.until { second.output.holds }
        first.reading.resume()
        #expect(!second.output.holds)
    }

    /// Minor 14: a line with no word is a silence, with every provider.
    @Test func aLineWithNothingToSayIsNotSent() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        rig.doc.controller.load(text: "INT. A - DAY\n\nMARA\n...\n\nMARA\n--\n")
        rig.reading.toggle()
        await Self.readToTheEnd(rig)
        #expect(rig.output.played == 3 && rig.spoken.count == 1)
    }

    /// Minors 2 and 4: an empty list is asked for again, and a language no voice speaks is said.
    @Test func anEmptyVoiceListIsNotKeptAndAMissingLanguageIsSaid() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        let empty = StubTransport { _, _ in .json("{\"data\":[]}") }
        rig.speech.client = SpeechClient(transport: empty)
        let settings = rig.speech.store.load()
        #expect(try await rig.speech.voices(settings).isEmpty)
        #expect(rig.speech.knownVoices(settings) == nil)
        rig.wc.perform(.readingVoices)
        let model = try #require(rig.reading.voices)
        await Self.until { !model.loading }
        #expect(model.note == Loc.format("reading.voices.none", "Mistral"))
        #expect(empty.requests.count == 2)
        rig.reading.closeVoices()
        rig.speech.client = SpeechClient(transport: StubTransport { _, _ in .json("{\"data\":[{\"slug\":\"d\",\"languages\":[\"de_de\"]}]}") })
        rig.wc.perform(.readingVoices)
        let german = try #require(rig.reading.voices)
        await Self.until { !german.loading }
        let language = try #require(Locale(identifier: Loc.string("interface.language")).localizedString(forLanguageCode: "en"))
        #expect(german.note == Loc.format("reading.noLanguageVoice", language))
    }

    /// Minor 7: a local server without a voice list cannot check a key; it is not said to refuse a line.
    @Test func aKeyThatCannotBeCheckedIsSaidAsSuch() async throws {
        let rig = try await Self.rig(.local, key: false)
        defer { rig.finish() }
        var settings = rig.speech.store.load()
        settings.models["local"] = "kokoro"
        rig.speech.store.save(settings)
        rig.speech.client = SpeechClient(transport: StubTransport { _, _ in .json("{}", status: 404) })
        let model = SpeechSettingsModel(service: rig.speech)
        model.keyDraft = "TEST-LOCAL"
        model.saveKey()
        await Self.until { model.check != .checking }
        #expect(model.check == .unverifiable)
    }
}
