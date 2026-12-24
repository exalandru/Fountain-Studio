import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import SwiftUI

/// Bible › Canon (plan step 8, mockup state `canon`): the run strip, the list of proposals with Accept / Replace / Edit /
/// Reject, a conflict quoted side by side. Nothing runs unless the author presses Run (I7); nothing is added to the canon until
/// the author accepts (I-P9). Selecting a proposal selects its sheet in the inspector, which stays visible.
struct CanonReviewView: View {
    let session: SessionModel
    let actions: DocumentWindowController

    private var canon: CanonController { actions.canonReview }

    var body: some View {
        let rows = canon.rows
        let visible = canon.visibleRows
        ScrollView {
            Column(spacing: Theme.s3) {
                RunStrip(canon: canon, assistant: actions.assistant, analyzedAt: session.canon.proposals.analyzedAt)
                if let error = canon.error { Message(text: error, symbol: "exclamationmark.triangle", tint: Theme.warn) }
                if let report = canon.report, report.droppedQuotes > 0 {
                    Message(text: Loc.count("canon.dropped", report.droppedQuotes), symbol: "exclamationmark.triangle", tint: Theme.faint)
                }
                if rows.isEmpty {
                    if canon.report != nil && !canon.running {
                        Message(text: Loc.string("canon.noneNew"), symbol: "checkmark.circle", tint: Theme.faint)
                    } else if !canon.running {
                        CanonEmptyState().padding(.top, Theme.s4)
                    }
                } else {
                    listHeader(rows)
                    if visible.isEmpty { Message(text: Loc.string("bible.noMatch"), symbol: "magnifyingglass", tint: Theme.faint) }
                    Column(spacing: 12) {
                        ForEach(visible) { row in
                            ProposalCard(row: row, canon: canon, session: session, selected: canon.selected == row.id)
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.s5).padding(.top, Theme.s2).padding(.bottom, Theme.s5)
        }
        .scrollIndicators(.automatic)
        .onAppear { canon.ensureSelection() }
        .onChange(of: rows.map(\.id)) { _, _ in canon.ensureSelection() }
        .onChange(of: canon.filter) { _, _ in canon.ensureSelection() }
    }

    /// `.cx-sh`: the title, the count, the conflicts, the promise, then the filter.
    private func listHeader(_ rows: [CanonRow]) -> some View {
        @Bindable var c = canon
        let conflicts = canon.conflictCount
        return HStack(spacing: 8) {
            SmallCaps(text: Loc.string("canon.proposed"))
            Tag(text: "\(rows.count)", mono: true)
            if conflicts > 0 { Tag(text: Loc.count("canon.conflicts", conflicts), style: .warn) }
            Tag(text: Loc.string("canon.nothingAdded"), truncates: true)
            Spacer(minLength: 0)
            Segmented(
                items: CanonReview.Filter.allCases.map { .init(value: $0, title: Loc.string("canon.filter." + $0.rawValue)) },
                selection: $c.filter, height: Theme.hS)
        }
        .padding(.top, Theme.s2)
    }
}

/// A line of text with a mark: the dropped count, "nothing new", a failure.
private struct Message: View {
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).font(.system(size: Theme.iconS - 1)).foregroundStyle(tint).padding(.top, 2)
            Text(text).font(Theme.fontSM()).foregroundStyle(Theme.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }
}

/// `.cn-run`: Read [scope] [Run] … provider tag, when it last ran. While a run is in flight: the progress and Stop.
private struct RunStrip: View {
    let canon: CanonController
    let assistant: AssistantController
    let analyzedAt: Double?

    var body: some View {
        @Bindable var c = canon
        HStack(spacing: Theme.s2) {
            Text(Loc.string("canon.read")).font(Theme.fontXS()).foregroundStyle(Theme.faint)
            Segmented(
                items: canon.scopes.map { .init(value: $0, title: title($0)) },
                selection: Binding(get: { canon.effectiveScope }, set: { canon.scope = $0 }))
                .disabled(canon.running).opacity(canon.running ? 0.6 : 1)
            if canon.running {
                SheetButton(title: Loc.string("assistant.stop"), symbol: "stop.fill", kind: .normal) { canon.cancel() }
                ProgressDot()
                SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let seconds = Int(Date().timeIntervalSince(canon.startedAt ?? Date()))
                    Text(progressText + " · " + Loc.format("canon.seconds", seconds)).font(Theme.fontXS()).foregroundStyle(Theme.muted).lineLimit(1)
                }
            } else {
                SheetButton(title: Loc.string("canon.run"), symbol: "sparkles", kind: .primary, disabled: !canon.canRun) { canon.start() }
            }
            Spacer(minLength: Theme.s2)
            Tag(
                text: assistant.isConfigured ? assistant.providerTag : Loc.string("assistant.setup"),
                style: assistant.isConfigured ? .acc : .warn, symbol: "sparkles", truncates: true)
            Tag(text: ranText, truncates: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }

    private var progressText: String {
        guard let p = canon.progress else { return Loc.string("canon.waiting") }
        return Loc.format("canon.progress", p.index, p.count)
    }

    private func title(_ scope: CanonController.Scope) -> String {
        switch scope {
        case .script: return Loc.string("canon.scope.script")
        case .collection: return canon.window.session.projectCollection ?? Loc.string("canon.scope.script")
        case .project: return Loc.string("canon.scope.project")
        }
    }

    private var ranText: String {
        guard let analyzedAt else { return Loc.string("canon.neverRan") }
        var text = Loc.format("canon.ran", RelativeDates.text(for: Date(timeIntervalSince1970: analyzedAt / 1000)))
        if let report = canon.report {
            text += " · " + Loc.count("canon.scripts", report.scripts) + " · " + Loc.format("canon.seconds", Int(report.seconds.rounded()))
        }
        return text
    }
}

/// `.cn-f`: the statement, its target (sheet · field, New / Conflicts), the actions, the quoted sources (a conflict quotes the
/// accepted fact and the proposal side by side).
private struct ProposalCard: View {
    let row: CanonRow
    let canon: CanonController
    let session: SessionModel
    let selected: Bool
    @State private var hover = false
    @FocusState private var editing: Bool

    private var isEditing: Bool { canon.editingID == row.id }
    private var proposal: CanonProposal { row.proposal }
    private var editable: Bool { !session.bibleReadOnly }

    var body: some View {
        @Bindable var c = canon
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 24) {
                Column(spacing: 8) {
                    if isEditing {
                        TextField("", text: $c.editText, axis: .vertical)
                            .textFieldStyle(.plain).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text).lineSpacing(3)
                            .focused($editing)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.sunken))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.accentLine))
                            .onAppear { editing = true }
                    } else {
                        Text(proposal.text).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    target
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if editable { actions }
            }
            if let old = row.existing {
                HStack(alignment: .top, spacing: 12) {
                    side(caption: Loc.string("canon.alreadyIn"), tint: Theme.live, text: old.text, sources: old.sources)
                    side(caption: Loc.string("canon.proposedCap"), tint: Theme.warn, text: proposal.text, sources: proposal.sources)
                }
            } else {
                Column(spacing: 8) { ForEach(Array(proposal.sources.enumerated()), id: \.offset) { _, s in SourceBlock(source: s, canon: canon) } }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(border, lineWidth: 1))
        .overlay { if selected { RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.accentLine, lineWidth: 1).padding(1) } }
        .contentShape(RoundedRectangle(cornerRadius: Theme.radiusLg))
        .onHover { hover = $0 }
        .onTapGesture { canon.select(row); session.showSheetInspector = true }
    }

    private var border: Color {
        if selected { return Theme.accentLine }
        if row.isConflict { return Color(hex: 0xfbbf24, opacity: 0.45) }
        return hover ? Theme.line : Theme.lineSoft
    }

    /// `.tgt`: avatar, the sheet's name, a chevron, the field, then New / Conflicts.
    private var target: some View {
        FlowLayout(spacing: 8) {
            HStack(spacing: 8) {
                Avatar(name: row.sheet?.name ?? proposal.sheetName, size: 22)
                Text(row.sheet?.name ?? proposal.sheetName).font(Theme.fontXS(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Theme.faint)
                Tag(text: Loc.string("bible.field." + proposal.field))
            }
            if row.sheet == nil { Tag(text: Loc.string("canon.noSheet"), style: .warn) }
            if row.isConflict {
                Tag(text: Loc.string("canon.conflictBadge"), style: .warn, symbol: "exclamationmark.triangle")
            } else {
                Tag(text: Loc.string("canon.new"), style: .live)
            }
        }
    }

    private func side(caption: String, tint: Color, text: String, sources: [SourceRef]) -> some View {
        Column(spacing: 6) {
            Text(caption.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.66).foregroundStyle(tint)
            Text(text).font(Theme.fontSM()).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(sources.enumerated()), id: \.offset) { _, s in SourceBlock(source: s, canon: canon) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 6) {
            decide
            ActionButton(title: Loc.string(isEditing ? "canon.cancelEdit" : "canon.edit"), kind: .normal) {
                if isEditing { canon.cancelEdit() } else { canon.beginEdit(row) }
            }
            ActionButton(title: Loc.string("canon.reject"), kind: .reject) { canon.reject(row) }
        }
        .fixedSize()
    }

    /// Accept / Replace; for a name nobody in the bible has, the menu "Create <kind> sheet and accept".
    @ViewBuilder private var decide: some View {
        if row.sheet == nil && !row.isConflict {
            let kinds = orderedKinds
            let label = ActionLabel(title: Loc.string("canon.accept"), kind: .ok, menu: true)
            if let suggested = row.suggestedKind {
                Menu {
                    ForEach(kinds, id: \.self) { kind in Button(createTitle(kind)) { canon.acceptCreating(row, kind: kind) } }
                } label: { label } primaryAction: { canon.acceptCreating(row, kind: suggested) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help(createTitle(suggested))
            } else {
                Menu {
                    ForEach(kinds, id: \.self) { kind in Button(createTitle(kind)) { canon.acceptCreating(row, kind: kind) } }
                } label: { label }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
        } else {
            ActionButton(title: Loc.string(row.isConflict ? "canon.replace" : "canon.accept"), kind: .ok, symbol: "checkmark") { canon.accept(row) }
        }
    }

    /// The suggested kind first.
    private var orderedKinds: [BibleEntryKind] {
        let all = BibleEntryKind.allCases
        guard let suggested = row.suggestedKind else { return all }
        return [suggested] + all.filter { $0 != suggested }
    }

    private func createTitle(_ kind: BibleEntryKind) -> String {
        Loc.format("canon.create", Loc.string("bible.kind." + kind.rawValue).lowercased())
    }
}

/// The three buttons of a card: Accept / Replace (green), Edit, Reject (ghost, red on hover).
private struct ActionLabel: View {
    enum Kind { case ok, normal, reject }
    let title: String
    let kind: Kind
    var symbol: String?
    var menu = false
    @State private var hover = false

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: Theme.iconS - 1)) }
            Text(title).font(Theme.fontSM()).lineLimit(1).fixedSize()
            if menu { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)) }
        }
        .padding(.horizontal, 14).frame(height: Theme.hL)
        .foregroundStyle(kind == .ok ? Theme.live : (kind == .reject ? (hover ? Theme.down : Theme.muted) : Theme.text))
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(fill))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(stroke))
        .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
        .onHover { hover = $0 }
    }

    private var fill: Color {
        switch kind {
        case .ok: return hover ? Color(hex: 0x4ade80, opacity: 0.25) : Theme.liveTint
        case .normal: return hover ? Theme.raised : Theme.sunken
        case .reject: return hover ? Theme.raised : .clear
        }
    }

    private var stroke: Color {
        switch kind {
        case .ok: return Color(hex: 0x4ade80, opacity: 0.35)
        case .normal: return Theme.line
        case .reject: return .clear
        }
    }
}

