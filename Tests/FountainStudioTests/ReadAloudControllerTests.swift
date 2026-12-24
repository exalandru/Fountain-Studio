import AVFoundation
import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import Foundation
import Testing

@testable import FountainEditor
@testable import FountainStudio

/// Reading aloud through the real document and window controller. Nothing is heard (a silent output), nothing leaves
/// the process (a stub transport, a memory key store, throw-away defaults and cache).
@MainActor
@Suite(.serialized) struct ReadAloudControllerTests {
    /// The loudspeaker's stand-in: a clip is "heard" when the test says so.
    final class SilentOutput: SpeechOutput {
        var rate: Float = 1
        var interrupted: (@MainActor () -> Void)?
        var played = 0
        var paused = false
        var stopped = 0
        var failsToPlay = false
        var failsToResume = false
        private var done: (@MainActor () -> Void)?
        var holds: Bool { done != nil }
        func play(_ buffer: AVAudioPCMBuffer, done: @escaping @MainActor () -> Void) throws {
            if failsToPlay { throw SpeechError(.noOutput) }
            played += 1
            paused = false
            self.done = done
        }
        func pause() { paused = true }
        func resume() throws {
            if failsToResume { throw SpeechError(.noOutput) }
            paused = false
        }
        func stop() { stopped += 1; done = nil }
        func finish() {
            let d = done
            done = nil
            d?()
        }
    }

