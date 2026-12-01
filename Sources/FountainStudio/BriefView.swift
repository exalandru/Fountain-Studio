import AppKit
import FountainAppModel
import FountainCore
import SwiftUI
import UniformTypeIdentifiers

// Mockup state `brief` (`.br-grid`): the Brief page of the Bible's first segment. Every field is edited in place and
// committed as ONE undo step of the PROJECT's undo manager (`FountainDocument+Brief`); World rules are NOT here (plan I-P3):
// the page only shows how many there are and a link to World.

/// Two columns of fixed proportion, laid out by explicit widths (a `Grid` or flexible `HStack` around vertical text fields
/// sizes its cells exponentially: see `BibleInspector`).
struct Split: Layout {
    var ratio: CGFloat = 1
    var spacing: CGFloat = Theme.s5

    private func widths(_ total: CGFloat, count: Int) -> [CGFloat] {
        guard count > 1 else { return [total] }
        let usable = max(0, total - spacing)
        let first = usable * ratio / (ratio + 1)
        return [first, usable - first]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let columns = widths(width, count: subviews.count)
        var height: CGFloat = 0
        for (s, w) in zip(subviews, columns) { height = max(height, s.sizeThatFits(ProposedViewSize(width: w, height: nil)).height) }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = widths(bounds.width, count: subviews.count)
        var x = bounds.minX
        for (s, w) in zip(subviews, columns) {
            let h = s.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            s.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: w, height: h))
            x += w + spacing
        }
    }
}

/// `.hh`: a section label with its optional count tag and trailing controls.
struct PageHeading<Trailing: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            SmallCaps(text: title).lineLimit(1).fixedSize()
            if let count { Tag(text: "\(count)", mono: true) }
            Spacer(minLength: 8)
            trailing()
        }
        .frame(minHeight: Theme.hS)
    }
}

/// Reorders by drag: the row being dragged is remembered by the parent, the drop calls `move(dragged, onto: target)`.
struct ReorderDrop: DropDelegate {
    let target: String
    @Binding var dragging: String?
    let move: (String, String) -> Void

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        defer { dragging = nil }
        guard let from = dragging, from != target else { return false }
        move(from, target)
        return true
    }
}

extension View {
    /// Makes the view draggable as row `id` of a reorderable list, unless `enabled` is false (a field being edited).
    @ViewBuilder func reorderable(id: String, enabled: Bool, dragging: Binding<String?>, move: @escaping (String, String) -> Void) -> some View {
        if enabled {
            self.onDrag { dragging.wrappedValue = id; return NSItemProvider(object: id as NSString) }
                .onDrop(of: [.text], delegate: ReorderDrop(target: id, dragging: dragging, move: move))
        } else {
            self
        }
    }
}

/// A one-line text field of the page's own style (the composers).
struct PlainField: View {
    let placeholder: String
    @Binding var text: String
    var width: CGFloat?
    var mono = false
    var submit: () -> Void = {}

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.faint))
            .textFieldStyle(.plain).font(mono ? Theme.mono(Theme.fontXSSize) : Theme.fontSM()).foregroundStyle(Theme.text)
            .onSubmit(submit)
            .padding(.horizontal, 10).frame(width: width, height: Theme.hL)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// A small x that appears with the row's hover.
struct RowRemoveButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.handLift)
        .help(help)
        .accessibilityLabel(help)
    }
}

struct BriefPageView: View {
    let session: SessionModel
    let actions: DocumentWindowController

    private var editable: Bool { !session.bibleReadOnly }

    var body: some View {
        let page = BriefPage(manifest: session.manifest, world: session.world, index: session.projectIndex)
        ScrollView {
            Split(ratio: 1.55, spacing: Theme.s5) {
                Column(spacing: Theme.s5) {
                    LoglineSection(page: page, editable: editable, actions: actions)
                    CollectionsSection(page: page, editable: editable, actions: actions)
                    ThemesSection(page: page, editable: editable, actions: actions)
                    WorldRulesLink(count: page.worldRuleCount) { session.bibleTab = page.worldLink }
                }
                Column(spacing: Theme.s5) {
                    ToneSection(page: page, editable: editable, actions: actions)
                    ReferencesSection(page: page, editable: editable, actions: actions)
                    MoodSection(page: page, session: session, editable: editable, actions: actions)
                }
            }
            .padding(.horizontal, Theme.s5).padding(.top, Theme.s2).padding(.bottom, Theme.s5)
        }
        .scrollIndicators(.never)
    }
}

