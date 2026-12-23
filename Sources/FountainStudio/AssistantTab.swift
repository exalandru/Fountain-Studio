import FountainAI
import FountainAppModel
import FountainCore
import SwiftUI

/// The inspector's Assistant tab (mockup state `review`): the provider tag and Run again, then Coherence, Voice,
/// Repetitions and Name ideas as sections. Nothing runs until the author presses a button; every finding quotes
/// its passage, links its scenes, and a click selects the passage in the script.
struct AssistantTab: View {
    let session: SessionModel
    let actions: DocumentWindowController

    private var assistant: AssistantController { actions.assistant }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            if assistant.planLimitReached { limitCard }
            header
            if assistant.usesChatGPTPlan && !assistant.planLimitReached {
                SheetButton(title: Loc.string("ai.chatgpt.manageUsage"), symbol: "arrow.up.right", trailingSymbol: true, kind: .ghost, small: true) { ChatGPTLinks.openUsage() }
            }
            ForEach(AssistantController.Section.allCases, id: \.self) { section in
                SectionCard(section: section, session: session, assistant: assistant)
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "lock").font(.system(size: 11))
                Text(Loc.string("assistant.privacy")).fixedSize(horizontal: false, vertical: true)
            }
            .font(Theme.fontXS()).foregroundStyle(Theme.faint)
            .padding(.top, 4)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { actions.openAssistantSettings() } label: {
                Tag(text: assistant.isConfigured ? assistant.providerTag : Loc.string("assistant.setup"), style: assistant.isConfigured ? .acc : .warn, symbol: "sparkles", height: Theme.hS, truncates: true)
            }
            .buttonStyle(.handLift).help(Loc.string("assistant.settings"))
            .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            SheetButton(
                title: Loc.string(hasResults(assistant.expandedSection) ? "assistant.runAgain" : "assistant.run"), symbol: "arrow.clockwise",
                disabled: assistant.isRunning(assistant.expandedSection)
            ) { assistant.start(assistant.expandedSection) }
            .fixedSize().layoutPriority(1)
        }
    }

    /// The plan's usage limit refused the last request (mockup state `ralimit`).
    private var limitCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Loc.string("ai.chatgpt.limit.title")).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text)
            Text(Loc.string("ai.chatgpt.limit.body")).font(Theme.fontSM()).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                SheetButton(title: Loc.string("ai.chatgpt.manageUsage"), kind: .primary) { ChatGPTLinks.openUsage() }
                SheetButton(title: Loc.string("ai.chatgpt.limit.change"), kind: .ghost) {
                    actions.openAssistantSettings()
                    SettingsWindowController.shared.state.assistant?.providerListOpen = true
                }
            }
        }
        .padding(Theme.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }

    private func hasResults(_ s: AssistantController.Section) -> Bool { assistant.state(s).analyzedAt != nil }
}

extension AssistantController {
    /// The section the header's Run acts on: the open one (the first open section when several are).
    var expandedSection: Section { Section.allCases.first { expanded.contains($0) } ?? .coherence }
}

private struct SectionCard: View {
    let section: AssistantController.Section
    let session: SessionModel
    let assistant: AssistantController

