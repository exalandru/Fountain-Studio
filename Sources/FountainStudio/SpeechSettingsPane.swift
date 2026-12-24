import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import Observation
import SwiftUI

// Settings > AI, the Speech block (mockup states `raset*`): one provider, its key or address, its model.

/// A speech model as the menus name it; the id itself for one the app does not know.
func speechModelName(_ id: String) -> String {
    let names = [
        "voxtral-mini-tts-3-1": "Voxtral 3.1", "voxtral-mini-tts-3-0": "Voxtral 3.0", "eleven_v4": "Eleven v4", "eleven_v3": "Eleven v3",
        "eleven_multilingual_v2": "Eleven Multilingual v2", "eleven_flash_v2_5": "Eleven Flash v2.5",
        "gemini-3.8-flash-tts": "Gemini 3.8 Flash TTS", "gemini-3.8-flash-lite-tts": "Gemini 3.8 Flash-Lite TTS",
    ]
    return names[id] ?? id
}

/// Every edit is stored at once, like the rest of the window. A request leaves only for a key just entered (it is
/// checked, at no cost) and for the server's model list, both asked for by the author.
@MainActor
@Observable
final class SpeechSettingsModel {
    enum KeyCheck: Equatable {
        case none, checking, accepted
        /// A server with no voice list: there is nothing that would check its key.
        case unverifiable
        case failed(SpeechError.Code, String)
    }

    private(set) var settings: SpeechSettings
    var keyDraft = "" {
        didSet {
            if keyDraft.isEmpty { keyProvider = nil } else if keyProvider == nil { keyProvider = provider }
        }
    }
    var editingKey = false
    var addressDraft: String?
    /// What is typed by hand, and the provider the field was opened for: the provider can be changed elsewhere (the
    /// reading bar) before it is stored.
    struct ModelDraft {
        let provider: SpeechProvider
        var text: String
    }
    var modelDraft: ModelDraft?
    var typingModel: Bool {
        get { modelDraft != nil }
        set { modelDraft = newValue ? ModelDraft(provider: provider, text: model) : nil }
    }
    /// The provider the typed key was entered for.
    @ObservationIgnored private var keyProvider: SpeechProvider?
    var menu: String?
    private(set) var check: KeyCheck = .none
    private(set) var models: [String] = []
    private(set) var cacheBytes = 0
    private(set) var keyRevision = 0
    private(set) var keyIsSessionOnly = false
    @ObservationIgnored private let service: SpeechService
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var listing: Task<Void, Never>?

    init(service: SpeechService = AiRuntime.speech) {
        self.service = service
        settings = service.store.load()
        cacheBytes = service.cache.size()
    }

    var provider: SpeechProvider { settings.provider }
    var model: String { settings.model(for: provider) }
    var found: (key: String, shared: Bool)? { _ = keyRevision; return service.key(settings) }

    /// A server's key is only asked for when it has one or refused the request.
    var showsKey: Bool {
        if provider == .mac { return false }
        if provider != .local || found != nil || editingKey { return true }
        if case .failed(.keyRefused, _) = check { return true }
        return false
    }

    var cacheSize: String { Loc.format("speech.settings.megabytes", Int((Double(cacheBytes) / 1_048_576).rounded(.up))) }

    var keyPage: URL? {
        let page: String? =
            switch provider {
            case .mistral: ProviderPresets.preset(.mistral).keyPage
            case .google: ProviderPresets.preset(.google).keyPage
            case .elevenlabs: "https://elevenlabs.io/app/settings/api-keys"
            case .local, .mac: nil
            }
        return page.flatMap { URL(string: $0) }
    }

    /// The reading bar's "Change key…": a server's key field must be there, and the row says why.
    func noteRefusedKey() {
        check = .failed(.keyRefused, Loc.format(SpeechError(.keyRefused).messageKey, provider.displayName))
    }

    /// The window shows again: what the reading bar changed meanwhile.
    func refresh() {
        let before = provider
        settings = service.store.load()
        if provider != before {
            // What was typed goes to the provider it was typed for, and its results leave with it.
            commitDrafts()
            forgetResults()
            models = []
        }
        cacheBytes = service.cache.size()
        keyRevision += 1
    }

