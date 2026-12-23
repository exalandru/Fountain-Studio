import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import Observation
import SwiftUI

/// State of the AI pane of the Settings window. There is no Save / Cancel: every edit is applied at once through
/// `AiProfileStore.apply` (profiles in UserDefaults, the key in the Keychain), the way the mockup says.
@MainActor
@Observable
final class AssistantSettingsModel {
    enum TestState: Equatable {
        case none, testing
        case connected(model: String, ms: Int)
        case failed(String)
    }

    /// The order of the provider menu (mockup).
    static let providers: [ProviderKind] = [.openai, .anthropic, .google, .mistral, .ollama, .local]

    private(set) var config: AiConfig
    /// What is typed in the key field; never shown back, cleared once stored.
    var keyDraft = ""
    var editingKey = false
    /// What is typed in the address field and not stored yet.
    var addressDraft: String?
    /// The model is being typed by hand instead of chosen in the list.
    var typingModel = false
    var advanced = false
    var providerListOpen = false
    var test: TestState = .none
    private(set) var models: [String] = []
    private(set) var keyRevision = 0
    private var testTask: Task<Void, Never>?
    private var modelsTask: Task<Void, Never>?
    private let service: AiService

    init(service: AiService = AiRuntime.service) {
        self.service = service
        config = service.profiles.load()
    }

    var profile: ConnectionProfile { config.active }
    var provider: ProviderKind { profile.provider }
    var hasKey: Bool { _ = keyRevision; return service.keys.hasKey(for: profile.id) }
    var keyIsSessionOnly: Bool { service.keys.sessionOnly(profile.id) }
    var keyRequired: Bool { ProviderPresets.preset(provider).apiKeyRequired }
    /// A server of the author's own: its address is a main setting, not an advanced one.
    var isOwnServer: Bool { provider == .local || provider == .ollama }
    /// Ollama takes no key; one carried over from an earlier profile stays visible so that it can be removed.
    var showsKey: Bool { provider != .ollama || hasKey }

    /// What the model menu offers: the current one, the preset's, then what the provider listed.
    var modelChoices: [String] {
        var seen = Set<String>()
        return ([profile.model, ProviderPresets.preset(provider).defaultModel] + models).filter { seen.insert($0).inserted }
    }

    // MARK: Editing (each call stores)

    /// Each provider keeps its own address, model and key.
    func setProvider(_ kind: ProviderKind) {
        providerListOpen = false
        guard kind != provider else { return }
        commitDrafts()
        forgetResults()
        models = []
        config.activate(kind)
        store()
    }

    /// `kind`: the provider a field was showing, which can be left before the field stores what was typed in it.
    func edit(of kind: ProviderKind? = nil, _ change: (inout ConnectionProfile) -> Void) {
        guard let i = config.profiles.firstIndex(where: { $0.provider == kind ?? provider }) else { return }
        change(&config.profiles[i])
        forgetResults()
        store()
    }

    func setModel(_ name: String, of kind: ProviderKind) {
        typingModel = false
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, name != config.profile(for: kind).model { edit(of: kind) { $0.model = name } }
    }

    /// An empty address goes back to the preset's; one that is not an http(s) address is not stored.
    func commitAddress() {
        guard let typed = addressDraft?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        addressDraft = nil
        let address = typed.isEmpty ? ProviderPresets.preset(provider).defaultBaseURL : typed
        guard aiEndpointOrigin(address) != nil, address != profile.baseUrl else { return }
        models = []
        edit { $0.baseUrl = address }
        keyRevision += 1
    }