private struct LoglineSection: View {
    let page: BriefPage
    let editable: Bool
    let actions: DocumentWindowController

    var body: some View {
        Column(spacing: 12) {
            PageHeading(title: Loc.string("brief.logline")) { EmptyView() }
            CommitField(
                value: page.logline, placeholder: Loc.string("brief.logline.placeholder"), font: .system(size: 22, weight: .medium),
                multiline: true, editable: editable, inset: 14
            ) { actions.document_?.setLogline($0) }
            // The hover background reaches past the column (the mockup's `.br-ed`), the text stays on its edge.
            .padding(.horizontal, -14)
        }
    }
}

private struct CollectionsSection: View {
    let page: BriefPage
    let editable: Bool
    let actions: DocumentWindowController

    var body: some View {
        Column(spacing: 12) {
            PageHeading(title: Loc.string("brief.collections")) { EmptyView() }
            if page.collections.isEmpty {
                Text(Loc.string("brief.noCollections")).font(Theme.fontSM()).foregroundStyle(Theme.faint)
            }
            // One block per collection of the membership, two to a row.
            let rows = stride(from: 0, to: page.collections.count, by: 2).map { Array(page.collections[$0..<min($0 + 2, page.collections.count)]) }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Split(ratio: 1, spacing: 12) {
                    ForEach(row) { collection in CollectionCard(collection: collection, editable: editable, actions: actions) }
                }
            }
        }
    }
}

/// `.br-col-note`: colour dot, name, format tag, the note.
private struct CollectionCard: View {
    let collection: BriefCollection
    let editable: Bool
    let actions: DocumentWindowController

    var body: some View {
        Column(spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(Color(hex: collection.colour)).frame(width: 8, height: 8)
                Text(collection.name).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 6)
                CommitField(
                    value: collection.format, placeholder: Loc.string("brief.collection.format"), font: Theme.fontXS(), multiline: false,
                    editable: editable, inset: 8
                ) { actions.document_?.setCollectionFormat(collection.name, format: $0) }
                .frame(width: 96)
            }
            CommitField(
                value: collection.note, placeholder: Loc.string("brief.collection.note"), font: Theme.fontSM(), multiline: true,
                editable: editable, inset: 0
            ) { actions.document_?.setCollectionNote(collection.name, note: $0) }
        }
        .padding(.top, 14).padding(.horizontal, 16).padding(.bottom, 16)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }
}

private struct ThemesSection: View {
    let page: BriefPage
    let editable: Bool
    let actions: DocumentWindowController
    @State private var dragging: String?
    @State private var composing = false
    @State private var title = ""
    @State private var text = ""

    var body: some View {
        Column(spacing: 12) {
            PageHeading(title: Loc.string("brief.themes")) {
                if editable && !composing { SheetButton(title: Loc.string("brief.theme.add"), symbol: "plus", kind: .ghost, small: true) { composing = true } }
            }
            Column(spacing: 0) {
                ForEach(Array(page.themes.enumerated()), id: \.offset) { index, theme in
                    ThemeRow(index: index, theme: theme, editable: editable, actions: actions)
                        .reorderable(id: "\(index)", enabled: editable, dragging: $dragging) { from, to in
                            if let f = Int(from), let t = Int(to) { actions.document_?.moveTheme(from: f, to: t) }
                        }
                }
            }
            if composing {
                HStack(alignment: .top, spacing: 10) {
                    PlainField(placeholder: Loc.string("brief.theme.title"), text: $title, width: 180, submit: commit)
                    PlainField(placeholder: Loc.string("brief.theme.text"), text: $text, submit: commit)
                    SheetButton(title: Loc.string("brief.add"), kind: .normal, small: true, action: commit)
                    SheetButton(title: Loc.string("brief.cancel"), kind: .ghost, small: true) { reset() }
                }
            }
        }
    }

    private func commit() {
        actions.document_?.addTheme(title: title, text: text)
        reset()
    }

    private func reset() { composing = false; title = ""; text = "" }
}