    private func store(_ change: (inout SpeechSettings) -> Void) {
        var next = service.store.load()
        change(&next)
        service.store.save(next)
        settings = next
        NotificationCenter.default.post(name: .speechConfigChanged, object: nil)
    }

    func setProvider(_ provider: SpeechProvider) {
        menu = nil
        guard provider != self.provider else { return }
        commitDrafts()
        forgetResults()
        models = []
        store { $0.provider = provider }
    }

    func commitModel() {
        guard let draft = modelDraft else { return }
        setModel(draft.text, of: draft.provider)
    }

    func setModel(_ name: String, of provider: SpeechProvider) {
        typingModel = false
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != settings.model(for: provider) else { return }
        forgetResults()
        store { $0.models[provider.rawValue] = name }
    }

    func setActParentheticals(_ on: Bool) { store { $0.actParentheticals = on } }

    /// An empty address goes back to the default; one that is not http(s) is not stored.
    func commitAddress() {
        guard let typed = addressDraft?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        addressDraft = nil
        let address = typed.isEmpty ? SpeechSettings().localAddress : typed
        guard aiEndpointOrigin(address) != nil, address != settings.localAddress else { return }
        forgetResults()
        models = []
        service.forgetVoices()
        store { $0.localAddress = address }
        keyRevision += 1
    }

    /// Keeps the typed key (the field is cleared, a key is never shown back) and has the provider check it.
    func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = keyProvider ?? provider
        keyDraft = ""
        editingKey = false
        guard !key.isEmpty, target != .mac else { return }
        var next = service.store.load()
        let kept = service.store.setKey(key, for: target, settings: &next, keys: service.keys())
        keysChanged()
        // Typed for a provider since left: stored for it, and nothing is said or asked here.
        guard target == provider else { return }
        keyIsSessionOnly = !kept
        checkKey()
    }

    func removeKey() {
        var next = service.store.load()
        service.store.setKey("", for: provider, settings: &next, keys: service.keys())
        keysChanged()
    }

    private func keysChanged() {
        forgetResults()
        service.forgetVoices()
        settings = service.store.load()
        keyRevision += 1
        NotificationCenter.default.post(name: .speechConfigChanged, object: nil)
    }

    /// One page of the voice list: costs nothing.
    private func checkKey() {
        let settings = settings
        let model = self.model
        if settings.provider == .local && model.isEmpty { return }
        guard let key = service.key(settings)?.key else { return }
        check = .checking
        let client = service.client
        checking = Task { [weak self] in
            do {
                try await client.checkKey(provider: settings.provider, model: model, localAddress: settings.localAddress, key: key)
                if !Task.isCancelled { self?.check = .accepted }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                let code = (error as? SpeechError)?.code ?? .badAnswer
                // A server without a voice list answers 404 or something that is not one.
                if settings.provider == .local && (code == .textRefused || code == .badAnswer) {
                    self?.check = .unverifiable
                    return
                }
                self?.check = .failed(code, Loc.format(SpeechError(code).messageKey, settings.provider.displayName))
            }
        }
    }

    /// The models of the author's server, on demand.
    func listModels() {
        commitAddress()
        listing?.cancel()
        var profile = ConnectionProfile.preset(.local, id: "local", name: "")
        profile.baseUrl = settings.localAddress
        let key = found?.key ?? ""
        listing = Task { [weak self] in
            do {
                let list = try await AiRuntime.service.client.listModels(profile: profile, apiKey: key)
                if !Task.isCancelled { self?.models = list }
            } catch {
                guard !Task.isCancelled else { return }
                let code: SpeechError.Code = AiClient.classify(error).code == .unauthorized ? .keyRefused : .unreachable
                self?.check = .failed(code, Loc.format(SpeechError(code).messageKey, SpeechProvider.local.displayName))
            }
        }
    }

    func clearCache() {
        service.cache.clear()
        cacheBytes = service.cache.size()
    }

    private func forgetResults() {
        checking?.cancel()
        listing?.cancel()
        check = .none
    }

    private func commitDrafts() {
        commitAddress()
        saveKey()
        commitModel()
    }

    func commit() { commitDrafts() }

    func cancel() {
        checking?.cancel()
        listing?.cancel()
    }
}

