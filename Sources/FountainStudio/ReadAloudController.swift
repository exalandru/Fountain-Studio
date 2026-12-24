import AVFoundation
import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import FountainEditor
import Observation

extension Notification.Name {
    /// The speech settings or a speech key changed (Settings, the reading bar).
    static let speechConfigChanged = Notification.Name("io.fountainstudio.speechConfigChanged")
}

extension SpeechProvider {
    /// The provider's name as menus and messages write it.
    var displayName: String { Loc.string("speech.provider." + rawValue) }
}

/// Reading aloud in one window: it feeds the player (`ReadAloudPlayer`) and carries out its effects. Nothing here runs
/// until the author presses Play or a voice sample (R1), and nothing changes the script (R4).
@MainActor
@Observable
final class ReadAloudController {
    /// Where a reading starts and ends.
    enum Scope: Equatable {
        case caret
        case sceneStart
        case selection
    }

    private(set) var player = ReadAloudPlayer()
    private(set) var units: [ReadingUnit] = []
    private(set) var settings = SpeechSettings()
    /// The first-use question is shown; nothing has been sent.
    var firstUse: FirstUseModel?
    var optionsOpen = false
    private(set) var voices: VoicesModel?
    /// The open provider list (which picker opened it).
    var menu: String?
    /// The voice reading the current unit, and whether the author's choice is no longer offered.
    private(set) var voiceName = ""
    private(set) var voiceMissing = false
    /// Said by the bar's tooltip when no voice speaks the script's language; empty otherwise.
    private(set) var languageNote = ""
    /// The page follows the reading until the author scrolls or moves the caret.
    private(set) var following = true

    @ObservationIgnored private weak var window: DocumentWindowController?
    @ObservationIgnored let service: () -> SpeechService
    @ObservationIgnored private var output: (any SpeechOutput)?
    @ObservationIgnored private var clips: [Int: AVAudioPCMBuffer] = [:]
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var scope: Scope = .caret
    /// Capture log: the unit just started.
    @ObservationIgnored private var heard: Int?
    /// What was selected when a selection was asked to be read.
    @ObservationIgnored private var selected = NSRange()
    @ObservationIgnored private var pendingScope: Scope?
    @ObservationIgnored private var roles: [String] = [""]
    @ObservationIgnored private var language: String?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var sampleOutput: (any SpeechOutput)?
    @ObservationIgnored private var sampleTask: Task<Void, Never>?
    @ObservationIgnored private var startedAt = ContinuousClock.now
    /// The reading in progress (or paused) in any window: a new one pauses it.
    private static weak var current: ReadAloudController?
    /// The window whose voice sample was asked last: one voice at a time.
    private static weak var sampler: ReadAloudController?

    init(window: DocumentWindowController, service: @escaping () -> SpeechService = { AiRuntime.speech }) {
        self.window = window
        self.service = service
    }

    private var editor: FountainEditorController? { window?.controller }
    var document: FountainDocument? { window?.document_ }

    var isActive: Bool { player.isActive }
    var isRunning: Bool { player.isRunning }
    var currentUnit: ReadingUnit? { units.indices.contains(player.index) ? units[player.index] : nil }
    var failure: ReadingFailure? {
        if case .failed(let failure) = player.phase { return failure }
        return nil
    }

    // MARK: - Actions (each one is the author's)

    /// The toolbar button and ⌥⌘R: start, pause or resume.
    func toggle() {
        if !isActive { start(.caret) } else if isRunning { pause() } else { resume() }
    }

    func start(_ scope: Scope) {
        guard let window, let editor else { return }
        optionsOpen = false
        menu = nil
        settings = service().store.load()
        if !settings.firstUseAnswered {
            // Nothing is listed, prepared or sent before the answer.
            if window.session.view != .script { window.session.view = .script }
            pendingScope = scope
            firstUse = FirstUseModel(service: service(), settings: settings)
            return
        }
        if window.session.view != .script { window.session.view = .script }
        self.scope = scope
        selected = editor.textView.selectedRange()
        guard let (count, at) = compute(scope, caret: editor.textView.selectedRange().location) else {
            window.session.statusMessage = Loc.string("reading.nothing")
            stop()
            return
        }
        if Self.current !== self { Self.current?.pause() }
        Self.current = self
        Self.sampler?.stopSample()
        following = true
        startedAt = .now
        installMonitors()
        logLine("start units=\(count) from=\(at + 1) provider=\(settings.provider.rawValue)")
        send(.load(count: count, at: at))
    }

