import FountainAI
import FountainAppModel
import Foundation
import Testing

@testable import FountainStudio

// The ChatGPT account in the AI settings: which row shows, what switching keeps, and that opening the pane asks
// nothing. The account is preloaded in memory; the sign-in flow itself is tested in FountainAITests.

/// A Keychain that can refuse to delete.
private final class Stubborn: KeyStore, @unchecked Sendable {
    private let items = MemoryKeyStore()
    var refusesDeletes = false
    func read(account: String) throws -> String? { try items.read(account: account) }
    func write(_ key: String, account: String) throws { try items.write(key, account: account) }
    func delete(account: String) throws {
        if refusesDeletes { throw CocoaError(.fileWriteNoPermission) }
        try items.delete(account: account)
    }
}

@MainActor
@Suite struct ChatGPTSettingsTests {
    private struct Rig {
        let transport = StubTransport { _, _ in .json("{}", status: 500) }
        let account = Stubborn()
        let keys = AiKeys(store: MemoryKeyStore())
        let profiles: AiProfileStore
        let service: AiService
        let suite = testSuite("io.fountainstudio.tests.chatgptui")

        init(signedIn: Bool, scopes: String = "chatgpt.tokens.use.direct") {
            profiles = AiProfileStore(defaults: UserDefaults(suiteName: suite)!)
            profiles.save(.standard)
            if signedIn {
                try? account.write(
                    "{\"clientID\":\"oaiapp_t\",\"subject\":\"s\",\"email\":\"w@example.com\",\"idToken\":\"i\",\"accessToken\":\"a\",\"refreshToken\":\"r\",\"expiresAt\":0,\"scopes\":[\"\(scopes)\"]}",
                    account: "chatgpt.session")
                try? account.write("{\"hostID\":\"urn:uuid:x\",\"clientID\":\"oaiapp_t\",\"email\":\"w@example.com\"}", account: "chatgpt.registration")
            }
            service = AiService(
                client: AiClient(transport: transport), profiles: profiles, keys: keys,
                chatGPT: ChatGPTSession(transport: transport, store: account, retryDelay: .milliseconds(1)))
        }

        func cleanup() { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    @Test func openingThePaneSendsNothingEvenWithAnExpiredToken() async {
        let rig = Rig(signedIn: true)
        defer { rig.cleanup() }
        rig.profiles.openAIAccess = .plan
        rig.profiles.planWelcomeShown = true
        rig.profiles.setPlanModels([ChatGPTModel(slug: "m1", name: "Model One")])
        let model = AssistantSettingsModel(service: rig.service)
        #expect(model.openAIRow == .plan && model.onPlan && !model.showsKey)
        #expect(model.planModel?.name == "Model One" && model.account.email == "w@example.com")
        #expect(!model.showWelcome)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.transport.requests.isEmpty)
    }

    @Test func theRowFollowsTheChoiceAndSwitchingKeepsTheKey() async {
        let rig = Rig(signedIn: false)
        defer { rig.cleanup() }
        let model = AssistantSettingsModel(service: rig.service)
        #expect(model.openAIRow == .signedOut && !model.showsKey)
        model.useAPIKey()
        #expect(model.openAIRow == .key && model.showsKey)
        model.keyDraft = "MY-KEY"
        model.saveKey()
        #expect(model.openAIRow == .key && model.hasKey)
        model.useChatGPTPlan()
        #expect(model.openAIRow == .signedOut)
        #expect(rig.keys.key(for: "openai") == "MY-KEY")
        model.useAPIKey()
        #expect(model.hasKey && rig.service.isReady)
        model.setProvider(.anthropic)
        #expect(model.openAIRow == nil && model.showsKey)
        #expect(rig.transport.requests.isEmpty)
    }

    @Test func aPlanSessionWithoutThePermissionOffersToEnableIt() {
        let rig = Rig(signedIn: true, scopes: "openid")
        defer { rig.cleanup() }
        rig.profiles.openAIAccess = .plan
        #expect(AssistantSettingsModel(service: rig.service).openAIRow == .planOff)
    }

    @Test func signingOutShowsTheSignedOutRowAndSaysWhenItWasNotConfirmed() async {
        let rig = Rig(signedIn: true)
        defer { rig.cleanup() }
        rig.keys.set("MY-KEY", for: "openai")
        rig.profiles.openAIAccess = .plan
        let model = AssistantSettingsModel(service: rig.service)
        await model.signOut()
        #expect(model.openAIRow == .signedOut && !model.sessionEnded)
        #expect(model.accountMessage != nil)
        #expect((try? rig.account.read(account: "chatgpt.session")) == nil)
        #expect(rig.keys.key(for: "openai") == "MY-KEY" && !rig.service.isReady)
    }

    @Test func aSignOutTheKeychainRefusesStaysShownWithItsReason() async {
        let rig = Rig(signedIn: true)
        defer { rig.cleanup() }
        rig.profiles.openAIAccess = .plan
        rig.account.refusesDeletes = true
        let model = AssistantSettingsModel(service: rig.service)
        await model.signOut()
        #expect(model.openAIRow == .plan && !model.signingOut)
        #expect(model.accountMessage == Loc.string("ai.chatgpt.signOutKept"))
    }

    @Test func cancellingASignInClosesItAndStoresNothing() async {
        let rig = Rig(signedIn: false)
        defer { rig.cleanup() }
        let model = AssistantSettingsModel(service: rig.service)
        let opened = AsyncStream<URL>.makeStream()
        model.openBrowser = { url in
            opened.continuation.yield(url)
            return true
        }
        model.continueWithChatGPT()
        var iterator = opened.stream.makeAsyncIterator()
        let url = await iterator.next()
        #expect(url?.absoluteString.hasPrefix("https://auth.openai.com/api/accounts/authorize?") == true)
        #expect(model.signingIn)
        model.cancelSignIn()
        #expect(!model.signingIn)
        #expect((try? rig.account.read(account: "chatgpt.session")) == nil)
        #expect(rig.transport.requests.isEmpty)
    }

    @Test func thePrivacyStatementShipsWithTheAppAndIsTheRepositoryFile() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("PRIVACY.md")
        #expect(PrivacyStatement.text == (try String(contentsOf: file, encoding: .utf8)))
        let blocks = PrivacyStatement.blocks(PrivacyStatement.text)
        #expect(blocks.first?.heading == 1 && blocks.count > 10)

        let french = PrivacyStatement.text(file: "PRIVACY.fr")
        #expect(french == (try String(contentsOf: file.deletingLastPathComponent().appendingPathComponent("PRIVACY.fr.md"), encoding: .utf8)))
        let translated = PrivacyStatement.blocks(french)
        // The same headings and as many blocks; the link to the other language is not shown.
        #expect(translated.map(\.heading) == blocks.map(\.heading))
        #expect(!(blocks + translated).contains { $0.text.contains("](PRIVACY") })
    }
}