/// `.br-theme`: a 200 px title and the text; a handle (drag) and a remove button appear on hover.
private struct ThemeRow: View {
    let index: Int
    let theme: BriefTheme
    let editable: Bool
    let actions: DocumentWindowController
    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "line.3.horizontal").font(.system(size: 10)).foregroundStyle(Theme.faint)
                .frame(width: 14).opacity(hover && editable ? 1 : 0)
            CommitField(value: theme.title, placeholder: Loc.string("brief.theme.title"), font: Theme.fontMD(.semibold), multiline: false, editable: editable, inset: 4) {
                actions.document_?.setTheme(at: index, title: $0, text: theme.text)
            }
            .frame(width: 190)
            CommitField(value: theme.text, placeholder: Loc.string("brief.theme.text"), font: Theme.fontSM(), multiline: true, editable: editable, inset: 4) {
                actions.document_?.setTheme(at: index, title: theme.title, text: $0)
            }
            if editable { RowRemoveButton(help: Loc.string("brief.theme.remove")) { actions.document_?.removeTheme(at: index) }.opacity(hover ? 1 : 0) }
        }
        .padding(.vertical, 6)
        .overlay(alignment: .top) { if index > 0 { Rectangle().fill(Theme.lineSoft).frame(height: 1) } }
        .onHover { hover = $0 }
    }
}

/// `.mg-link`: the World rules are a count and a link, never an editor.
struct WorldRulesLink: View {
    let count: Int
    let open: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            SmallCaps(text: Loc.string("brief.worldRules"))
            Tag(text: "\(count)", mono: true)
            Text(Loc.string("brief.worldRules.hint")).font(Theme.fontXS()).foregroundStyle(Theme.faint)
            Spacer(minLength: 8)
            SheetButton(title: Loc.string("brief.worldRules.open"), symbol: "arrow.right", kind: .ghost, small: true, action: open)
        }
        .padding(.horizontal, 16).frame(minHeight: 48)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }
}

private struct ToneSection: View {
    let page: BriefPage
    let editable: Bool
    let actions: DocumentWindowController
    @State private var composing = false
    @State private var keyword = ""
    @FocusState private var focused: Bool

    var body: some View {
        Column(spacing: 12) {
            PageHeading(title: Loc.string("brief.tone")) { EmptyView() }
            FlowLayout(spacing: 8) {
                ForEach(page.toneKeywords, id: \.self) { word in
                    HStack(spacing: 6) {
                        Text(word).font(Theme.fontXS()).lineLimit(1)
                        if editable {
                            Button { actions.document_?.removeTone(word) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                                .buttonStyle(.handLift).help(Loc.string("brief.tone.remove"))
                        }
                    }
                    .foregroundStyle(Theme.accent).padding(.horizontal, 9).frame(height: Theme.hTag)
                    .background(Capsule().fill(Theme.accentTint))
                }
                if editable {
                    if composing {
                        TextField("", text: $keyword, prompt: Text(Loc.string("brief.tone.add")).foregroundStyle(Theme.faint))
                            .textFieldStyle(.plain).font(Theme.fontXS()).foregroundStyle(Theme.text).focused($focused)
                            .onSubmit { commit(); focused = true }
                            .onChange(of: focused) { _, now in if !now { commit(); composing = false } }
                            .padding(.horizontal, 9).frame(width: 120, height: Theme.hTag)
                            .background(Capsule().strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                    } else {
                        SheetButton(title: Loc.string("brief.tone.add"), symbol: "plus", kind: .ghost, small: true) { composing = true; focused = true }
                    }
                }
            }
        }
    }

    private func commit() {
        let word = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        keyword = ""
        if !word.isEmpty { actions.document_?.addTone(word) }
    }
}

private struct ReferencesSection: View {
    let page: BriefPage
    let editable: Bool
    let actions: DocumentWindowController
    @State private var composing = false
    @State private var title = ""
    @State private var year = ""
    @State private var note = ""

    var body: some View {
        Column(spacing: 12) {
            PageHeading(title: Loc.string("brief.references"), count: page.references.count) {
                if editable && !composing { SheetButton(title: Loc.string("brief.reference.add"), symbol: "plus", kind: .ghost, small: true) { composing = true } }
            }
            Column(spacing: 0) {
                ForEach(Array(page.references.enumerated()), id: \.offset) { index, reference in
                    ReferenceRow(index: index, reference: reference, editable: editable, actions: actions)
                }
            }
            if composing {
                Column(spacing: 8) {
                    HStack(spacing: 8) {
                        PlainField(placeholder: Loc.string("brief.reference.title"), text: $title, submit: commit)
                        PlainField(placeholder: Loc.string("brief.reference.year"), text: $year, width: 72, mono: true, submit: commit)
                    }
                    PlainField(placeholder: Loc.string("brief.reference.note"), text: $note, submit: commit)
                    HStack(spacing: 8) {
                        SheetButton(title: Loc.string("brief.add"), kind: .normal, small: true, action: commit)
                        SheetButton(title: Loc.string("brief.cancel"), kind: .ghost, small: true) { reset() }
                    }
                }
            }
        }
    }

    private func commit() {
        actions.document_?.addReference(title: title, year: year, note: note)
        reset()
    }

    private func reset() { composing = false; title = ""; year = ""; note = "" }
}

/// A reference: title and note on the left, the year (mono) on the right; the row's remove button shows on hover.
private struct ReferenceRow: View {
    let index: Int
    let reference: BriefReference
    let editable: Bool
    let actions: DocumentWindowController
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Column(spacing: 0) {
                CommitField(value: reference.title, placeholder: Loc.string("brief.reference.title"), font: Theme.fontSM(.medium), multiline: false, editable: editable, inset: 4) {
                    actions.document_?.setReference(at: index, title: $0, year: reference.year, note: reference.note)
                }
                CommitField(value: reference.note, placeholder: Loc.string("brief.reference.note"), font: Theme.fontXS(), multiline: false, editable: editable, inset: 4) {
                    actions.document_?.setReference(at: index, title: reference.title, year: reference.year, note: $0)
                }
            }
            CommitField(value: reference.year, placeholder: Loc.string("brief.reference.year"), font: Theme.mono(Theme.fontXSSize), multiline: false, editable: editable, inset: 4) {
                actions.document_?.setReference(at: index, title: reference.title, year: $0, note: reference.note)
            }
            .frame(width: 64)
            if editable { RowRemoveButton(help: Loc.string("brief.reference.remove")) { actions.document_?.removeReference(at: index) }.opacity(hover ? 1 : 0) }
        }
        .padding(.vertical, 5).frame(minHeight: 44)
        .overlay(alignment: .top) { if index > 0 { Rectangle().fill(Theme.lineSoft).frame(height: 1) } }
        .onHover { hover = $0 }
    }
}