    func pause() { send(.pause) }

    func resume() {
        following = true
        if Self.current !== self { Self.current?.pause() }
        Self.current = self
        Self.sampler?.stopSample()
        send(.play)
        present(scroll: true)
    }

    func stop() {
        stopSample()
        optionsOpen = false
        menu = nil
        send(.stop)
    }

    func next() { seek(1) }
    func previous() { seek(-1) }

    private func seek(_ delta: Int) {
        following = true
        send(.seek(player.index + delta))
        present(scroll: true)
    }

    func retry() {
        following = true
        send(.retry)
    }

    /// The error bar's second button. The only way the provider changes: the author presses it (R3).
    func continueWithMacVoices() {
        setProvider(.mac)
        send(.play)
    }

    /// The error bar's first button.
    func fixFailure() {
        switch failure?.fix {
        case .retry: retry()
        case .key, .settings:
            window?.openAssistantSettings()
            if failure?.fix == .key { SettingsWindowController.shared.state.speech?.noteRefusedKey() }
        case .voices: openVoices(for: currentUnit?.speaker ?? "")
        case nil: break
        }
    }

    func setProvider(_ provider: SpeechProvider) {
        menu = nil
        var next = service().store.load()
        guard next.provider != provider else { return }
        next.provider = provider
        service().store.save(next)
        NotificationCenter.default.post(name: .speechConfigChanged, object: nil)
        // The controller's own observer only exists while reading.
        settingsChanged()
        voices?.providerChanged()
    }

    func setDialogueOnly(_ value: Bool) { setOption { $0.dialogueOnly = value } }
    func setStopAtSceneEnd(_ value: Bool) { setOption { $0.stopAtSceneEnd = value } }
    func setAnnounceNames(_ value: Bool) { setOption { $0.announceNames = value } }

    func setSpeed(_ value: Double) {
        var next = service().store.load()
        next.speed = value
        service().store.save(next)
        settings = next
        output?.rate = Float(value)
    }

    private func setOption(_ change: (inout SpeechSettings) -> Void) {
        var next = service().store.load()
        change(&next)
        guard next != settings else { return }
        service().store.save(next)
        settings = next
        recompute()
    }

    /// Settings were saved somewhere: the reading in progress takes them.
    private func settingsChanged() {
        guard isActive else { settings = service().store.load(); return }
        let next = service().store.load()
        var same = next
        same.speed = settings.speed
        same.firstUseAnswered = settings.firstUseAnswered
        let changed = same != settings
        settings = next
        output?.rate = Float(next.speed)
        if changed || failure != nil { recompute() } else { present(scroll: false) }
    }

    /// New options or new voices: the units are computed again and the reading goes on from where it was.
    private func recompute() {
        guard isActive, !player.stale, let anchor = currentUnit?.range.from else { return }
        guard let (count, _) = compute(scope, caret: anchor) else { return stop() }
        send(.replace(count: count, at: ReadingSpan.start(units, caret: anchor)))
    }

    // MARK: - What is read

    /// Computes `units` for `scope`; the number of them and where to start. Nil: there is nothing to read.
    private func compute(_ scope: Scope, caret: Int) -> (count: Int, at: Int)? {
        guard let editor else { return nil }
        let screenplay = parseScreenplay(editor.text)
        let everything = readingUnits(screenplay)
        roles = readingRoles(everything).map(\.name)
        language = scriptLanguage(everything)
        let all = readingUnits(screenplay, options: ReadingOptions(dialogueOnly: settings.dialogueOnly, announceNames: settings.announceNames))
        var at = 0
        switch scope {
        case .selection:
            units = ReadingSpan.selection(all, from: selected.location, to: NSMaxRange(selected))
        case .caret, .sceneStart:
            at = ReadingSpan.start(all, caret: caret)
            if scope == .sceneStart, all.indices.contains(at) {
                let scene = all[at].scene
                at = all.firstIndex { $0.scene == scene } ?? at
            }
            units = scope == .sceneStart || settings.stopAtSceneEnd ? ReadingSpan.endOfScene(all, from: at) : all
        }
        return units.isEmpty ? nil : (units.count, at)
    }

    /// The script changed under the reading: it pauses, and Play computes the units again.
    func textChanged() {
        stopSample()
        voices?.textChanged()
        guard isActive else { return }
        send(.edited)
    }