private struct ActionButton: View {
    let title: String
    let kind: ActionLabel.Kind
    var symbol: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) { ActionLabel(title: title, kind: kind, symbol: symbol) }.buttonStyle(.hand)
    }
}

/// A source quote: found = the block of the peek and the answer card (a click opens the script at the quote); not found = dimmed,
/// "Source not found", kept (I-P7 display rule).
struct SourceBlock: View {
    let source: SourceRef
    let canon: CanonController

    var body: some View {
        if let hit = canon.resolved[CanonController.key(of: source)] {
            CiteBlock(
                script: hit.scriptName, sceneNumber: hit.sceneNumber, text: source.quote,
                sameScript: hit.scriptPath == canon.window.session.projectScriptPath
            ) { canon.open(source) }
        } else if canon.sourcesChecked {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(ProjectIndex.displayName(of: source.script)).fontWeight(.medium).foregroundStyle(Theme.muted)
                    Tag(text: Loc.string("canon.sourceNotFound"), style: .warn)
                }
                .font(.system(size: 11.5)).lineLimit(1)
                Text("“" + source.quote + "”").font(.courierPrime(size: 12.5, bold: false)).foregroundStyle(Theme.text)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8).padding(.horizontal, 11)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.lineSoft))
            .opacity(0.6)
        } else {
            CiteBlock(
                script: ProjectIndex.displayName(of: source.script), sceneNumber: "…", text: source.quote,
                sameScript: source.script == canon.window.session.projectScriptPath
            ) {}
        }
    }
}

