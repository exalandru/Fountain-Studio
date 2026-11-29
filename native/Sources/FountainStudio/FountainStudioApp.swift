import AppKit
import FountainAppModel
import FountainEditor
import SwiftUI

@main
struct FountainStudioApp: App {
    @NSApplicationDelegateAdaptor(DemoAppDelegate.self) private var delegate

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


/// Debug launch arguments (Step 3): `--editor-demo <file> [--demo-state k=v,k=v]` opens the editor
/// engine in a bare window; `--editor-bench <file> [keystrokes]` prints timings and exits.
@MainActor
final class DemoAppDelegate: NSObject, NSApplicationDelegate {
    private var demo: EditorDemo?

    private static func value(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let benchFile = Self.value(after: "--editor-bench")
        guard let file = Self.value(after: "--editor-demo") ?? benchFile else { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // The demo window needs the bundled Courier Prime, registered by the App's init.
        var state: [String: String] = [:]
        for pair in (Self.value(after: "--demo-state") ?? "").split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { state[kv[0]] = kv[1] }
        }
        if let benchFile {
            let count = Self.value(after: "--bench-count").flatMap { Int($0) } ?? 240
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                for w in NSApp.windows where w.title == "Fountain Studio" { w.close() }
                let report = await EditorBench.run(file: URL(fileURLWithPath: benchFile), keystrokes: count)
                print(report)
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return
        }
        do {
            let demo = try EditorDemo(file: URL(fileURLWithPath: file), state: state)
            self.demo = demo
            Task { @MainActor in
                await demo.show(state: state)
                for w in NSApp.windows where w !== demo.window && w.title == "Fountain Studio" { w.close() }
                let r = demo.screenRect
                print("DEMO_READY pid=\(ProcessInfo.processInfo.processIdentifier) rect=\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))")
                fflush(stdout)
            }
        } catch {
            FileHandle.standardError.write(Data("editor demo: cannot read \(file): \(error)\n".utf8))
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
