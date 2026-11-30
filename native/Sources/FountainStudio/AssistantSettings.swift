import FountainAI
import FountainAppModel
import FountainCore
import Observation
import SwiftUI

/// State of the Assistant settings sheet. There is no Save / Cancel: every edit is applied at once through
/// `AiProfileStore.apply` (profiles in UserDefaults, the key in the Keychain), the way the mockup says.
@MainActor
@Observable
final class AssistantSettingsModel {
    enum TestState: Equatable {
        case none, testing
        case connected(model: String, ms: Int)
        case failed(String)
    }

    private(set) var config: AiConfig
    var selectedID: String
    /// What is typed in the key field; never shown back, cleared once stored.
    var keyDraft = ""
    var editingKey = false
    var test: TestState = .none
    private(set) var models: [String] = []
    private(set) var keyRevision = 0
    private var testTask: Task<Void, Never>?
    private let service: AiService

    init(service: AiService = AiRuntime.service) {
        self.service = service
        let loaded = service.profiles.load()
        config = loaded
        selectedID = loaded.activeProfileId
    }

    var profile: ConnectionProfile {
        get { config.profiles.first { $0.id == selectedID } ?? config.active }
        set {
            guard let i = config.profiles.firstIndex(where: { $0.id == selectedID }) else { return }
            config.profiles[i] = newValue
        }
    }

    var hasKey: Bool { _ = keyRevision; return service.keys.hasKey(for: selectedID) }
    var keyIsSessionOnly: Bool { service.keys.sessionOnly(selectedID) }
    var keyRequired: Bool { ProviderPresets.preset(profile.provider).apiKeyRequired }

    // MARK: Editing (each call stores)

    func select(_ id: String) {
        selectedID = id
        config.activeProfileId = id
        keyDraft = ""
        editingKey = false
        test = .none
        models = []
        store()
    }

    func edit(_ change: (inout ConnectionProfile) -> Void) {
        var p = profile
        change(&p)
        profile = p
        test = .none
        store()
    }

    func setProvider(_ kind: ProviderKind) {
        edit { p in
            let old = ProviderPresets.preset(p.provider)
            p.provider = kind
            let preset = ProviderPresets.preset(kind)
            // A preset's own endpoint and model follow the provider; a value the author typed stays.
            if p.baseUrl == old.defaultBaseURL { p.baseUrl = preset.defaultBaseURL }
            if p.model == old.defaultModel { p.model = preset.defaultModel }
        }
        models = []
    }

    func setEndpoint(_ text: String) {
        edit { $0.baseUrl = text }
        // An endpoint that does not parse is put back by the sanitiser: show what was kept.
        profile = config.profiles.first { $0.id == selectedID } ?? profile
    }

    func addProfile() {
        guard config.profiles.count < 10 else { return }
        var n = config.profiles.count + 1
        while config.profiles.contains(where: { $0.id == "profile-\(n)" }) { n += 1 }
        let new = ConnectionProfile.preset(.ollama, id: "profile-\(n)", name: Loc.format("assistant.settings.newName", n))
        config.profiles.append(new)
        select(new.id)
    }

    func deleteSelected() {
        guard config.profiles.count > 1 else { return }
        config.profiles.removeAll { $0.id == selectedID }
        selectedID = config.profiles[0].id
        config.activeProfileId = selectedID
        store()
        keyRevision += 1
    }

