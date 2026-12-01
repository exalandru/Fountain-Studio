import FountainAppModel
import FountainCore
import SwiftUI

/// Mockup pane `sees` ("What the assistant sees", `.sees-row`): the parts of the context the assistant is sent, each with its
/// size (≈ tokens) and a switch (written to `manifest.json`, one undo step), and the exact text of each. It shows what
/// `ProjectContextBuilder` makes for the editor's current selection and scene: the very function a request calls (I-P8).
struct AssistantSeesPanel: View {
    let session: SessionModel
    let actions: DocumentWindowController
    private var editable: Bool { !session.bibleReadOnly }

    var body: some View {
        let model = actions.assistant.liveAssistantSees()
        ScrollView {
            Column(spacing: Theme.s3) {
                if let model {
                    header(model)
                    privacy
                    card(model)
                    HStack {
                        Spacer(minLength: 0)
                        SheetButton(title: Loc.string(session.seesShowFull ? "sees.closeFull" : "sees.openFull"), symbol: "doc.text", kind: .normal, small: true) { session.seesShowFull.toggle() }
                    }
                    if session.seesShowFull { TextBox(text: model.text.isEmpty ? Loc.string("sees.nothing") : model.text, maxHeight: 420) }
                } else {
                    Text(Loc.string("sees.loose")).font(Theme.fontSM()).foregroundStyle(Theme.faint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.s3)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
    }

    private func header(_ model: AssistantSeesModel) -> some View {
        Column(spacing: 8) {
            Tag(text: Loc.string("sees.title"), style: .acc, symbol: "eye")
            Text(AssistantSeesModel.tokenLabel(model.tokens)).font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text)
        }
    }

    private var privacy: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock").font(.system(size: Theme.iconS - 2)).foregroundStyle(Theme.faint).padding(.top, 2)
            Text(Loc.string("sees.privacy")).font(Theme.fontXS()).foregroundStyle(Theme.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
    }

    private func card(_ model: AssistantSeesModel) -> some View {
        Column(spacing: 0) {
            ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                SeesRowView(row: row, first: index == 0, expanded: session.seesExpanded.contains(row.key), editable: editable) {
                    if session.seesExpanded.contains(row.key) { session.seesExpanded.remove(row.key) } else { session.seesExpanded.insert(row.key) }
                } toggle: {
                    actions.document_?.setContextSwitch(row.key, on: !row.enabled)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }
}

private struct SeesRowView: View {
    let row: SeesRow
    let first: Bool
    let expanded: Bool
    let editable: Bool
    let reveal: () -> Void
    let toggle: () -> Void

    var body: some View {
        Column(spacing: 6) {
            HStack(spacing: 10) {
                Button(action: reveal) {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.faint)
                            .opacity(row.hasContent ? 1 : 0)
                        Column(spacing: 1) {
                            Text(row.title).font(Theme.fontSM()).foregroundStyle(Theme.text)
                            Text(row.detail).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.hand)
                .disabled(!row.hasContent)
                Tag(text: StatsSummary.grouped(row.tokens), mono: true)
                Switch(on: row.enabled, action: toggle).disabled(!editable).help(Loc.string("sees.include"))
            }
            GeometryReader { proxy in
                Capsule().fill(Theme.bg).overlay(alignment: .leading) {
                    Capsule().fill(Theme.accent.opacity(row.enabled ? 0.7 : 0.25)).frame(width: max(row.hasContent ? 4 : 0, proxy.size.width * row.share))
                }
            }
            .frame(height: 5)
            if expanded && row.hasContent { TextBox(text: row.text, maxHeight: 220).padding(.top, 2) }
        }
        .padding(.vertical, 10)
        .opacity(row.enabled ? 1 : 0.55)
        .overlay(alignment: .top) { if !first { Rectangle().fill(Theme.lineSoft).frame(height: 1) } }
    }
}

/// The exact text of a part (or of the whole), in the mono face, selectable.
private struct TextBox: View {
    let text: String
    let maxHeight: CGFloat

    var body: some View {
        ScrollView {
            Text(text).font(Theme.mono(11)).foregroundStyle(Theme.muted).lineSpacing(2).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: maxHeight)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.lineSoft))
    }
}

/// The Canon segment until canon review exists: the page and what it will hold. Nothing is extracted here.
struct CanonEmptyState: View {
    var body: some View {
        VStack(spacing: Theme.s2) {
            Image(systemName: "checkmark.seal").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.faint)
            Text(Loc.string("canon.empty.title")).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text)
            Text(Loc.string("canon.empty.body")).font(Theme.fontSM()).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