    /// The caret moved: the author is working in the page, it no longer follows.
    func authorMoved() {
        if isActive { following = false }
    }

    func viewChanged(_ view: ShellView) {
        guard view != .script else { return }
        optionsOpen = false
        firstUse = nil
        menu = nil
        pause()
    }

    func close() {
        stop()
        closeVoices()
        firstUse = nil
        removeMonitors()
    }

    // MARK: - First use

    func dismissFirstUse() {
        firstUse = nil
        pendingScope = nil
        menu = nil
    }

    /// "Start reading": the answer is stored, then the reading asked for begins.
    func answerFirstUse() {
        guard let model = firstUse, model.canStart else { return }
        model.commit()
        firstUse = nil
        menu = nil
        NotificationCenter.default.post(name: .speechConfigChanged, object: nil)
        start(pendingScope ?? .caret)
        pendingScope = nil
    }

    // MARK: - The player

    private func send(_ event: ReadAloudPlayer.Event) {
        let effects = player.send(event)
        clips = clips.filter { player.ready.contains($0.key) }
        for effect in effects { perform(effect) }
        present(scroll: false)
        // Once the bar and the highlight show the unit.
        if let index = heard {
            heard = nil
            log("play", index: index)
        }
    }

    private func perform(_ effect: ReadAloudPlayer.Effect) {
        switch effect {
        case .cancel:
            request?.cancel()
            request = nil
        case .prepare(let index, let generation):
            // An effect before this one may have voided it (the output failed).
            guard generation == player.generation else { return }
            prepare(index, generation: generation)
        case .play(let index, let take):
            guard let buffer = clips[index] else { return send(.playbackFailed(failure(SpeechError(.badAnswer)), take: take)) }
            if output == nil {
                output = service().makeOutput()
                output?.interrupted = { [weak self] in self?.outputInterrupted() }
            }
            output?.rate = Float(settings.speed)
            do {
                try output?.play(buffer) { [weak self] in self?.send(.finished(take: take)) }
                heard = index
            } catch {
                send(.playbackFailed(failure(error), take: take))
            }
        case .pauseAudio: output?.pause()
        case .resumeAudio:
            do { try output?.resume() } catch { send(.playbackFailed(failure(error), take: player.take)) }
        case .stopAudio: output?.stop()
        case .reload:
            guard let editor else { return }
            // An edit puts the caret where it happened: start from there. A selection is not one any more.
            if scope == .selection { scope = .caret }
            guard let (count, at) = compute(scope == .sceneStart ? .caret : scope, caret: editor.textView.selectedRange().location)
            else { return stop() }
            if scope == .sceneStart { units = ReadingSpan.endOfScene(units, from: at) }
            send(.replace(count: min(count, units.count), at: at))
            send(.play)
            present(scroll: true)
        case .ended:
            logLine("ended")
        }
    }

    /// The sound device changed: the current unit starts again on the new one (or on the next Play, when paused).
    private func outputInterrupted() {
        guard isActive, failure == nil, !player.stale else { return }
        send(.seek(player.index))
    }

    private func prepare(_ index: Int, generation: Int) {
        guard units.indices.contains(index) else { return }
        let unit = units[index]
        let settings = settings
        request = Task { [weak self] in
            do {
                guard let buffer = try await self?.clip(for: unit, settings: settings) else { return }
                guard let self, self.player.generation == generation, !Task.isCancelled else { return }
                self.clips[index] = buffer.buffer
                self.send(.prepared(index, generation: generation))
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.logLine("failed unit=\(index + 1) error=\(error)")
                self.send(.failed(index, self.failure(error), generation: generation))
            }
        }
    }

    /// The audio of one unit: from the cache (R7), else the Mac or the provider.
    private func clip(for unit: ReadingUnit, settings: SpeechSettings) async throws -> DecodedClip {
        // Nothing to say: nothing to ask of anyone.
        if !unit.text.contains(where: { $0.isLetter || $0.isNumber }) { return try await decodedClip(silentBeat()) }
        let service = service()
        let provider = settings.provider
        let cast = try await cast(settings)
        // The bar names the voice as soon as it is known.
        present(scroll: false)
        let voice = cast.voices[unit.speaker.map(BibleModel.key) ?? ""] ?? ""
        if voice.isEmpty && provider != .local { throw SpeechError(.voiceUnavailable) }
        let request = SpeechRequest(
            model: provider == .mac ? "" : settings.model(for: provider), voice: voice, text: unit.text,
            cues: settings.actParentheticals ? unit.cues : [], language: language)
        let name = ReadAloudCache.name(
            provider: provider, request: request, server: provider == .local ? aiEndpointOrigin(settings.localAddress) : nil)
        return try await Self.audio(cachedAs: name, in: service.cache) {
            if provider == .mac { return try await service.renderMac(request.text, request.voice, request.cues) }
            return try await service.client.speak(
                request, provider: provider, localAddress: settings.localAddress, key: service.key(settings)?.key ?? "")
        }
    }