// MARK: Inspector

/// The inspector in Canon: what the selected proposal would add to the sheet, and the conflict.
struct CanonCallouts: View {
    let canon: CanonController

    var body: some View {
        if let row = canon.selectedRow, row.sheet != nil {
            Column(spacing: Theme.s2) {
                callout(
                    caption: Loc.string("canon.inspector.proposed"), tint: Theme.accent, fill: Theme.accentTint, line: Theme.accentLine,
                    text: Loc.string("bible.field." + row.proposal.field) + ": " + row.proposal.text)
                if row.isConflict {
                    callout(
                        caption: Loc.string("canon.inspector.conflict"), tint: Theme.warn, fill: Theme.warnTint,
                        line: Color(hex: 0xfbbf24, opacity: 0.5), text: Loc.string("canon.inspector.conflictText"))
                }
            }
        }
    }

    private func callout(caption: String, tint: Color, fill: Color, line: Color, text: String) -> some View {
        Column(spacing: 4) {
            Text(caption.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.66).foregroundStyle(tint)
            Text(text).font(Theme.fontSM()).foregroundStyle(Theme.text).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(fill))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }
}

/// "Accepted canon" of a sheet: its facts grouped by field, each with its sources as chips (a click opens the script at the
/// quote; one the text no longer holds shows dimmed "Source not found" and stays) and a remove action (one undo step).
struct CanonSection: View {
    let entry: BibleEntry
    let session: SessionModel
    let actions: DocumentWindowController

