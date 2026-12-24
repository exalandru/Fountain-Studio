import AppKit
import FountainAI
import FountainAppModel
import SwiftUI

// The ChatGPT plan's message after the first sign-in, and the privacy statement, both over the Settings window.

enum ChatGPTLinks {
    @MainActor static func openUsage() {
        if let url = URL(string: ChatGPT.usageURL) { NSWorkspace.shared.open(url) }
    }
}

/// `PRIVACY.md` or `PRIVACY.fr.md`, the repository's files, shipped inside the app: readable without a network.
enum PrivacyStatement {
    /// The statement in the interface's language: the string catalog names the file.
    static var text: String { text(file: Loc.string("ai.privacy.file")) }

    static func text(file: String) -> String {
        Bundle.module.url(forResource: file, withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    /// Headings and paragraphs or list items, one block each: all the Markdown the file uses.
    static func blocks(_ text: String) -> [(heading: Int, text: String)] {
        var out: [(Int, String)] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { out.append((0, paragraph.joined(separator: " "))) }
            paragraph = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            // The link to the other language is for the repository: it leads nowhere inside the app.
            if line.hasPrefix("[") && line.contains("](PRIVACY") {
                flush()
            } else if line.isEmpty {
                flush()
            } else if line.hasPrefix("#") {
                flush()
                out.append((line.prefix { $0 == "#" }.count, String(line.drop { $0 == "#" || $0 == " " })))
            } else {
                if line.hasPrefix("- ") { flush() }
                paragraph.append(line.hasPrefix("- ") ? "• " + line.dropFirst(2) : line)
            }
        }
        flush()
        return out
    }
}

struct ChatGPTOverlays: View {
    @Bindable var model: AssistantSettingsModel

    var body: some View {
        if model.showPrivacy {
            dimmed { privacy }
        } else if model.showWelcome {
            dimmed { welcome }
        }
    }

    private func dimmed<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            Color(hex: 0x05070a).opacity(0.55).contentShape(Rectangle()).onTapGesture {}
            content()
                .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.panel))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.line))
                .shadow(color: Theme.shadowLg.color, radius: Theme.shadowLg.radius, y: Theme.shadowLg.y)
        }
    }

    private func paragraph(_ key: String) -> some View {
        Text(Loc.string(key)).font(Theme.fontSM()).foregroundStyle(Theme.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            Text(Loc.string("ai.chatgpt.welcome.title")).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
            paragraph("ai.chatgpt.welcome.counts")
            paragraph("ai.chatgpt.welcome.limit")
            HStack(spacing: 8) {
                SheetButton(title: Loc.string("ai.chatgpt.manageUsage"), symbol: "arrow.up.right", trailingSymbol: true, kind: .ghost) { ChatGPTLinks.openUsage() }
                Spacer(minLength: 0)
                SheetButton(title: Loc.string("ai.chatgpt.welcome.gotIt"), kind: .primary) { model.dismissWelcome() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
        }
        .padding(24)
        .frame(width: 420)
    }

    private var privacy: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(PrivacyStatement.blocks(PrivacyStatement.text).enumerated()), id: \.offset) { _, block in
                        Text((try? AttributedString(markdown: block.text)) ?? AttributedString(block.text))
                            .font(block.heading == 1 ? .system(size: 17, weight: .semibold) : Theme.fontSM(block.heading > 1 ? .semibold : .regular))
                            .foregroundStyle(block.heading > 0 ? Theme.text : Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, block.heading > 1 ? 6 : 0)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            HStack {
                Spacer()
                SheetButton(title: Loc.string("ai.privacy.close"), kind: .primary) { model.showPrivacy = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(Theme.s3)
            .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
        }
        .frame(width: 560, height: 600)
    }
}