/// The title band of a block of the AI pane: tinted and ruled off, so that it does not read as one more setting.
struct SettingsBlockHeader: View {
    let symbol: String
    let title: String
    let hint: String

    var body: some View {
        HStack(spacing: Theme.s2) {
            Image(systemName: symbol).font(.system(size: Theme.iconL, weight: .medium)).foregroundStyle(Theme.accent)
                .frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                Text(hint).font(Theme.fontXS()).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, Theme.s3).padding(.vertical, Theme.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(UnevenRoundedRectangle(topLeadingRadius: Theme.radiusLg, topTrailingRadius: Theme.radiusLg).fill(Theme.accentTint))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .padding(.bottom, Theme.s1)
    }
}

struct SpeechSettingsBlock: View {
    @Bindable var model: SpeechSettingsModel
    @FocusState private var focus: Field?

    private enum Field { case address, key, model }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsBlockHeader(symbol: "play", title: Loc.string("speech.settings.title"), hint: Loc.string("speech.settings.sub"))
            row("speech.settings.provider", providerHint) {
                SpeechPicker(id: "settings", provider: model.provider, open: $model.menu) { model.setProvider($0) }
            }
            if model.provider == .local { row("assistant.settings.serverAddress") { addressField } }
            if model.showsKey { row("assistant.settings.apiKey", keyHint, warn: keyFailed) { keyControl } }
            if model.provider == .mac {
                row("speech.settings.voices", Loc.string("speech.settings.voicesHint")) {
                    link("speech.settings.systemSettings", URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension")!)
                }
            } else {
                row("assistant.settings.model") { modelControl }
            }
            row("speech.settings.act", Loc.string(model.provider == .mac ? "speech.settings.actMacHint" : "speech.settings.actHint")) {
                Switch(on: model.settings.actParentheticals) { model.setActParentheticals(!model.settings.actParentheticals) }
                    .accessibilityLabel(Loc.string("speech.settings.act"))
            }
            row("speech.settings.cache", Loc.string("speech.settings.cacheHint")) {
                HStack(spacing: 8) {
                    Tag(text: model.cacheSize, mono: true)
                    SheetButton(title: Loc.string("speech.settings.clear"), disabled: model.cacheBytes == 0) { model.clearCache() }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.fieldset))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
        .onChange(of: focus) { old, _ in
            switch old {
            case .address: model.commitAddress()
            case .key: model.saveKey()
            case .model: model.commitModel()
            case nil: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in model.refresh() }
    }

    private var providerHint: String? {
        switch model.provider {
        case .mac: nil
        case .local: Loc.string("speech.settings.localOnly")
        default: Loc.format("speech.settings.sentTo", model.provider.displayName)
        }
    }

    private var keyFailed: Bool { if case .failed = model.check { return true }; return false }

    private var keyHint: String {
        if case .failed(_, let message) = model.check { return message }
        if model.check == .unverifiable { return Loc.string("speech.settings.keyUnchecked") }
        if model.keyIsSessionOnly { return Loc.string("assistant.settings.keySession") }
        return Loc.string(model.provider == .local ? "assistant.settings.keyOptional" : "assistant.settings.keychain")
    }

    private func row<Control: View>(_ title: String, _ hint: String? = nil, warn: Bool = false, @ViewBuilder _ control: () -> Control) -> some View {
        HStack(spacing: Theme.s2) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Loc.string(title)).font(Theme.fontSM()).foregroundStyle(Theme.text)
                if let hint { Text(hint).font(Theme.fontXS()).foregroundStyle(warn ? Theme.warn : Theme.faint).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: Theme.s2)
            control()
        }
        .padding(.horizontal, Theme.s3).padding(.vertical, 6)
        .frame(minHeight: 46)
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
    }