private struct MoodSection: View {
    let page: BriefPage
    let session: SessionModel
    let editable: Bool
    let actions: DocumentWindowController
    @State private var targeted = false

    var body: some View {
        Column(spacing: 12) {
            PageHeading(title: Loc.string("brief.mood"), count: page.moodImages.count) { EmptyView() }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(page.moodImages, id: \.self) { name in
                    MoodTile(name: name, image: thumbnail(name), editable: editable) { actions.document_?.removeMoodImage(name) }
                }
                if editable { AddMoodTile(targeted: targeted) { actions.chooseMoodImage() } }
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $targeted) { providers in editable && actions.dropMoodImage(providers) }
        }
    }

    private func thumbnail(_ name: String) -> NSImage? {
        _ = session.bibleImageRevision
        return actions.document_?.moodThumbnail(name, maxPixel: 480)
    }
}

/// `.br-mood .t`: a 4:3 tile; the remove button shows on hover.
private struct MoodTile: View {
    let name: String
    let image: NSImage?
    let editable: Bool
    let remove: () -> Void
    @State private var hover = false

    var body: some View {
        Color.clear
            .aspectRatio(4.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image { Image(nsImage: image).resizable().scaledToFill() } else { Theme.sunken }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(hover ? Theme.line : Theme.lineSoft))
            .overlay(alignment: .topTrailing) {
                if editable { OverlayButton(symbol: "xmark", help: Loc.string("brief.mood.remove"), action: remove).padding(6).opacity(hover ? 1 : 0) }
            }
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.15), value: hover)
    }
}

private struct AddMoodTile: View {
    let targeted: Bool
    let choose: () -> Void
    @State private var hover = false

    var body: some View {
        Color.clear
            .aspectRatio(4.0 / 3.0, contentMode: .fit)
            .overlay { Image(systemName: "photo.badge.plus").font(.system(size: Theme.iconL)).foregroundStyle(hover ? Theme.muted : Theme.faint) }
            .background(RoundedRectangle(cornerRadius: 10).fill(hover || targeted ? Theme.accentTint : .clear))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(hover || targeted ? Theme.accentLine : Theme.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .onHover { hover = $0 }
            .onTapGesture(perform: choose)
            .handCursor()
            .help(Loc.string("brief.mood.add"))
            .accessibilityLabel(Loc.string("brief.mood.add"))
            .accessibilityAddTraits(.isButton)
    }
}