    private var open: Bool { assistant.expanded.contains(section) }
    private var state: FindingsState { assistant.state(section) }
    private var openItems: [Finding] { state.items.filter { $0.status == .open } }
    private var run: AssistantController.Run { assistant.run(section) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if open { assistant.expanded.remove(section) } else { assistant.expanded.insert(section) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint).frame(width: 14)
                    Text(Loc.string("assistant." + section.rawValue)).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text)
                    Spacer(minLength: 0)
                    badge
                }
                .padding(.horizontal, 12).frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.hand)
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    controls
                    if let error = run.error { Text(error).font(Theme.fontXS()).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true) }
                    if section == .names { names } else { findings }
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
            }
        }
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }

    // MARK: Header badge

    @ViewBuilder private var badge: some View {
        if run.running {
            Tag(text: Loc.string("assistant.analysing"), style: .acc)
        } else if section == .names {
            if !assistant.nameIdeas.isEmpty { Tag(text: "\(assistant.nameIdeas.count)", style: .acc, mono: true) }
        } else if state.analyzedAt == nil {
            Tag(text: Loc.string("assistant.notAnalysed"))
        } else if openItems.isEmpty {
            Tag(text: Loc.string("assistant.consistent"), style: .live)
        } else if section == .repetitions {
            Tag(text: "\(openItems.count)", style: .warn, mono: true)
        } else {
            Tag(text: Loc.count("assistant.findings", openItems.count), style: .warn)
        }
    }

    // MARK: Controls

    @ViewBuilder private var controls: some View {
        if section == .voice || section == .names {
            HStack(spacing: 8) {
                Text(Loc.string("assistant.character")).font(Theme.fontXS()).foregroundStyle(Theme.muted)
                CharacterMenu(
                    names: session.analysis.characters.map(\.name),
                    selection: section == .voice ? voice : nameTarget)
                Spacer(minLength: 0)
            }
            if section == .names {
                Segmented(
                    items: CharacterNameStyle.allCases.map { .init(value: $0, title: Loc.string("assistant.names.style." + $0.rawValue)) },
                    selection: Binding(get: { assistant.nameStyle }, set: { assistant.nameStyle = $0 }), full: true, height: Theme.hS)
            }
        }
        HStack(spacing: 8) {
            if run.running {
                RunningLabel(run: run)
                Spacer(minLength: 0)
                SheetButton(title: Loc.string("assistant.stop"), symbol: "stop.fill", kind: .ghost) { assistant.cancel(section) }
            } else if section == .voice || section == .names || state.analyzedAt == nil {
                SheetButton(
                    title: Loc.string(section == .names ? "assistant.names.suggest" : (state.analyzedAt == nil ? "assistant.run" : "assistant.runAgain")),
                    symbol: section == .names ? "sparkles" : "arrow.clockwise",
                    disabled: (section == .voice || section == .names) && session.analysis.characters.isEmpty
                ) { assistant.start(section) }
                Spacer(minLength: 0)
            }
        }
    }

    private var voice: Binding<String> {
        Binding(get: { assistant.voiceCharacter ?? session.analysis.characters.first?.name ?? "" }, set: { assistant.voiceCharacter = $0 })
    }
    private var nameTarget: Binding<String> {
        Binding(get: { assistant.nameCharacter ?? session.analysis.characters.first?.name ?? "" }, set: { assistant.nameCharacter = $0 })
    }

    // MARK: Findings

    @ViewBuilder private var findings: some View {
        ForEach(openItems, id: \.id) { item in
            FindingCard(item: item, selected: assistant.selectedFinding == item.id, section: section, assistant: assistant)
        }
        if state.analyzedAt != nil && openItems.isEmpty && !run.running {
            Text(Loc.string("assistant.noFindings")).font(Theme.fontXS()).foregroundStyle(Theme.faint)
        }
    }

    // MARK: Name ideas

    @ViewBuilder private var names: some View {
        if !assistant.nameIdeas.isEmpty {
            FlowLayout(spacing: 8) {
                ForEach(assistant.nameIdeas, id: \.self) { idea in
                    Chip(text: idea) { assistant.rename(nameTarget.wrappedValue, to: idea.uppercased()) }
                }
            }
            Text(Loc.string("assistant.names.hint")).font(Theme.fontXS()).foregroundStyle(Theme.faint)
        }
    }
}

private struct RunningLabel: View {
    let run: AssistantController.Run
    var body: some View {
        SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { _ in
            HStack(spacing: 8) {
                ProgressDot()
                Text(label).font(Theme.fontXS()).foregroundStyle(Theme.muted)
            }
        }
    }

    private var label: String {
        let seconds = Int(Date().timeIntervalSince(run.startedAt ?? Date()))
        let base: String
        switch run.phase {
        case .reasoning: base = Loc.string("assistant.reasoning")
        case .step(.directPass): base = Loc.string("assistant.step.direct")
        case .step(.factPass(let i, let n)): base = Loc.format("assistant.step.facts", i, n)
        case .step(.crossCheck): base = Loc.string("assistant.step.cross")
        default: base = Loc.string("assistant.analysing")
        }
        return base + " · \(seconds) s"
    }
}

private struct CharacterMenu: View {
    let names: [String]
    @Binding var selection: String
    var body: some View {
        Menu {
            ForEach(names, id: \.self) { n in Button(n) { selection = n } }
        } label: {
            HStack(spacing: 6) {
                Text(selection.isEmpty ? "—" : selection).foregroundStyle(Theme.text).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Theme.faint)
            }
            .font(Theme.fontXS()).padding(.horizontal, 10).frame(height: Theme.hS)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
        }
        .menuStyle(.button).buttonStyle(.hand).menuIndicator(.hidden).fixedSize()
    }
}

/// One finding: the quoted passage (mono), the description, the scene chips and the dismiss ×. A click anywhere
/// selects the passage in the script.
private struct FindingCard: View {
    let item: Finding
    let selected: Bool
    let section: AssistantController.Section
    let assistant: AssistantController
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let first = item.references.first, !first.quote.isEmpty {
                Text(first.quote).font(Theme.mono(11.5)).foregroundStyle(Theme.muted).lineLimit(3)
            } else if let heading = item.references.first?.heading {
                Text(heading).font(Theme.mono(11.5)).foregroundStyle(Theme.muted).lineLimit(2)
            }
            Text(item.description).font(Theme.fontSM()).foregroundStyle(Theme.text).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            if !item.suggestion.isEmpty {
                Text(item.suggestion).font(Theme.fontXS()).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                FlowLayout(spacing: 6) {
                    ForEach(Array(item.references.enumerated()), id: \.offset) { _, ref in
                        Button { assistant.reveal(ref, findingID: item.id) } label: {
                            Tag(text: Loc.format("assistant.sceneChip", ref.sceneNumber), mono: true)
                        }
                        .buttonStyle(.handLift).help(ref.heading)
                    }
                }
                Spacer(minLength: 0)
                Button { assistant.setStatus(.ignored, of: item.id, in: section) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.faint)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.handLift).help(Loc.string("assistant.dismiss"))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(hover ? Theme.raised : Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(selected ? Theme.warn : Theme.lineSoft, lineWidth: selected ? 1.5 : 1))
        .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
        .onHover { hover = $0 }
        .onTapGesture { if let first = item.references.first { assistant.reveal(first, findingID: item.id) } }
        .handCursor()
    }
}
