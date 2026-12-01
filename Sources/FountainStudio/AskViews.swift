import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import SwiftUI

/// "Ask the universe" in the Context tab (plan step 7, mockup state `ask`): the field at the bottom (`.cx-askbar`), the answer
/// card above "In this scene" (`.cx-ans`). Typing only edits the draft; ↩ or the key button is the one thing that sends (I7).

/// `.cx-askbar`: the field, then "Runs only on ↩" and the provider tag.
struct AskBar: View {
    let ask: AskController
    let assistant: AssistantController
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var ask = ask
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").font(.system(size: Theme.iconS - 1)).foregroundStyle(Theme.accent)
                TextField("", text: $ask.draft, prompt: Text(Loc.string("context.ask.placeholder")).foregroundStyle(Theme.faint))
                    .textFieldStyle(.plain).font(Theme.fontSM()).foregroundStyle(Theme.text)
                    .focused($focused)
                    .disabled(ask.running)
                    .onSubmit { ask.start() }
                    .accessibilityLabel(Loc.string("context.ask.placeholder"))
                Button { ask.start() } label: {
                    Text("↩").font(Theme.mono(11)).foregroundStyle(Theme.faint)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.panel))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.lineSoft))
                }
                .buttonStyle(.hand)
                .disabled(ask.running || ask.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(Loc.string("context.ask.send"))
            }
            .padding(.horizontal, 10)
            .frame(height: Theme.hL)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(focused ? Theme.accentLine : Theme.line, lineWidth: 1))
            .opacity(ask.running ? 0.6 : 1)
            HStack(spacing: 8) {
                Text(Loc.string("context.ask.runsOn")).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
                Spacer(minLength: 0)
                Tag(
                    text: assistant.isConfigured ? assistant.providerTag : Loc.string("assistant.setup"),
                    style: assistant.isConfigured ? .acc : .warn, symbol: "sparkles", truncates: true)
            }
        }
        .padding(.horizontal, Theme.s3).padding(.top, 12).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// `.cx-ans`: the question, each claim with its citation blocks, what was dropped, "not found in the canon", the provider tag
/// and Run again. While a request runs, the question, a progress line and Stop.
struct AnswerCard: View {
    let ask: AskController
    let actions: DocumentWindowController
    let currentPath: String?

    var body: some View {
        if ask.running {
            card {
                question(ask.runningQuestion, dismissible: false)
                SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { _ in
                    HStack(spacing: 8) {
                        ProgressDot()
                        Text(Loc.string("context.ask.running") + " · \(Int(Date().timeIntervalSince(ask.startedAt ?? Date()))) s")
                            .font(Theme.fontXS()).foregroundStyle(Theme.muted)
                        Spacer(minLength: 0)
                        SheetButton(title: Loc.string("assistant.stop"), symbol: "stop.fill", kind: .ghost, small: true) { ask.cancel() }
                    }
                }
            }
        } else if let entry = ask.current {
            card {
                question(entry.question, dismissible: true)
                switch entry.outcome {
                case .answer(let answer):
                    ForEach(Array(answer.claims.enumerated()), id: \.offset) { _, claim in claimView(claim) }
                    if answer.dropped > 0 { dropped(answer.dropped) }
                    if answer.notFound { notFound }
                case .failure(let message):
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle").font(.system(size: Theme.iconS - 1)).foregroundStyle(Theme.warn).padding(.top, 2)
                        Text(message).font(Theme.fontSM()).foregroundStyle(Theme.muted).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                footer(entry)
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Column(spacing: 12) { content() }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.fieldset))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }

    private func question(_ text: String, dismissible: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            if dismissible {
                Button { ask.dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: Theme.iconS - 2)).foregroundStyle(Theme.faint)
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.hand)
                .padding(.top, -4).padding(.trailing, -4)
                .help(Loc.string("context.ask.dismiss"))
            }
        }
    }

    private func claimView(_ claim: VerifiedClaim) -> some View {
        Column(spacing: 6) {
            Text(claim.text).font(Theme.fontSM()).foregroundStyle(Theme.text).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(claim.citations.enumerated()), id: \.offset) { _, c in
                CiteBlock(script: c.scriptName, sceneNumber: c.sceneNumber, text: c.quote, sameScript: c.scriptPath == currentPath) {
                    actions.openScene(inScript: c.scriptPath, offset: c.quoteOffset)
                }
            }
        }
    }

    private func dropped(_ count: Int) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: Theme.iconS - 2)).foregroundStyle(Theme.faint).padding(.top, 2)
            Text(Loc.count("context.ask.dropped", count)).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// `.cx-none`: dashed border, a warning mark, the bold title then the rest.
    private var notFound: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: Theme.iconS - 1)).foregroundStyle(Theme.warn).padding(.top, 2)
            (Text(Loc.string("context.ask.notFound.title")).fontWeight(.semibold).foregroundColor(Theme.text)
                + Text(" " + Loc.string("context.ask.notFound.text")))
                .font(Theme.fontSM()).foregroundStyle(Theme.muted).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    /// `.r`: the provider tag (model · seconds; the tooltip lists the passages that were sent) and Run again.
    private func footer(_ entry: AskController.Entry) -> some View {
        HStack(spacing: 8) {
            if !entry.model.isEmpty {
                Tag(
                    text: Loc.format("context.ask.tag", entry.model, String(format: "%.1f", locale: Locale.current, entry.elapsed)),
                    style: .acc, symbol: "sparkles", truncates: true)
                    .help(Self.sentHelp(entry.passages))
            }
            Spacer(minLength: 0)
            SheetButton(title: Loc.string("assistant.runAgain"), symbol: "arrow.clockwise", small: true) { ask.runAgain() }
        }
    }

    /// "Passages sent (3)" and the tag of each: what left the project, so the author can see it.
    static func sentHelp(_ passages: [String]) -> String {
        ([Loc.format("context.ask.sent", passages.count)] + passages).joined(separator: "\n")
    }
}