    /// Stores the typed key in the Keychain; the field is cleared (a key is never shown back).
    func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        keyDraft = ""
        editingKey = false
        guard !key.isEmpty else { return }
        _ = service.profiles.apply(config, keyUpdates: [AiKeyUpdate(profileId: profile.id, key: key)], keys: service.keys)
        keysChanged()
    }

    func cancelKey() {
        keyDraft = ""
        editingKey = false
    }

    func removeKey() {
        _ = service.profiles.apply(config, keyUpdates: [AiKeyUpdate(profileId: profile.id, key: nil)], keys: service.keys)
        keysChanged()
    }

    private func keysChanged() {
        keyRevision += 1
        forgetResults()
        NotificationCenter.default.post(name: .aiConfigChanged, object: nil)
    }

    private func store() {
        config = service.profiles.apply(config, keys: service.keys)
        keyRevision += 1
        NotificationCenter.default.post(name: .aiConfigChanged, object: nil)
    }

    private func forgetResults() {
        testTask?.cancel()
        modelsTask?.cancel()
        test = .none
    }

    // MARK: Connection (explicit actions only; I7)

    /// The key to send to `p`: the typed one, else the stored one, which only goes to the origin it was saved for.
    private func key(for p: ConnectionProfile, typed: String) throws -> String {
        try authorizeAiProfile(
            requested: p, stored: service.profiles.load().profiles.first { $0.id == p.id }, storedKey: service.keys.key(for: p.id),
            keyOverride: typed)
    }

    func testConnection() {
        commitAddress()
        testTask?.cancel()
        test = .testing
        let p = profile
        let service = self.service
        let typed = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        testTask = Task { [weak self] in
            do {
                guard let apiKey = try self?.key(for: p, typed: typed) else { return }
                let result = try await service.client.testConnection(profile: p, apiKey: apiKey)
                if !Task.isCancelled { self?.test = .connected(model: result.model, ms: result.latencyMs) }
            } catch {
                if !Task.isCancelled, AiClient.classify(error).code != .cancelled { self?.test = .failed(AssistantController.message(for: error)) }
            }
        }
    }

    func refreshModels() {
        commitAddress()
        modelsTask?.cancel()
        let p = profile
        let service = self.service
        let typed = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        modelsTask = Task { [weak self] in
            do {
                guard let apiKey = try self?.key(for: p, typed: typed) else { return }
                let list = try await service.client.listModels(profile: p, apiKey: apiKey)
                if !Task.isCancelled { self?.models = list }
            } catch {
                if !Task.isCancelled, AiClient.classify(error).code != .cancelled { self?.test = .failed(AssistantController.message(for: error)) }
            }
        }
    }

    func cancel() {
        testTask?.cancel()
        modelsTask?.cancel()
    }

    private func commitDrafts() {
        commitAddress()
        saveKey()
        typingModel = false
    }

    /// Stores what was typed and not yet submitted when the pane is left or the window closes.
    func commit() {
        commitDrafts()
        store()
    }
}

// MARK: Opening

extension DocumentWindowController {
    /// The AI pane of the Settings window (the menu, the inspector's button and a refused analysis all come here).
    func openAssistantSettings() { SettingsWindowController.shared.show(.ai) }
}

/// Settings > AI (mockup states `raset*`): two blocks, one provider each.
struct AssistantSettingsPane: View {
    @Bindable var model: AssistantSettingsModel
    @Bindable var speech: SpeechSettingsModel
    @FocusState private var focus: Field?