    final class Flags: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 200
        var status: Int {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); value = newValue; lock.unlock() }
        }
    }

    struct Rig {
        var doc: FountainDocument
        var wc: DocumentWindowController
        var url: URL
        var dir: URL
        var speech: SpeechService
        var stub: StubTransport
        var output: SilentOutput
        var keys: AiKeys
        var flags: Flags
        @MainActor var reading: ReadAloudController { wc.readAloud }
        var spoken: [RequestPlan] { stub.requests.filter { $0.command == "speech.speak" }.map(\.plan) }

        @MainActor func finish() {
            wc.readAloud.close()
            doc.updateChangeCount(.changeCleared)
            wc.window?.close()
            doc.close()
            try? FileManager.default.removeItem(at: speech.cache.folder)
        }
    }

    static let script = """
        INT. CAFE - DAY

        Rain on the window. Julie waits.

        JULIE
        (whispering)
        Hi.

        MARC
        You came.

        EXT. STREET - NIGHT

        Marc runs.

        MARC
        Run.

        JULIE
        No.

        """

    static func rig(_ provider: SpeechProvider = .mistral, answered: Bool = true, key: Bool = true, member: Bool = false) async throws -> Rig {
        let dir = try DocumentTests.scratch()
        let (doc, url) = try await DocumentBibleTests.make(dir, member: member)
        doc.controller.load(text: script)
        doc.makeWindowControllers()
        let wc = try #require(doc.shellWindowController)
        let flags = Flags()
        let clip = speechWAV([Float](repeating: 0, count: 800), sampleRate: 8_000)
        let stub = StubTransport { plan, _ in
            if plan.url.contains("/voices") {
                return .json("{\"data\":[{\"slug\":\"a\",\"name\":\"Ann\",\"languages\":[\"en_us\"]},{\"slug\":\"b\",\"name\":\"Ben\",\"languages\":[\"en_us\"]},{\"slug\":\"c\",\"name\":\"Cat\",\"languages\":[\"en_us\"]}]}")
            }
            if flags.status != 200 { return .init(status: flags.status, chunks: [Data("{}".utf8)]) }
            return .json("{\"audio_data\":\"\(clip.base64EncodedString())\"}")
        }
        let suite = testSuite("io.fountainstudio.tests.readaloud")
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let store = SpeechSettingsStore(defaults: defaults)
        var settings = SpeechSettings()
        settings.provider = provider
        settings.firstUseAnswered = answered
        store.save(settings)
        let speech = SpeechService(
            client: SpeechClient(transport: stub, retryDelay: .milliseconds(1)), store: store,
            cache: ReadAloudCache(folder: dir.appendingPathComponent("cache")))
        let keys = AiKeys(store: MemoryKeyStore())
        if key { keys.setSpeechKey("TEST-KEY-NOT-REAL", for: "mistral") }
        let output = SilentOutput()
        speech.keys = { keys }
        speech.helpers = { AiConfig(activeProfileId: "", profiles: []) }
        speech.makeOutput = { output }
        speech.macVoices = { [SpeechVoice(id: "mac.one", name: "One", language: "en-US")] }
        speech.renderMac = { _, _, _ in clip }
        AiRuntime.replaceSpeech(with: speech)
        return Rig(doc: doc, wc: wc, url: url, dir: dir, speech: speech, stub: stub, output: output, keys: keys, flags: flags)
    }

    static func until(_ what: @MainActor () -> Bool) async {
        for _ in 0..<300 { if what() { return }; try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Lets every request that is going to be made be made.
    static func settle(_ rig: Rig) async {
        var last = -1
        while last != rig.stub.requests.count || rig.reading.player.inFlight != nil {
            last = rig.stub.requests.count
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    static func readToTheEnd(_ rig: Rig) async {
        for _ in 0..<60 {
            await until { rig.output.holds || !rig.reading.isActive }
            if !rig.reading.isActive { return }
            rig.output.finish()
        }
    }

    @Test func theFirstPlayAsksAndSendsNothingBeforeTheAnswer() async throws {
        let rig = try await Self.rig(answered: false)
        defer { rig.finish() }
        rig.wc.perform(.readAloud)
        await Self.settle(rig)
        #expect(rig.reading.firstUse != nil && !rig.reading.isActive && rig.stub.requests.isEmpty)
        #expect(rig.reading.firstUse?.canStart == true && rig.reading.firstUse?.found?.shared == false)
        rig.reading.dismissFirstUse()
        #expect(rig.speech.store.load().firstUseAnswered == false)
        rig.wc.perform(.readAloud)
        rig.reading.answerFirstUse()
        #expect(rig.speech.store.load().firstUseAnswered && rig.speech.store.load().provider == .mistral)
        await Self.until { rig.output.holds }
        #expect(rig.reading.isRunning && !rig.spoken.isEmpty)
        // Asked once.
        rig.reading.stop()
        rig.reading.toggle()
        #expect(rig.reading.firstUse == nil && rig.reading.isActive)
    }

    @Test func withoutAKeyTheQuestionNeedsOneOrTheMacVoices() async throws {
        let rig = try await Self.rig(answered: false, key: false)
        defer { rig.finish() }
        rig.reading.toggle()
        let model = try #require(rig.reading.firstUse)
        #expect(!model.canStart)
        model.keyDraft = "TEST-KEY-TYPED"
        #expect(model.canStart)
        model.keyDraft = ""
        model.natural = false
        rig.reading.answerFirstUse()
        await Self.until { rig.output.holds }
        #expect(rig.speech.store.load().provider == .mac && rig.stub.requests.isEmpty)
    }

    @Test func atMostThreeAheadAndNothingAfterPauseStopOrClose() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        rig.reading.toggle()
        await Self.settle(rig)
        #expect(rig.reading.units.count > 5)
        #expect(rig.spoken.count == 4)  // the one heard and three ahead
        rig.output.finish()
        await Self.settle(rig)
        #expect(rig.spoken.count == 5)
        rig.reading.pause()
        #expect(rig.output.paused)
        rig.output.finish()
        await Self.settle(rig)
        #expect(rig.spoken.count == 5 && rig.reading.player.index == 1)
        rig.reading.stop()
        await Self.settle(rig)
        #expect(rig.spoken.count == 5 && !rig.reading.isActive && !rig.output.holds)
        #expect(rig.doc.controller.readingMark == nil)
        // The window closing stops a reading too.
        rig.reading.toggle()
        await Self.until { rig.output.holds }
        rig.wc.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        #expect(!rig.reading.isActive && !rig.output.holds)
    }

    @Test func aChangeOfSoundDeviceRestartsTheUnitInsteadOfWaitingForEver() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        rig.reading.toggle()
        await Self.settle(rig)
        rig.output.finish()
        await Self.settle(rig)
        let played = rig.output.played
        let sent = rig.spoken.count
        rig.output.interrupted?()
        await Self.settle(rig)
        // The same unit again, from the clip already held.
        #expect(rig.output.played == played + 1 && rig.output.holds)
        #expect(rig.reading.player.index == 1 && rig.reading.isRunning && rig.spoken.count == sent)
        // While paused: nothing sounds until Play, which starts the unit again.
        rig.reading.pause()
        rig.output.interrupted?()
        await Self.settle(rig)
        #expect(!rig.reading.isRunning && rig.output.played == played + 1)
        rig.reading.toggle()
        await Self.until { rig.output.holds }
        #expect(rig.output.played == played + 2 && rig.reading.player.index == 1)
    }

    @Test func aWholeReadingLeavesTheScriptItsUndoStackAndItsEditedStateAlone() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        let c = rig.doc.controller
        let bytes = c.encodedBytes()
        let attributes = NSAttributedString(attributedString: c.textStorage)
        let undo = c.undoManager.canUndo
        let onDisk = try Data(contentsOf: rig.url)
        var lit: [ReadingMark] = []
        rig.reading.toggle()
        for _ in 0..<60 {
            await Self.until { rig.output.holds || !rig.reading.isActive }
            if !rig.reading.isActive { break }
            if let mark = c.readingMark { lit.append(mark) }
            rig.output.finish()
        }
        #expect(!rig.reading.isActive)
        #expect(lit.count == readingUnits(parseScreenplay(c.text)).count)
        #expect(lit == lit.sorted { $0.range.location < $1.range.location })
        #expect(c.encodedBytes() == bytes)
        #expect(NSAttributedString(attributedString: c.textStorage).isEqual(to: attributes))
        #expect(c.undoManager.canUndo == undo && !rig.doc.isDocumentEdited)
        #expect(try Data(contentsOf: rig.url) == onDisk)
        #expect(c.readingMark == nil && !c.hidesCaretForReading)
    }

    @Test func theSpeechIsLitAsABlock() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        let c = rig.doc.controller
        let dialogue = try #require(readingUnits(parseScreenplay(c.text)).first { $0.speaker != nil })
        c.setSelection(NSRange(location: dialogue.range.from, length: 0))
        rig.reading.toggle()
        let lines = try #require(c.readingLines)
        #expect(c.lex.lines[lines.lowerBound].kind == .character)
        #expect(c.readingMark?.speech == true)
    }

    @Test func anEditPausesAndPlayReadsTheNewTextFromTheCaret() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        let c = rig.doc.controller
        rig.reading.toggle()
        await Self.until { rig.output.holds }
        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
        c.type("\nA brand new action line.\n")
        #expect(rig.reading.isActive && !rig.reading.isRunning && rig.reading.player.stale && !rig.output.holds)
        #expect(c.readingMark == nil)
        rig.reading.resume()
        #expect(rig.reading.isRunning)
        #expect(rig.reading.currentUnit?.text == "A brand new action line.")
    }

    @Test func aRefusedKeyPausesAndTheReaderNeverSwitchesByItself() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        rig.flags.status = 401
        rig.reading.toggle()
        await Self.until { rig.reading.failure != nil }
        #expect(rig.reading.failure?.fix == .key)
        #expect(rig.reading.failure?.title.contains("Mistral") == true)
        await Self.settle(rig)
        #expect(rig.speech.store.load().provider == .mistral && !rig.output.holds)
        rig.flags.status = 200
        rig.reading.retry()
        await Self.until { rig.output.holds }
        #expect(rig.reading.failure == nil && rig.reading.isRunning)
        // Continue with Mac voices: the author's choice.
        rig.flags.status = 503
        rig.reading.next()
        rig.reading.next()
        rig.reading.next()
        rig.reading.next()
        rig.reading.next()
        await Self.until { rig.reading.failure != nil }
        #expect(rig.reading.failure?.fix == .retry)
        rig.reading.continueWithMacVoices()
        await Self.until { rig.output.holds }
        #expect(rig.speech.store.load().provider == .mac && rig.reading.isRunning)
    }

    @Test func theSelectionAndTheSceneBoundTheReading() async throws {
        let rig = try await Self.rig(.mac)
        defer { rig.finish() }
        let c = rig.doc.controller
        let units = readingUnits(parseScreenplay(c.text))
        let dialogue = try #require(units.first { $0.speaker != nil })
        c.setSelection(NSRange(location: dialogue.range.from, length: 3))
        rig.wc.perform(.readSelection)
        #expect(rig.reading.units == [dialogue])
        await Self.readToTheEnd(rig)
        #expect(rig.output.played == 1 && !rig.reading.isActive)
        c.setSelection(NSRange(location: dialogue.range.from, length: 0))
        rig.wc.perform(.readScene)
        #expect(Set(rig.reading.units.map(\.scene)) == [dialogue.scene])
        #expect(rig.reading.currentUnit?.kind == .heading)
        rig.reading.stop()
        rig.reading.setStopAtSceneEnd(true)
        rig.wc.perform(.readAloud)
        #expect(rig.reading.units.last?.scene == dialogue.scene)
        rig.reading.setDialogueOnly(true)
        #expect(rig.reading.units.allSatisfy { $0.speaker != nil } && rig.reading.isRunning)
    }

    @Test func aChosenVoiceIsKeptOnTheSheetInOneUndoStepElseWithTheScript() async throws {
        let rig = try await Self.rig(member: true)
        defer { rig.finish() }
        let units = readingUnits(parseScreenplay(rig.doc.controller.text))
        let roles = readingRoles(units).map(\.name)
        let name = try #require(roles.dropFirst().first)
        let project = try #require(rig.doc.projectSession)
        // Suggestions are computed, never written.
        rig.reading.toggle()
        await Self.until { rig.output.holds }
        rig.reading.stop()
        #expect(rig.doc.companions.project.readingVoices.isEmpty && !project.undoManager.canUndo)

        rig.doc.createBibleEntry(kind: .character, name: name)
        project.undoManager.removeAllActions()
        #expect(rig.doc.setReadingVoice("c", role: name, provider: .mistral))
        #expect(rig.doc.readingSheet(for: name)?.readingVoices["mistral"] == "c")
        #expect(rig.doc.companions.project.readingVoices.isEmpty)
        #expect(rig.doc.chosenReadingVoice(name, provider: .mistral) == "c" && rig.doc.chosenReadingVoice(name, provider: .google) == nil)
        project.undoManager.undo()
        #expect(rig.doc.chosenReadingVoice(name, provider: .mistral) == nil && !project.undoManager.canUndo)

        #expect(rig.doc.setReadingVoice("b", role: "", provider: .mistral))
        #expect(rig.doc.companions.project.readingVoices[""]?["mistral"] == "b")
        #expect(rig.doc.setReadingVoice("gone", role: name, provider: .mistral))
        let cast = ReadingCast.resolve(
            roles: roles, voices: [SpeechVoice(id: "a", name: "Ann"), SpeechVoice(id: "b", name: "Ben")],
            chosen: rig.doc.chosenReadingVoices(roles, provider: .mistral), language: nil)
        #expect(cast.missing[name] == "gone" && cast.voices[name] != "gone" && cast.voices[""] == "b")
        #expect(rig.doc.chosenReadingVoice(name, provider: .mistral) == "gone")  // not erased
        rig.doc.forgetReadingVoices(roles, provider: .mistral)
        #expect(rig.doc.chosenReadingVoices(roles, provider: .mistral).isEmpty)
    }

    @Test func theVoicesSheetListsOnceAndSamplesARealLine() async throws {
        let rig = try await Self.rig()
        defer { rig.finish() }
        rig.wc.perform(.readingVoices)
        let model = try #require(rig.reading.voices)
        await Self.until { !model.voices.isEmpty }
        #expect(rig.stub.requests.map(\.command) == ["speech.voices"])
        let role = try #require(model.roles.dropFirst().first)
        model.selected = role.name
        model.choose(model.voices[2])
        #expect(rig.doc.companions.project.readingVoices[role.name]?["mistral"] == "c")
        model.sample(role: role.name, voice: "c")
        await Self.until { rig.output.holds }
        let line = try #require(sampleLine(readingUnits(parseScreenplay(rig.doc.controller.text)), role: role.name))
        #expect(rig.spoken.count == 1 && rig.spoken[0].body?.contains(compactJSON(.string(line))) == true)
        rig.output.finish()
        #expect(model.sampling == nil)
        rig.reading.closeVoices()
        rig.wc.perform(.readingVoices)
        #expect(rig.stub.requests.filter { $0.command == "speech.voices" }.count == 1)
        model.suggestAgain()
        #expect(rig.doc.companions.project.readingVoices[role.name] == nil)
    }

    @Test func theSettingsSpeechBlockStoresAtOnce() async throws {
        let rig = try await Self.rig(key: false)
        defer { rig.finish() }
        let helpers = AiConfig(activeProfileId: "mistral", profiles: [ConnectionProfile.preset(.mistral, id: "mistral", name: "Mistral")])
        rig.speech.helpers = { helpers }
        rig.keys.set("TEST-HELPERS", for: "mistral")
        let model = SpeechSettingsModel(service: rig.speech)
        #expect(model.found?.shared == true && model.showsKey)
        model.editingKey = true
        model.keyDraft = "TEST-OWN"
        model.saveKey()
        #expect(rig.keys.speechKey(for: "mistral") == "TEST-OWN" && model.found?.shared == false && model.keyDraft.isEmpty)
        await Self.until { model.check == .accepted }
        #expect(model.check == .accepted && rig.stub.requests.map(\.command) == ["speech.testKey"])
        model.removeKey()
        #expect(model.found?.shared == true)
        model.setProvider(.elevenlabs)
        #expect(rig.speech.store.load().provider == .elevenlabs && model.found == nil && model.keyPage != nil)
        model.setModel("eleven_v3", of: .elevenlabs)
        model.setActParentheticals(false)
        #expect(rig.speech.store.load().model(for: .elevenlabs) == "eleven_v3" && !rig.speech.store.load().actParentheticals)
        model.setProvider(.local)
        #expect(!model.showsKey && model.model.isEmpty)
        model.noteRefusedKey()
        #expect(model.showsKey)
        model.addressDraft = "not an address"
        model.commitAddress()
        #expect(model.settings.localAddress == "http://localhost:8080")
        model.addressDraft = "http://studio.local:9000"
        model.commitAddress()
        #expect(rig.speech.store.load().localAddress == "http://studio.local:9000")
        model.setProvider(.mac)
        #expect(!model.showsKey)
        rig.speech.cache.store(Data(count: 10), "x")
        model.refresh()
        #expect(model.cacheBytes == 10)
        model.clearCache()
        #expect(model.cacheBytes == 0 && rig.speech.cache.size() == 0)
        #expect(rig.stub.requests.count == 1)
    }

    @Test func thePlaybackMenuAndItsShortcutsAreFree() throws {
        _ = NSApplication.shared
        var seen: [String: String] = [:]
        let menu = MainMenu.build()
        func walk(_ m: NSMenu) {
            for item in m.items {
                if !item.keyEquivalent.isEmpty {
                    let key = "\(item.keyEquivalentModifierMask.rawValue) \(item.keyEquivalent)"
                    #expect(seen[key] == nil, "\(item.title) and \(seen[key] ?? "") share a shortcut")
                    seen[key] = item.title
                    #expect(item.keyEquivalent != " ")
                }
                if let sub = item.submenu { walk(sub) }
            }
        }
        walk(menu)
        let playback = try #require(menu.items.first { $0.submenu?.title == Loc.string("menu.playback") }?.submenu)
        #expect(playback.items.filter { !$0.isSeparatorItem }.count == 7)
    }
}