    var body: some View {
        let groups = CanonReview.groups(of: entry, canon: session.canon)
        if !groups.isEmpty {
            let canon = actions.canonReview
            Column(spacing: 0) {
                Text(Loc.string("canon.sheet.title")).font(Theme.fontXS()).foregroundStyle(Theme.muted).padding(.bottom, 6)
                Column(spacing: 0) {
                    ForEach(groups) { group in
                        Text(Loc.string("bible.field." + group.field)).font(Theme.fontXS(.semibold)).foregroundStyle(Theme.faint)
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading).padding(.top, 4)
                        ForEach(group.facts, id: \.id) { fact in
                            FactRow(fact: fact, canon: canon, editable: !session.bibleReadOnly)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
            }
        }
    }
}

/// `.en-fact`: the statement and its source chips; the remove button shows on hover.
private struct FactRow: View {
    let fact: CanonFact
    let canon: CanonController
    let editable: Bool
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Column(spacing: 6) {
                Text(fact.text).font(Theme.fontSM()).foregroundStyle(Theme.text).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                FlowLayout(spacing: 6) { ForEach(Array(fact.sources.enumerated()), id: \.offset) { _, s in chip(s) } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if editable {
                RowRemoveButton(help: Loc.string("canon.fact.remove")) { canon.removeFact(fact.id) }.opacity(hover ? 1 : 0)
            }
        }
        .padding(.vertical, 8)
        .onHover { hover = $0 }
    }

    @ViewBuilder private func chip(_ source: SourceRef) -> some View {
        if let hit = canon.resolved[CanonController.key(of: source)] {
            Button { canon.open(source) } label: { Tag(text: hit.scriptName + " · " + Loc.format("peek.scene", hit.sceneNumber), mono: true) }
                .buttonStyle(.hand).help(source.quote)
        } else if canon.sourcesChecked {
            Tag(text: Loc.string("canon.sourceNotFound"), style: .warn).opacity(0.6).help(source.quote)
        } else {
            Tag(text: ProjectIndex.displayName(of: source.script), mono: true)
        }
    }
}