    private enum Field { case address, key, model }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.s3) {
                helpers
                SpeechSettingsBlock(model: speech)
            }
            .padding(.horizontal, Theme.s4).padding(.vertical, Theme.s3)
        }
        .scrollIndicators(.never)
        .speechMenu(open: $speech.menu)
        .onChange(of: focus) { old, _ in
            // Leaving a field stores it, like Return.
            switch old {
            case .address: model.commitAddress()
            case .key: model.saveKey()
            case .model, nil: break
            }
        }
        .overlayPreferenceValue(ProviderAnchor.self) { anchor in
            if model.providerListOpen, let anchor {
                GeometryReader { proxy in providerList(under: proxy[anchor], in: proxy.size) }
            }
        }
    }

    private var helpers: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Loc.string("ai.helpers")).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text)
                Text(Loc.string("ai.helpers.sub")).font(Theme.fontXS()).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, Theme.s3).padding(.top, 14).padding(.bottom, 10)
            row(Loc.string("assistant.settings.provider")) { providerMenu }
            if model.isOwnServer { row(Loc.string("assistant.settings.serverAddress")) { addressField } }
            if model.showsKey { row(Loc.string("assistant.settings.apiKey"), keyHint) { keyControl } }
            row(Loc.string("assistant.settings.model")) { modelControl }
            row(Loc.string("assistant.settings.reasoning"), Loc.string("assistant.settings.reasoningSub")) {
                Segmented(
                    items: ReasoningChoice.allCases.map { .init(value: $0, title: Loc.string("assistant.settings.depth." + $0.rawValue)) },
                    selection: Binding(get: { model.profile.reasoning }, set: { v in model.edit { $0.reasoning = v } }))
            }
            advancedBar
            if model.advanced { advancedRows }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.fieldset))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }

    private func row<Control: View>(_ title: String, _ hint: String? = nil, @ViewBuilder _ control: () -> Control) -> some View {
        HStack(spacing: Theme.s2) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.fontSM()).foregroundStyle(Theme.text)
                if let hint { Text(hint).font(Theme.fontXS()).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: Theme.s2)
            control()
        }
        .padding(.horizontal, Theme.s3).padding(.vertical, 6)
        .frame(minHeight: 46)
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
    }

    // MARK: Controls

    private func boxed<Content: View>(_ content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
    }

    private func menu<Items: View>(_ title: String, @ViewBuilder _ items: () -> Items) -> some View {
        Menu {
            items()
        } label: {
            boxed(
                HStack(spacing: 8) {
                    Text(title).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Theme.muted)
                }
                .padding(.leading, 12).padding(.trailing, 10).frame(minWidth: 150, minHeight: Theme.hL, maxHeight: Theme.hL))
        }
        .menuStyle(.button).buttonStyle(.hand).menuIndicator(.hidden).fixedSize()
    }

    /// The closed provider control. Its list is drawn by the pane, in the app's popover style (mockup `.ra-menu`):
    /// a native menu cannot set the note on the same line as the name.
    private var providerMenu: some View {
        Button { model.providerListOpen.toggle() } label: {
            boxed(
                HStack(spacing: 8) {
                    HStack(spacing: 9) {
                        ProviderIcon(kind: model.provider)
                        Text(Loc.string("ai.provider." + model.provider.rawValue)).font(Theme.fontSM()).foregroundStyle(Theme.text)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Theme.muted)
                }
                .padding(.leading, 12).padding(.trailing, 10).frame(minWidth: 150, minHeight: Theme.hL, maxHeight: Theme.hL))
                .contentShape(Rectangle())
        }
        .buttonStyle(.hand).fixedSize()
        .anchorPreference(key: ProviderAnchor.self, value: .bounds) { $0 }
    }

    /// Below the control, its right edge on the control's; a click elsewhere or Escape closes it.
    private func providerList(under control: CGRect, in size: CGSize) -> some View {
        let width: CGFloat = 370
        return ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle()).onTapGesture { model.providerListOpen = false }
            VStack(spacing: 0) {
                ForEach(AssistantSettingsModel.providers, id: \.self) { kind in
                    ProviderListRow(kind: kind, selected: kind == model.provider) { model.setProvider(kind) }
                }
            }
            .padding(6)
            .frame(width: width)
            .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.panel.opacity(0.98)))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.line))
            .shadow(color: Theme.shadowLg.color, radius: Theme.shadowLg.radius, y: Theme.shadowLg.y)
            .offset(x: max(12, min(control.maxX - width, size.width - width - 12)), y: control.maxY + 4)
            Button("") { model.providerListOpen = false }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
    }

    private var addressField: some View {
        boxed(
            TextField("", text: Binding(get: { model.addressDraft ?? model.profile.baseUrl }, set: { model.addressDraft = $0 }))
                .textFieldStyle(.plain).font(Theme.mono(Theme.fontSMSize)).focused($focus, equals: .address)
                .onSubmit { model.commitAddress() }
                .padding(.horizontal, 10).frame(width: 280, height: Theme.hL))
    }

    private var keyHint: String {
        if model.keyIsSessionOnly { return Loc.string("assistant.settings.keySession") }
        if !model.keyRequired { return Loc.string("assistant.settings.keyOptional") }
        return Loc.string(model.hasKey ? "assistant.settings.keychain" : "assistant.settings.keychainKept")
    }

    @ViewBuilder private var keyControl: some View {
        HStack(spacing: 8) {
            if model.hasKey && !model.editingKey {
                Tag(
                    text: Loc.string(model.keyIsSessionOnly ? "assistant.settings.keyStoredSession" : "assistant.settings.keyStored"),
                    style: .live, symbol: "checkmark")
                SheetButton(title: Loc.string("assistant.settings.changeKey"), kind: .ghost) { model.editingKey = true }
                SheetButton(title: Loc.string("assistant.settings.removeKeyShort"), kind: .ghost) { model.removeKey() }
            } else {
                if model.hasKey {
                    SheetButton(title: Loc.string("assistant.settings.keyCancel"), kind: .ghost) { model.cancelKey() }
                } else if let page = ProviderPresets.preset(model.provider).keyPage, let url = URL(string: page) {
                    getKey(url)
                }
                keyField
            }
        }
    }

    private func getKey(_ url: URL) -> some View {
        Button { NSWorkspace.shared.open(url) } label: {
            HStack(spacing: 8) {
                Text(Loc.string("assistant.settings.getKey")).lineLimit(1).fixedSize()
                Image(systemName: "arrow.up.right").font(.system(size: Theme.iconS - 3))
            }
            .font(Theme.fontSM()).foregroundStyle(Theme.muted).padding(.horizontal, 14).frame(height: Theme.hL)
            .contentShape(Rectangle())
        }
        .buttonStyle(.handLift).help(url.absoluteString)
    }

    private var keyField: some View {
        boxed(
            HStack(spacing: 8) {
                Image(systemName: "key.horizontal").font(.system(size: Theme.iconS - 2)).foregroundStyle(Theme.muted)
                SecureField(
                    Loc.string(model.keyRequired ? "assistant.settings.keyPlaceholder" : "assistant.settings.keyPlaceholderOptional"),
                    text: $model.keyDraft)
                    .textFieldStyle(.plain).font(Theme.fontSM()).focused($focus, equals: .key)
                    .onSubmit { model.saveKey() }
            }
            .padding(.horizontal, 10).frame(width: 230, height: Theme.hL))
    }

    @ViewBuilder private var modelControl: some View {
        if model.typingModel {
            let kind = model.provider
            ModelNameField(initial: model.profile.model) { model.setModel($0, of: kind) }.id(kind)
        } else {
            menu(model.profile.model) {
                ForEach(model.modelChoices, id: \.self) { name in Button(name) { model.setModel(name, of: model.provider) } }
                Divider()
                Button(Loc.string("assistant.settings.listModels")) { model.refreshModels() }
                Button(Loc.string("assistant.settings.otherModel")) { model.typingModel = true }
            }
        }
    }

    // MARK: Advanced

    private var advancedBar: some View {
        HStack(spacing: Theme.s2) {
            Button { model.advanced.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 10)).rotationEffect(.degrees(model.advanced ? 90 : 0))
                    Text(Loc.string("assistant.settings.advanced")).font(Theme.fontSM())
                }
                .foregroundStyle(Theme.muted).frame(height: Theme.hL).contentShape(Rectangle())
            }
            .buttonStyle(.hand)
            Spacer(minLength: 0)
            testResult
            SheetButton(title: Loc.string("assistant.settings.test"), disabled: model.test == .testing, small: true) { model.testConnection() }
        }
        .padding(.horizontal, Theme.s3).padding(.vertical, 4)
        .frame(minHeight: 40)
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
    }

    @ViewBuilder private var advancedRows: some View {
        if !model.isOwnServer {
            row(Loc.string("assistant.settings.serverAddress"), Loc.string("assistant.settings.proxyHint")) { addressField }
        }
        let kind = model.provider
        row(Loc.string("assistant.settings.maxTokens"), Loc.string("assistant.settings.tokens")) {
            NumberField(value: model.profile.maxTokens, range: 64...200_000, width: 96) { v in model.edit(of: kind) { $0.maxTokens = v } }
                .id(kind)
        }
        row(Loc.string("assistant.settings.timeout"), Loc.string("assistant.settings.minutes")) {
            NumberField(value: model.profile.timeoutMs / 60_000, range: 1...30, width: 72) { v in model.edit(of: kind) { $0.timeoutMs = v * 60_000 } }
                .id(kind)
        }
    }

    @ViewBuilder private var testResult: some View {
        switch model.test {
        case .none: EmptyView()
        case .testing:
            HStack(spacing: 8) { ProgressDot(); Text(Loc.string("assistant.settings.testing")).font(Theme.fontXS()).foregroundStyle(Theme.muted) }
        case .connected(let name, let ms):
            Text("\(name) · \(ms) ms").font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
            Tag(text: Loc.string("assistant.settings.connected"), style: .live, symbol: "checkmark")
        case .failed(let message):
            Text(message).font(Theme.fontXS()).foregroundStyle(Theme.warn).lineLimit(2).multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true).help(message)
        }
    }
}

