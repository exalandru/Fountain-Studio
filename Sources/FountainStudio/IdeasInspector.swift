import FountainAppModel
import FountainCore
import SwiftUI

/// The inspector of the Ideas view (mockup pane `spar`): the sparring partner of the selected card. Questions, Contradictions
/// (each cited, a click opens the passage) and Options, each only on its own Run button; never prose — an item is one line.
struct IdeasInspector: View {
    let session: SessionModel
    let actions: DocumentWindowController

    private var ideas: IdeasController { actions.ideasBoard }

    var body: some View {
        ScrollView {
            Column(spacing: Theme.s3) {
                if let card = ideas.selectedCard {
                    SparringPane(card: card, session: session, actions: actions).id(card.id)
                } else {
                    Text(Loc.string("ideas.inspector.none")).font(Theme.fontSM()).foregroundStyle(Theme.faint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.s3)
        }
        // Never shown, as in the Bible inspector: a legacy scroller that takes layout width must not exist here either.
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
    }
}

private struct SparringPane: View {
    let card: IdeaCard
    let session: SessionModel
    let actions: DocumentWindowController

    private var ideas: IdeasController { actions.ideasBoard }
    private var assistant: AssistantController { actions.assistant }

    var body: some View {
        // `session.ideas` is observed here: a result that arrives, or a card that changes, redraws the pane.
        let current = session.ideas.cards.first { $0.id == card.id } ?? card
        let entry = session.ideas.sparring[card.id] ?? SparringEntry()
        Column(spacing: Theme.s3) {
            header
            summary(current)
            Text("\(Text(Loc.string("ideas.spar.promise.title")).fontWeight(.medium).foregroundColor(Theme.muted))\(Text(" " + Loc.string("ideas.spar.promise.text")))")
                .font(Theme.fontXS()).foregroundStyle(Theme.faint).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            ForEach(SparringKind.allCases, id: \.self) { kind in
                SparringSection(kind: kind, card: current, list: entry.list(kind), ideas: ideas)
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "lock").font(.system(size: 11))
                Text(Loc.string("ideas.spar.privacy")).fixedSize(horizontal: false, vertical: true)
            }
            .font(Theme.fontXS()).foregroundStyle(Theme.faint)
        }
    }

    /// `.ins-hd`: the provider tag (a click opens the settings), then "Sparring".
    private var header: some View {
        HStack(spacing: 8) {
            Button { actions.openAssistantSettings() } label: {
                Tag(text: assistant.isConfigured ? assistant.providerTag : Loc.string("assistant.setup"), style: assistant.isConfigured ? .acc : .warn, symbol: "sparkles", truncates: true)
            }
            .buttonStyle(.handLift).help(Loc.string("assistant.settings"))
            Spacer(minLength: 0)
            Tag(text: Loc.string("ideas.spar.tag"))
        }
    }

    /// `.sp-idea`: the card as it is sent.
    private func summary(_ card: IdeaCard) -> some View {
        Column(spacing: 10) {
            HStack(spacing: 8) {
                IdeaKindTag(kind: card.kind)
                HStack(spacing: -5) {
                    ForEach(card.sheets.compactMap(ideas.sheetName), id: \.self) { Avatar(name: $0, size: 22, ring: Theme.sunken) }
                }
                if let collection = card.collection {
                    CollectionTag(name: collection, colour: CollectionPalette.rgb(of: collection, in: ideas.collections))
                }
                Spacer(minLength: 0)
            }
            Text(card.text.isEmpty ? Loc.string("ideas.placeholder") : card.text).font(Theme.fontMD()).lineSpacing(4)
                .foregroundStyle(card.text.isEmpty ? Theme.faint : Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }
}

/// `.an`: a collapsible section with its own Run (and Stop while it runs). A result older than its card is dimmed with
/// "Card changed since — Run again": it is never run again by itself.
private struct SparringSection: View {
    let kind: SparringKind
    let card: IdeaCard
    let list: SparringList
    let ideas: IdeasController
    @State private var open = true

    private var key: IdeasController.RunKey { .init(card: card.id, kind: kind) }
    private var running: Bool { ideas.isRunning(key) }
    private var stale: Bool { ideas.isStale(list, of: card) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button { open.toggle() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint).frame(width: 14)
                        Text(Loc.string("ideas.spar." + kind.rawValue)).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text)
                        badge
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.hand)
                if running {
                    SheetButton(title: Loc.string("assistant.stop"), symbol: "stop.fill", kind: .ghost, small: true) { ideas.cancel(key) }
                } else {
                    SheetButton(
                        title: Loc.string("assistant.run"),
                        symbol: list.analyzedAt == nil ? "sparkles" : "arrow.clockwise",
                        disabled: !ideas.canEdit || card.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, small: true
                    ) { ideas.start(kind, card: card.id) }
                }
            }
            .padding(.leading, Theme.s3).padding(.trailing, 12).frame(height: 44)
            if open {
                Column(spacing: 8) { body2 }
                    .padding(.horizontal, Theme.s3).padding(.bottom, Theme.s3)
            }
        }
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.fieldset))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }

    @ViewBuilder private var badge: some View {
        if running {
            Tag(text: Loc.string("assistant.analysing"), style: .acc)
        } else if list.analyzedAt == nil {
            Tag(text: Loc.string("ideas.spar.notRun"))
        } else if kind == .contradictions && !list.items.isEmpty {
            Tag(text: "\(list.items.count)", style: .warn, mono: true)
        } else if !list.items.isEmpty {
            Tag(text: "\(list.items.count)", mono: true)
        }
    }

    @ViewBuilder private var body2: some View {
        if running {
            RunningLine(startedAt: ideas.runs[key]?.startedAt ?? Date())
        }
        if let error = ideas.errors[key] {
            Text(error).font(Theme.fontXS()).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
        }
        if list.analyzedAt == nil {
            Text(Loc.string("ideas.spar.hint." + kind.rawValue)).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            if stale {
                Text(Loc.string("ideas.spar.stale")).font(Theme.fontXS()).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
            }
            Column(spacing: 0) {
                ForEach(Array(list.items.enumerated()), id: \.offset) { i, item in
                    if kind == .contradictions { contradiction(item, first: i == 0) } else { line(i + 1, item.text, first: i == 0) }
                }
            }
            .opacity(stale ? 0.5 : 1)
            if list.items.isEmpty && !running {
                Text(Loc.string("ideas.spar.none." + kind.rawValue)).font(Theme.fontXS()).foregroundStyle(Theme.faint)
            }
            droppedNote
        }
    }

    /// `.sp-l`: a number and one line.
    private func line(_ n: Int, _ text: String, first: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)").font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.faint).frame(width: 22, alignment: .leading).padding(.top, 1)
            Text(text).font(Theme.fontSM()).lineSpacing(3).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, first ? 2 : 8).padding(.bottom, 8)
        .overlay(alignment: .top) { if !first { Rectangle().fill(Theme.lineSoft).frame(height: 1) } }
    }

    /// `.sp-x`: the contradiction, then each citation as a block (a click opens the passage; not found = said so).
    private func contradiction(_ item: SparringItem, first: Bool) -> some View {
        Column(spacing: 8) {
            Text(item.text).font(Theme.fontSM()).lineSpacing(3).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(item.sources.enumerated()), id: \.offset) { _, source in
                if let hit = ideas.resolved[CanonController.key(of: source)] {
                    CiteBlock(script: hit.scriptName, sceneNumber: hit.sceneNumber, text: hit.quote, sameScript: hit.scriptPath == ideas.window.session.projectScriptPath) {
                        ideas.open(source)
                    }
                } else {
                    Tag(text: Loc.format("context.sourceNotFound", ProjectIndex.displayName(of: source.script)), style: .warn)
                }
            }
        }
        .padding(.top, first ? 2 : 10).padding(.bottom, 10)
        .overlay(alignment: .top) { if !first { Rectangle().fill(Theme.lineSoft).frame(height: 1) } }
    }

    @ViewBuilder private var droppedNote: some View {
        if let drops = ideas.dropped[key] {
            if drops.tooLong > 0 { note(Loc.count("ideas.spar.dropped.long", drops.tooLong)) }
            if drops.uncited > 0 { note(Loc.count("ideas.spar.dropped.uncited", drops.uncited)) }
        }
    }

    private func note(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: Theme.iconS - 2)).foregroundStyle(Theme.faint).padding(.top, 2)
            Text(text).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct RunningLine: View {
    let startedAt: Date
    var body: some View {
        SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { _ in
            HStack(spacing: 8) {
                ProgressDot()
                Text(Loc.string("assistant.analysing") + " · \(Int(Date().timeIntervalSince(startedAt))) s").font(Theme.fontXS()).foregroundStyle(Theme.muted)
            }
        }
    }
}