    /// The clip kept under `name`, else the one `fetch` gives, kept only once it has been decoded. A kept file that
    /// does not decode is deleted and asked for once. `name` nil: nothing is read from the cache or kept.
    private static func audio(cachedAs name: String?, in cache: ReadAloudCache, fetch: () async throws -> Data) async throws -> DecodedClip {
        if let name, let data = cache.clip(name) {
            do { return try await decodedClip(data) } catch let error as SpeechError where error.code == .badAnswer {
                cache.remove(name)
            }
        }
        let data = try await fetch()
        let clip = try await decodedClip(data)
        try Task.checkCancellation()
        if let name { cache.store(data, name) }
        return clip
    }

    private func cast(_ settings: SpeechSettings) async throws -> ReadingCast {
        let listed = try await service().voices(settings)
        return cast(settings, voices: listed)
    }

    private func cast(_ settings: SpeechSettings, voices listed: [SpeechVoice]) -> ReadingCast {
        let chosen = document?.chosenReadingVoices(roles, provider: settings.provider) ?? [:]
        return ReadingCast.resolve(roles: roles, voices: listed, chosen: chosen, language: language)
    }

    private func failure(_ error: any Error) -> ReadingFailure {
        speechFailure(error as? SpeechError ?? SpeechError(.badAnswer), provider: settings.provider)
    }

    // MARK: - What is shown

    /// The highlight, the caret, the voice named in the bar and, when following, the scroll position.
    private func present(scroll: Bool) {
        guard let editor else { return }
        editor.hidesCaretForReading = isRunning
        guard isActive, !player.stale, let unit = currentUnit else {
            editor.readingMark = nil
            if !isActive {
                removeMonitors()
                voiceName = ""
                voiceMissing = false
                languageNote = ""
            }
            return
        }
        let mark = ReadingMark(range: NSRange(location: unit.range.from, length: unit.range.to - unit.range.from), speech: unit.speaker != nil || unit.kind == .name)
        let moved = editor.readingMark != mark
        editor.readingMark = mark
        if following, moved || scroll {
            editor.scrollToReadingMark(animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && editor.textView.window?.isVisible == true)
        }
        if let listed = service().knownVoices(settings) {
            let role = unit.speaker.map(BibleModel.key) ?? ""
            let cast = cast(settings, voices: listed)
            let id = cast.voices[role] ?? ""
            voiceName = listed.first { $0.id == id }?.name ?? id
            voiceMissing = cast.missing[role] != nil
            languageNote = unspokenLanguage(language, voices: listed).map { Loc.format("reading.noLanguageVoice", $0) } ?? ""
        } else {
            voiceName = ""
            voiceMissing = false
            languageNote = ""
        }
    }