private struct ProviderAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

private struct ProviderListRow: View {
    let kind: ProviderKind
    let selected: Bool
    let choose: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 10) {
                ProviderIcon(kind: kind)
                Text(Loc.string("ai.provider." + kind.rawValue)).font(Theme.fontSM()).foregroundStyle(Theme.text)
                Spacer(minLength: Theme.s2)
                Text(Loc.string("ai.providerNote." + (kind == .ollama || kind == .local ? kind.rawValue : "apiKey")))
                    .font(Theme.fontXS()).foregroundStyle(Theme.faint)
            }
            .lineLimit(1)
            .padding(.horizontal, 10).frame(minHeight: 32)
            .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Theme.accentTint : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A model typed by hand: stored on Return or when the field is left.
private struct ModelNameField: View {
    let initial: String
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain).font(Theme.mono(Theme.fontSMSize)).focused($focused)
            .onSubmit { commit(text) }
            .padding(.horizontal, 10).frame(width: 230, height: Theme.hL)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
            .onAppear { text = initial; focused = true }
            .onChange(of: focused) { was, now in if was && !now { commit(text) } }
    }
}

/// A bounded whole number: applied on Return or when the field is left, so that typing is never clamped midway.
private struct NumberField: View {
    let value: Int
    let range: ClosedRange<Int>
    let width: CGFloat
    let commit: (Int) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain).font(Theme.mono(Theme.fontSMSize)).focused($focused).multilineTextAlignment(.trailing)
            .onSubmit(apply)
            .padding(.horizontal, 10).frame(width: width, height: Theme.hL)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
            .onAppear { text = String(value) }
            .onDisappear(perform: apply)
            .onChange(of: focused) { was, now in if was && !now { apply() } }
    }

    private func apply() {
        if let typed = Int(text.filter(\.isNumber)) {
            let v = min(range.upperBound, max(range.lowerBound, typed))
            text = String(v)
            if v != value { commit(v) }
        } else {
            text = String(value)
        }
    }
}
