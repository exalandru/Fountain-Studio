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
    /// « You're using your ChatGPT plan », after the first sign-in.
    var showWelcome = false
    var showPrivacy = false
    private(set) var signingIn = false
    private(set) var signingOut = false
    /// Why the last sign-in or sign-out did not finish.
    private(set) var accountMessage: String?
    private var signInTask: Task<Void, Never>?
    /// The system browser; replaced by tests.
    var openBrowser: @Sendable (URL) async -> Bool = { url in await MainActor.run { NSWorkspace.shared.open(url) } }
    private(set) var models: [String] = []
    private(set) var keyRevision = 0
    private var testTask: Task<Void, Never>?
    private var modelsTask: Task<Void, Never>?
    private let service: AiService

    init(service: AiService = AiRuntime.service) {
        self.service = service
        config = service.profiles.load()
        if service.profiles.load().active.provider == .openai, service.usesChatGPTPlan { showWelcome = !service.profiles.planWelcomeShown }
        observer = NotificationCenter.default.addObserver(forName: .aiConfigChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.accountRevision += 1 }
        }
    }

    private var accountRevision = 0
    @ObservationIgnored nonisolated(unsafe) private var observer: NSObjectProtocol?
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    var profile: ConnectionProfile { config.active }
    var provider: ProviderKind { profile.provider }
    var hasKey: Bool { _ = keyRevision; return service.keys.hasKey(for: profile.id, at: profile.baseUrl) }
    var keyIsSessionOnly: Bool { service.keys.sessionOnly(profile.id, at: profile.baseUrl) }
    var keyRequired: Bool { ProviderPresets.preset(provider).apiKeyRequired }
    /// A server of the author's own: its address is a main setting, not an advanced one.
    var isOwnServer: Bool { provider == .local || provider == .ollama }
    /// Ollama takes no key; one carried over from an earlier profile stays visible so that it can be removed.
    var showsKey: Bool { openAIRow.map { $0 == .key } ?? (provider != .ollama || hasKey) }

    // MARK: OpenAI account (mockup states `raset`, `rasetout`)

    enum OpenAIRow: Equatable { case key, signedOut, plan, planOff }

    /// Nil for any other provider.
    var openAIRow: OpenAIRow? {
        _ = (accountRevision, keyRevision)
        guard provider == .openai else { return nil }
        guard let session = service.chatGPT else { return .key }
        switch service.openAIAccess {
        case .key: return .key
        case .none: return .signedOut
        case .plan:
            let status = session.status
            if !status.signedIn { return .signedOut }
            return status.planEnabled ? .plan : .planOff
        }
    }

    var onPlan: Bool { openAIRow == .plan || openAIRow == .planOff }
    var account: ChatGPTStatus { _ = (accountRevision, keyRevision); return service.chatGPT?.status ?? ChatGPTStatus() }
    /// The plan was chosen and its session is gone (revoked or expired): said until the author acts.
    var sessionEnded: Bool { openAIRow == .signedOut && service.openAIAccess == .plan && account.registered }

    var offersPlan: Bool { service.chatGPT != nil }

    var planModels: [ChatGPTModel] { _ = (accountRevision, keyRevision); return service.profiles.planModels }
    var planModel: ChatGPTModel? { _ = (accountRevision, keyRevision); return service.planModel }

    func setPlanModel(_ slug: String) {
        service.profiles.planModel = slug
        forgetResults()
        accountChanged()
    }

    private func accountChanged() {
        keyRevision += 1
        NotificationCenter.default.post(name: .aiConfigChanged, object: nil)
    }

    func useAPIKey() {
        cancelSignIn()
        accountMessage = nil
        service.profiles.openAIAccess = .key
        forgetResults()
        accountChanged()
    }

    /// From the key row: back to the plan when still signed in, else to the sign-in button. The key is kept.
    func useChatGPTPlan() {
        commitDrafts()
        service.profiles.openAIAccess = account.signedIn ? .plan : OpenAIAccess.none
        forgetResults()
        accountChanged()
    }

    func useAnotherAccount() {
        guard let session = service.chatGPT else { return }
        Task {
            do { try await session.forgetAccount() } catch { accountMessage = Self.accountMessage(error) }
            accountChanged()
        }
    }

    /// « Continue with ChatGPT »: the browser opens, the app waits (five minutes at most).
    func continueWithChatGPT() {
        guard let session = service.chatGPT, !signingIn else { return }
        signingIn = true
        accountMessage = nil
        let pages = CallbackPages(
            received: Loc.string("ai.chatgpt.page.received"), declined: Loc.string("ai.chatgpt.page.declined"),
            refused: Loc.string("ai.chatgpt.page.refused"))
        let open = openBrowser
        let service = self.service
        signInTask = Task { [weak self] in
            do {
                let plan = try await session.signIn(pages: pages, openBrowser: open)
                service.profiles.openAIAccess = .plan
                service.setPlanLimitReached(false)
                self?.accountChanged()
                NSApp?.activate()
                // The account's models, asked once here so that opening the settings asks nothing.
                if plan {
                    try await service.refreshPlanModels()
                    if !service.profiles.planWelcomeShown { self?.showWelcome = true }
                }
            } catch {
                if !Task.isCancelled { self?.accountMessage = Self.accountMessage(error) }
            }
            // A cancelled attempt leaves the state to whoever cancelled it (and to the attempt that may follow).
            guard !Task.isCancelled else { return }
            self?.signingIn = false
            self?.accountChanged()
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        signingIn = false
    }

    /// Done with the sign-in task (tests).
    func signInFinished() async { await signInTask?.value }

    func dismissWelcome() {
        showWelcome = false
        service.profiles.planWelcomeShown = true
    }

    func signOut() async {
        guard let session = service.chatGPT, !signingOut else { return }
        signingOut = true
        accountMessage = nil
        forgetResults()
        // Nothing more is paid by the plan, and nothing moves to a key by itself.
        let before = service.profiles.openAIAccess
        service.profiles.openAIAccess = OpenAIAccess.none
        service.setPlanLimitReached(false)
        accountChanged()
        do {
            if try await !session.signOut() { accountMessage = Loc.string("ai.chatgpt.signOutUnconfirmed") }
        } catch {
            // The tokens are still stored: the account stays shown, with Sign out.
            service.profiles.openAIAccess = before
            accountMessage = Loc.string("ai.chatgpt.signOutKept")
        }
        signingOut = false
        accountChanged()
    }

    private static func accountMessage(_ error: Error) -> String? {
        guard let failure = error as? ChatGPTError else { return AssistantController.message(for: error) }
        let key: String
        switch failure {
        case .cancelled: return nil
        case .denied: key = "denied"
        case .timedOut: key = "timedOut"
        case .identity(.expired): key = "clock"
        case .identity: key = "identity"
        case .clientRejected: key = "client"
        case .otherAccount: key = "otherAccount"
        case .network: key = "network"
        case .storage: key = "storage"
        case .listener: key = "listener"
        case .browser: key = "browser"
        default: key = "failed"
        }
        return Loc.string("ai.chatgpt.error." + key)
    }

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
        if provider == .openai { service.profiles.openAIAccess = .key }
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
        let stored = service.profiles.load().profiles.first { $0.id == p.id }
        return try authorizeAiProfile(
            requested: p, stored: stored, storedKey: service.keys.key(for: p.id, at: (stored ?? p).baseUrl), keyOverride: typed)
    }

    func testConnection() {
        commitAddress()
        testTask?.cancel()
        test = .testing
        if onPlan {
            let service = self.service
            testTask = Task { [weak self] in
                do {
                    let result = try await service.testPlan()
                    if !Task.isCancelled { self?.test = .connected(model: result.model, ms: result.latencyMs) }
                } catch {
                    if !Task.isCancelled, AiClient.classify(error).code != .cancelled { self?.test = .failed(AssistantController.message(for: error)) }
                }
            }
            return
        }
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
        if onPlan {
            let service = self.service
            modelsTask = Task { [weak self] in
                do { try await service.refreshPlanModels() } catch {
                    if !Task.isCancelled, AiClient.classify(error).code != .cancelled { self?.test = .failed(AssistantController.message(for: error)) }
                }
                self?.keyRevision += 1
            }
            return
        }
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
                // Before any sign-in or key: what is sent, to whom, where it stays (the mockup leaves this room free).
                Button(Loc.string("ai.privacy.link")) { model.showPrivacy = true }
                    .buttonStyle(.hand).font(Theme.fontXS()).foregroundStyle(Theme.muted).underline()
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
            if let account = model.openAIRow, account != .key { accountRow(account) }
            if model.showsKey { keyRow }
            row(Loc.string("assistant.settings.model")) { if model.onPlan { planModelControl } else { modelControl } }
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

    // MARK: ChatGPT account

    @ViewBuilder private func accountRow(_ state: AssistantSettingsModel.OpenAIRow) -> some View {
        let account = model.account
        HStack(spacing: Theme.s2) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Loc.string("ai.chatgpt.account")).font(Theme.fontSM()).foregroundStyle(Theme.text)
                hint(accountHint(state))
                if state != .signedOut, let email = account.email { hint(email) }
                if let message = model.accountMessage ?? (model.sessionEnded ? Loc.string("ai.error.planSignIn") : nil) {
                    Text(message).font(Theme.fontXS()).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                }
                if state == .signedOut, account.registered, !model.signingIn {
                    HStack(spacing: 4) {
                        if let email = account.email { hint(Loc.format("ai.chatgpt.lastAccount", email)) }
                        link("ai.chatgpt.otherAccount") { model.useAnotherAccount() }
                    }
                }
            }
            Spacer(minLength: Theme.s2)
            if model.signingIn {
                HStack(spacing: 8) {
                    ProgressDot()
                    SheetButton(title: Loc.string("assistant.settings.keyCancel"), kind: .ghost) { model.cancelSignIn() }
                }
            } else {
                switch state {
                case .plan:
                    Tag(text: Loc.string("ai.chatgpt.usingPlan"), style: .live, symbol: "checkmark")
                    SheetButton(title: Loc.string("ai.chatgpt.manageUsage"), symbol: "arrow.up.right", trailingSymbol: true, kind: .ghost) { ChatGPTLinks.openUsage() }
                    signOutButton
                case .planOff:
                    signOutButton
                    SheetButton(title: Loc.string("ai.chatgpt.useKey"), kind: .ghost) { model.useAPIKey() }
                    chatGPTButton
                default:
                    SheetButton(title: Loc.string("ai.chatgpt.useKey"), kind: .ghost) { model.useAPIKey() }
                    chatGPTButton
                }
            }
        }
        .padding(.horizontal, Theme.s3).padding(.vertical, 6)
        .frame(minHeight: 46)
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
    }

    private func accountHint(_ state: AssistantSettingsModel.OpenAIRow) -> String {
        if model.signingIn { return Loc.string("ai.chatgpt.waiting") }
        switch state {
        case .plan: return Loc.string("ai.chatgpt.planHint")
        case .planOff: return Loc.string("ai.chatgpt.planOffHint")
        default: return Loc.string("ai.chatgpt.signedOutHint")
        }
    }

    private var signOutButton: some View {
        SheetButton(title: Loc.string("ai.chatgpt.signOut"), kind: .ghost, disabled: model.signingOut) { Task { await model.signOut() } }
    }

    /// Text only, white (mockup `.ra-gpt`): no logo.
    private var chatGPTButton: some View {
        Button { model.continueWithChatGPT() } label: {
            Text(Loc.string("ai.chatgpt.continue")).font(Theme.fontSM(.semibold)).foregroundStyle(Color(hex: 0x0d0d0d)).lineLimit(1).fixedSize()
                .padding(.horizontal, 16).frame(height: Theme.hL)
                .background(RoundedRectangle(cornerRadius: Theme.radius).fill(.white))
                .contentShape(Rectangle())
        }
        .buttonStyle(.handLift).disabled(model.signingOut)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(Theme.fontXS()).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
    }

    private func link(_ key: String, _ action: @escaping () -> Void) -> some View {
        Button(Loc.string(key), action: action).buttonStyle(.hand).font(Theme.fontXS()).foregroundStyle(Theme.accent)
    }

    @ViewBuilder private var keyRow: some View {
        if model.openAIRow == .key, model.offersPlan {
            HStack(spacing: Theme.s2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Loc.string("assistant.settings.apiKey")).font(Theme.fontSM()).foregroundStyle(Theme.text)
                    if model.hasKey { hint(keyHint) }
                    link("ai.chatgpt.useMyPlan") { model.useChatGPTPlan() }
                }
                Spacer(minLength: Theme.s2)
                keyControl
            }
            .padding(.horizontal, Theme.s3).padding(.vertical, 6)
            .frame(minHeight: 46)
            .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
        } else {
            row(Loc.string("assistant.settings.apiKey"), keyHint) { keyControl }
        }
    }

    @ViewBuilder private var planModelControl: some View {
        menu(model.planModel?.name ?? Loc.string("assistant.settings.noModel")) {
            ForEach(model.planModels, id: \.slug) { item in Button(item.name) { model.setPlanModel(item.slug) } }
            Divider()
            Button(Loc.string("assistant.settings.listModels")) { model.refreshModels() }
        }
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
        .accessibilityLabel(Loc.string("assistant.settings.provider") + ": " + Loc.string("ai.provider." + model.provider.rawValue))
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
                .accessibilityLabel(Loc.string("assistant.settings.serverAddress"))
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
        if !model.isOwnServer && !model.onPlan {
            row(Loc.string("assistant.settings.serverAddress"), Loc.string("assistant.settings.proxyHint")) { addressField }
        }
        let kind = model.provider
        // The plan takes no output limit.
        if !model.onPlan {
            row(Loc.string("assistant.settings.maxTokens"), Loc.string("assistant.settings.tokens")) {
                NumberField(label: Loc.string("assistant.settings.maxTokens"), value: model.profile.maxTokens, range: 64...200_000, width: 96) { v in model.edit(of: kind) { $0.maxTokens = v } }
                    .id(kind)
            }
        }
        row(Loc.string("assistant.settings.timeout"), Loc.string("assistant.settings.minutes")) {
            NumberField(label: Loc.string("assistant.settings.timeout"), value: model.profile.timeoutMs / 60_000, range: 1...30, width: 72) { v in model.edit(of: kind) { $0.timeoutMs = v * 60_000 } }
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
                Text(Loc.string("ai.providerNote." + (kind == .ollama || kind == .local ? kind.rawValue : kind == .openai ? "planOrKey" : "apiKey")))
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
            .accessibilityLabel(Loc.string("assistant.settings.model"))
            .padding(.horizontal, 10).frame(width: 230, height: Theme.hL)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
            .onAppear { text = initial; focused = true }
            .onChange(of: focused) { was, now in if was && !now { commit(text) } }
    }
}

/// A bounded whole number: applied on Return or when the field is left, so that typing is never clamped midway.
private struct NumberField: View {
    let label: String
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
            .accessibilityLabel(label)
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