    /// Scrolls by hand stop the following; the next Play, Previous or Next takes it up again.
    private func installMonitors() {
        guard monitor == nil, let window else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let editor = self.editor, event.window === self.window?.window else { return }
                if event.type == .scrollWheel {
                    let scroll = editor.scrollView
                    if event.scrollingDeltaY != 0, scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) { self.userScrolled() }
                } else if [115, 116, 119, 121].contains(event.keyCode) {  // Home, Page Up, End, Page Down
                    self.userScrolled()
                }
            }
            return event
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: window.controller.scrollView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.userScrolled() }
            },
            center.addObserver(forName: .speechConfigChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.settingsChanged() }
            },
        ]
    }

    func userScrolled() { following = false }

    private func removeMonitors() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    // MARK: - Capture log

    private func log(_ what: String, index: Int) {
        guard service().log != nil, units.indices.contains(index), let editor else { return }
        let u = units[index]
        let lines = editor.readingLines.map { "\($0.lowerBound + 1)-\($0.upperBound + 1)" } ?? "none"
        let rects = editor.readingMarkRects.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width)),\(Int($0.height))" }.joined(separator: ";")
        let visible = editor.scrollView.contentView.bounds
        logLine("\(what) unit=\(index + 1)/\(units.count) speaker=\(u.speaker ?? "narrator") scene=\(u.scene ?? 0) voice=\(voiceName) lines=\(lines) highlight=\(rects) visibleY=\(Int(visible.minY))-\(Int(visible.maxY)) text=\(u.text)")
    }

    private func logLine(_ line: String) {
        guard let url = service().log else { return }
        let elapsed = startedAt.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let text = String(format: "t=%.2f ", seconds) + line + "\n"
        let old = (try? Data(contentsOf: url)) ?? Data()
        try? (old + Data(text.utf8)).write(to: url)
    }

    // MARK: - Voices sheet and samples

    /// Opens the sheet (one voice list request, the author's click). The reading waits.
    func openVoices(for role: String? = nil) {
        pause()
        optionsOpen = false
        menu = nil
        settings = service().store.load()
        guard let editor else { return }
        let model = VoicesModel(owner: self, text: editor.text, select: role)
        voices = model
        model.load()
    }

    func closeVoices() {
        guard voices != nil else { return }
        voices?.cancel()
        voices = nil
        menu = nil
        stopSample()
        recompute()
        present(scroll: false)
    }

    /// Speaks `text` with `voice`, apart from the reading. Online samples are billed, as the sheet says.
    func sample(_ text: String, role: String, voice: String, settings: SpeechSettings, done: @escaping @MainActor (ReadingFailure?) -> Void) {
        pause()
        if Self.current !== self { Self.current?.pause() }
        if Self.sampler !== self { Self.sampler?.stopSample() }
        Self.sampler = self
        stopSample()
        let service = service()
        self.settings = settings
        sampleTask = Task { [weak self] in
            do {
                let language = scriptLanguage([ReadingUnit(kind: .dialogue, text: text, range: SourceRange(from: 0, to: 0))])
                let provider = settings.provider
                let request = SpeechRequest(model: provider == .mac ? "" : settings.model(for: provider), voice: voice, text: text, language: self?.language ?? language)
                // A server's sample is not kept.
                let name = provider == .local ? nil : ReadAloudCache.name(provider: provider, request: request)
                let buffer: DecodedClip
                if !text.contains(where: { $0.isLetter || $0.isNumber }) {
                    buffer = try await decodedClip(silentBeat())
                } else {
                    buffer = try await Self.audio(cachedAs: name, in: service.cache) {
                        if provider == .mac { return try await service.renderMac(text, voice, []) }
                        return try await service.client.speak(
                            request, provider: provider, localAddress: settings.localAddress, key: service.key(settings)?.key ?? "")
                    }
                }
                guard let self, !Task.isCancelled else { return }
                if self.sampleOutput == nil { self.sampleOutput = service.makeOutput() }
                try self.sampleOutput?.play(buffer.buffer) { done(nil) }
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                done(self.failure(error))
            }
        }
    }

    func stopSample() {
        sampleTask?.cancel()
        sampleTask = nil
        sampleOutput?.stop()
    }
}

/// What the reading bar and the voices sheet say of an error, with what to do about it.
@MainActor
func speechFailure(_ error: SpeechError, provider: SpeechProvider) -> ReadingFailure {
    let fix: ReadingFailure.Fix =
        switch error.code {
        case .noKey, .keyRefused: .key
        case .noModel: .settings
        case .voiceUnavailable: .voices
        case .noCredit, .busy, .unreachable, .textRefused, .badAnswer, .noOutput, .diskFull: .retry
        }
    // A server that is off is not an internet problem.
    let hint = error.code == .unreachable && provider == .local ? "unreachableLocal" : error.code.rawValue
    return ReadingFailure(
        title: Loc.format(error.messageKey, provider.displayName), hint: Loc.string("speech.hint." + hint), detail: error.detail, fix: fix)
}

/// A decoded clip on its way back from the decoding task; nobody else holds it.
private struct DecodedClip: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

/// Decoding reads and writes a file: off the main thread.
private func decodedClip(_ data: Data) async throws -> DecodedClip {
    try await Task.detached(priority: .userInitiated) { DecodedClip(buffer: try decodeSpeechAudio(data)) }.value
}