    private func boxed(_ content: some View) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
    }

    private var addressField: some View {
        boxed(
            TextField("", text: Binding(get: { model.addressDraft ?? model.settings.localAddress }, set: { model.addressDraft = $0 }))
                .textFieldStyle(.plain).font(Theme.mono(Theme.fontSMSize)).focused($focus, equals: .address)
                .onSubmit { model.commitAddress() }
                .accessibilityLabel(Loc.string("assistant.settings.serverAddress"))
                .padding(.horizontal, 10).frame(width: 280, height: Theme.hL))
    }

    @ViewBuilder private var keyControl: some View {
        let found = model.found
        HStack(spacing: 8) {
            if model.check == .checking { ProgressDot() }
            if let found, !model.editingKey {
                Tag(
                    text: Loc.string(found.shared ? "speech.settings.keyShared" : model.keyIsSessionOnly ? "assistant.settings.keyStoredSession" : "assistant.settings.keyStored"),
                    style: .live, symbol: "checkmark")
                if found.shared {
                    SheetButton(title: Loc.string("speech.settings.useAnother"), kind: .ghost) { model.editingKey = true }
                } else {
                    SheetButton(title: Loc.string("assistant.settings.changeKey"), kind: .ghost) { model.editingKey = true }
                    SheetButton(title: Loc.string("assistant.settings.removeKeyShort"), kind: .ghost) { model.removeKey() }
                }
            } else {
                if found != nil {
                    SheetButton(title: Loc.string("assistant.settings.keyCancel"), kind: .ghost) { model.keyDraft = ""; model.editingKey = false }
                } else if let page = model.keyPage {
                    link("assistant.settings.getKey", page)
                }
                SpeechKeyField(
                    placeholder: Loc.string(model.provider.keyRequired ? "assistant.settings.keyPlaceholder" : "assistant.settings.keyPlaceholderOptional"),
                    text: $model.keyDraft, width: 230, submit: { model.saveKey() }
                )
                .focused($focus, equals: .key)
            }
        }
    }

    private func link(_ title: String, _ url: URL) -> some View {
        // `ext` of the mockup: the arrow follows the words.
        Button { NSWorkspace.shared.open(url) } label: {
            HStack(spacing: 8) {
                Text(Loc.string(title)).lineLimit(1).fixedSize()
                Image(systemName: "arrow.up.right").font(.system(size: Theme.iconS - 3))
            }
            .font(Theme.fontSM()).foregroundStyle(Theme.muted).padding(.horizontal, 14).frame(height: Theme.hL)
            .contentShape(Rectangle())
        }
        .buttonStyle(.handLift).help(url.absoluteString)
    }

    @ViewBuilder private var modelControl: some View {
        let provider = model.provider
        if model.typingModel {
            boxed(
                TextField("", text: Binding(get: { model.modelDraft?.text ?? "" }, set: { model.modelDraft?.text = $0 }))
                    .textFieldStyle(.plain).font(Theme.mono(Theme.fontSMSize))
                    .focused($focus, equals: .model)
                    .onSubmit { model.commitModel() }
                    .accessibilityLabel(Loc.string("assistant.settings.model"))
                    .padding(.horizontal, 10).frame(width: 230, height: Theme.hL))
                .onAppear { focus = .model }
        } else {
            Menu {
                ForEach(choices, id: \.self) { id in Button(speechModelName(id)) { model.setModel(id, of: provider) } }
                if provider == .local {
                    Divider()
                    Button(Loc.string("speech.settings.listModels")) { model.listModels() }
                    Button(Loc.string("assistant.settings.otherModel")) { model.typingModel = true }
                }
            } label: {
                boxed(
                    HStack(spacing: 8) {
                        Text(model.model.isEmpty ? Loc.string("speech.settings.chooseModel") : speechModelName(model.model))
                            .font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Theme.muted)
                    }
                    .padding(.leading, 12).padding(.trailing, 10).frame(minWidth: 150, minHeight: Theme.hL, maxHeight: Theme.hL))
            }
            .menuStyle(.button).buttonStyle(.hand).menuIndicator(.hidden).fixedSize()
        }
    }

    private var choices: [String] {
        var seen = Set<String>()
        return (model.provider.models + [model.model] + model.models).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