    /// Stores the typed key in the Keychain; the field is cleared (a key is never shown back).
    func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { editingKey = false; return }
        _ = service.profiles.apply(config, keyUpdates: [AiKeyUpdate(profileId: selectedID, key: key)], keys: service.keys)
        keyDraft = ""
        editingKey = false
        keyRevision += 1
        test = .none
        NotificationCenter.default.post(name: .aiConfigChanged, object: nil)
    }

    func removeKey() {
        _ = service.profiles.apply(config, keyUpdates: [AiKeyUpdate(profileId: selectedID, key: nil)], keys: service.keys)
        keyRevision += 1
        NotificationCenter.default.post(name: .aiConfigChanged, object: nil)
    }

    private func store() {
        config = service.profiles.apply(config, keys: service.keys)
        if !config.profiles.contains(where: { $0.id == selectedID }) { selectedID = config.activeProfileId }
        keyRevision += 1
        NotificationCenter.default.post(name: .aiConfigChanged, object: nil)
    }

    // MARK: Connection (explicit button only; I7)

    func testConnection() {
        testTask?.cancel()
        test = .testing
        let p = profile
        let service = self.service
        let typed = editingKey ? keyDraft : ""
        testTask = Task { [weak self] in
            do {
                let key = try authorizeAiProfile(requested: p, stored: service.profiles.load().profiles.first { $0.id == p.id }, storedKey: service.keys.key(for: p.id), keyOverride: typed)
                let result = try await service.client.testConnection(profile: p, apiKey: key)
                self?.test = .connected(model: result.model, ms: result.latencyMs)
            } catch {
                if AiClient.classify(error).code != .cancelled { self?.test = .failed(AssistantController.message(for: error)) }
            }
        }
    }

    func refreshModels() {
        let p = profile
        let service = self.service
        Task { [weak self] in
            let key = service.keys.key(for: p.id) ?? ""
            if let list = try? await service.client.listModels(profile: p, apiKey: key) { self?.models = list }
        }
    }

    func cancel() { testTask?.cancel() }

    /// Stores what was typed in the fields that apply on Return (the endpoint, the model) when the sheet closes.
    func commit() { store() }
}

// MARK: The sheet

extension DocumentWindowController {
    func openAssistantSettings() {
        guard let window, !session.assistantSettingsOpen else { return }
        assistantSettings = AssistantSettingsModel()
        session.assistantSettingsOpen = true
        session.paletteOpen = false
        session.displayOptionsOpen = false
        window.makeFirstResponder(window.contentView)
    }

    func closeAssistantSettings() {
        guard session.assistantSettingsOpen else { return }
        assistantSettings?.commit()
        assistantSettings?.cancel()
        session.assistantSettingsOpen = false
        assistantSettings = nil
        if session.view == .script { window?.makeFirstResponder(controller.textView) }
    }
}

