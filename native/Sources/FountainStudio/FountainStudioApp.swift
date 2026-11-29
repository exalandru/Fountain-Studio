import AppKit
import FountainAppModel
import SwiftUI

@main
struct FountainStudioApp: App {
    init() {
        FontRegistry.registerBundledFonts()
    }

    var body: some Scene {
        Window("Fountain Studio", id: "welcome") {
            WelcomeView()
                .frame(width: 520, height: 420)
                .background(Theme.bg)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

/// Step 0 placeholder, not the final Welcome mockup.
struct WelcomeView: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private func string(_ key: String) -> String {
        String(localized: String.LocalizationValue(key), bundle: FountainAppModelInfo.resourceBundle)
    }

    var body: some View {
        VStack(spacing: Theme.s3) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Fountain Studio")
                .font(Theme.fontLG(.semibold))
                .foregroundStyle(Theme.text)
            Text(String(format: string("welcome.version"), version))
                .font(Theme.fontSM())
                .foregroundStyle(Theme.muted)
            HStack(spacing: Theme.s2) {
                Button(string("welcome.newScreenplay")) {}
                    .disabled(true)
                Button(string("welcome.open")) {}
                    .disabled(true)
            }
            .help(string("welcome.arrivesWithDocuments"))
            .padding(.top, Theme.s2)
        }
        .padding(Theme.s5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