struct AssistantSettingsSheet: View {
    let model: AssistantSettingsModel
    let actions: DocumentWindowController

    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 5 / 255, green: 7 / 255, blue: 10 / 255).opacity(0.55)
                .contentShape(Rectangle())
                .onTapGesture { actions.closeAssistantSettings() }
            VStack(spacing: 0) {
                header
                HStack(spacing: 0) {
                    profiles.frame(width: 200)
                    ScrollView {
                        VStack(spacing: Theme.s2) {
                            connection
                            reasoning
                            limits
                        }
                        .padding(Theme.s3)
                    }
                    .scrollIndicators(.never)
                    .background(Theme.bg)
                }
            }
            .frame(width: 760, height: 620)
            .background(Theme.bg)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusXl))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusXl).strokeBorder(Theme.line, lineWidth: 1))
            .shadow(Theme.shadowLg)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, Theme.toolbarH + 8)
        }
        .onExitCommand { actions.closeAssistantSettings() }
    }

    // MARK: Header and profiles

    private var header: some View {
        HStack(spacing: Theme.s2) {
            Text(Loc.string("assistant.settings.title")).font(Theme.fontLG(.semibold)).foregroundStyle(Theme.text)
            Tag(text: Loc.string("assistant.settings.stored"), symbol: "key")
            Spacer()
            IconButton(symbol: "xmark", help: Loc.string("assistant.close"), bare: true) { actions.closeAssistantSettings() }
        }
        .padding(.horizontal, Theme.s4).frame(height: 56)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private var profiles: some View {
        VStack(alignment: .leading, spacing: 0) {
            SmallCaps(text: Loc.string("assistant.settings.profiles")).padding(.horizontal, Theme.s3).padding(.top, Theme.s3).padding(.bottom, 8)
            ForEach(Array(model.config.profiles.enumerated()), id: \.element.id) { index, p in
                Button { model.select(p.id) } label: {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 2).fill(Theme.avatarColours[index % Theme.avatarColours.count]).frame(width: 3, height: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.name).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                            Text(Loc.string("ai.provider." + p.provider.rawValue) + " · " + p.model).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).frame(height: 48)
                    .background(RoundedRectangle(cornerRadius: Theme.radius).fill(p.id == model.selectedID ? Theme.raised : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                SheetButton(title: Loc.string("assistant.settings.newProfile"), symbol: "plus", kind: .ghost) { model.addProfile() }
                Spacer(minLength: 0)
                if model.config.profiles.count > 1 {
                    IconButton(symbol: "trash", help: Loc.string("assistant.settings.deleteProfile"), bare: true) { model.deleteSelected() }
                }
            }
            .padding(Theme.s2)
        }
        .background(Theme.panel)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1) }
    }

    // MARK: Groups

    private func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SmallCaps(text: title).padding(.bottom, 10)
            content()
        }
        .padding(Theme.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }

    private func row<Control: View>(_ title: String, _ sub: String? = nil, @ViewBuilder _ control: () -> Control) -> some View {
        HStack(spacing: Theme.s2) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.fontSM(.medium)).foregroundStyle(Theme.text)
                if let sub { Text(sub).font(Theme.fontXS()).foregroundStyle(Theme.faint) }
            }
            Spacer(minLength: Theme.s2)
            control()
        }
        .frame(minHeight: 44)
    }

    private func field(_ text: Binding<String>, width: CGFloat, mono: Bool = false, prompt: String = "", onCommit: @escaping () -> Void = {}) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain).font(mono ? Theme.mono(12.5) : Theme.fontSM())
            .padding(.horizontal, 10).frame(width: width, height: Theme.hL)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
            .onSubmit(onCommit)
    }

    // MARK: Connection

    private var connection: some View {
        group(Loc.string("assistant.settings.connection")) {
            row(Loc.string("assistant.settings.provider")) {
                Menu {
                    ForEach(ProviderKind.allCases, id: \.self) { k in Button(Loc.string("ai.provider." + k.rawValue)) { model.setProvider(k) } }
                } label: {
                    HStack(spacing: 6) {
                        Text(Loc.string("ai.provider." + model.profile.provider.rawValue)).foregroundStyle(Theme.text)
                        Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Theme.faint)
                    }
                    .font(Theme.fontSM()).padding(.horizontal, 12).frame(height: Theme.hL)
                    .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            row(Loc.string("assistant.settings.endpoint"), Loc.string("assistant.settings.endpointSub")) {
                field(Binding(get: { model.profile.baseUrl }, set: { model.profile.baseUrl = $0 }), width: 280, mono: true,
                      onCommit: { model.setEndpoint(model.profile.baseUrl) })
            }
            row(Loc.string("assistant.settings.apiKey"), keySub) { keyControl }
            row(Loc.string("assistant.settings.model")) {
                HStack(spacing: 6) {
                    field(Binding(get: { model.profile.model }, set: { model.profile.model = $0 }), width: 200, mono: true,
                          onCommit: { model.edit { _ in } })
                    if !model.models.isEmpty {
                        Menu {
                            ForEach(model.models, id: \.self) { m in Button(m) { model.edit { $0.model = m } } }
                        } label: { Image(systemName: "chevron.down").font(.system(size: 10)).frame(width: Theme.hL, height: Theme.hL) }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    }
                    IconButton(symbol: "arrow.clockwise", help: Loc.string("assistant.settings.refreshModels")) { model.refreshModels() }
                }
            }
            HStack(spacing: 10) {
                testResult
                Spacer(minLength: 0)
                SheetButton(title: Loc.string("assistant.settings.test"), disabled: model.test == .testing) { model.testConnection() }
            }
            .padding(.top, 6)
        }
    }

    private var keySub: String {
        if !model.keyRequired { return Loc.string("assistant.settings.keyOptional") }
        return Loc.string(model.keyIsSessionOnly ? "assistant.settings.keySession" : "assistant.settings.keychain")
    }

    @ViewBuilder private var keyControl: some View {
        if model.editingKey || !model.hasKey {
            HStack(spacing: 6) {
                SecureField(Loc.string("assistant.settings.keyPlaceholder"), text: Binding(get: { model.keyDraft }, set: { model.keyDraft = $0; model.editingKey = true }))
                    .textFieldStyle(.plain).font(Theme.mono(12.5))
                    .padding(.horizontal, 10).frame(width: 220, height: Theme.hL)
                    .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
                    .onSubmit { model.saveKey() }
                SheetButton(title: Loc.string("assistant.settings.saveKey"), kind: .primary, disabled: model.keyDraft.isEmpty) { model.saveKey() }
            }
        } else {
            HStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "key").font(.system(size: 11)).foregroundStyle(Theme.faint)
                    Text(Loc.string("assistant.settings.keyConfigured")).font(Theme.mono(12.5)).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 10).frame(width: 220, height: Theme.hL, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
                SheetButton(title: Loc.string("assistant.settings.changeKey"), kind: .ghost) { model.editingKey = true }
                IconButton(symbol: "trash", help: Loc.string("assistant.settings.removeKey"), bare: true) { model.removeKey() }
            }
        }
    }

    @ViewBuilder private var testResult: some View {
        switch model.test {
        case .none: EmptyView()
        case .testing:
            HStack(spacing: 8) { ProgressDot(); Text(Loc.string("assistant.settings.testing")).font(Theme.fontXS()).foregroundStyle(Theme.muted) }
        case .connected(let name, let ms):
            Tag(text: Loc.string("assistant.settings.connected"), style: .live, symbol: "checkmark")
            Text("\(name) · \(ms) ms").font(Theme.fontXS()).foregroundStyle(Theme.faint)
        case .failed(let message):
            Text(message).font(Theme.fontXS()).foregroundStyle(Theme.warn).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Reasoning and limits

    private var reasoning: some View {
        group(Loc.string("assistant.settings.reasoning")) {
            row(Loc.string("assistant.settings.think"), Loc.string("assistant.settings.thinkSub")) {
                Switch(on: model.profile.reasoningEnabled) { model.edit { $0.reasoningEnabled.toggle() } }
            }
            row(Loc.string("assistant.settings.depth")) {
                Segmented(
                    items: ReasoningEffort.allCases.map { .init(value: $0, title: Loc.string("assistant.settings.depth." + $0.rawValue)) },
                    selection: Binding(get: { model.profile.reasoningEffort }, set: { v in model.edit { $0.reasoningEffort = v } }))
                    .opacity(model.profile.reasoningEnabled ? 1 : 0.4).allowsHitTesting(model.profile.reasoningEnabled)
            }
        }
    }

    private var limits: some View {
        group(Loc.string("assistant.settings.limits")) {
            row(Loc.string("assistant.settings.timeout"), Loc.string("assistant.settings.minutes")) {
                field(
                    Binding(get: { String(model.profile.timeoutMs / 60_000) }, set: { text in
                        if let v = Int(text.filter(\.isNumber)) { model.edit { $0.timeoutMs = min(30, max(1, v)) * 60_000 } }
                    }), width: 72, mono: true)
            }
            row(Loc.string("assistant.settings.maxTokens"), Loc.string("assistant.settings.tokens")) {
                field(
                    Binding(get: { String(model.profile.maxTokens) }, set: { text in
                        if let v = Int(text.filter(\.isNumber)) { model.edit { $0.maxTokens = min(200_000, max(64, v)) } }
                    }), width: 96, mono: true)
            }
        }
    }
}
