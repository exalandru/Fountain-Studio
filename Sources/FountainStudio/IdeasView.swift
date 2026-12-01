import AppKit
import FountainAppModel
import FountainCore
import SwiftUI

/// Card and column frames in the board's content space (kept out of observed state: scrolling must not re-render the board).
private struct IdeaFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}

@MainActor
private final class IdeaFrameBox {
    var frames: [String: CGRect] = [:]
}

private struct IdeaDrag: Equatable {
    var id: String
    var translation: CGSize
    var target: IdeaTarget?
}

private struct IdeaTarget: Equatable {
    var kind: IdeaKind
    var slot: IdeaSlot
}

/// The tag colour of a kind (mockup `kindTag`): Idea accent, What-if violet, Question warn.
struct IdeaKindTag: View {
    let kind: IdeaKind

    var body: some View {
        Text(Loc.string(kind.titleKey)).font(Theme.fontXS()).lineLimit(1)
            .padding(.horizontal, 9).frame(height: Theme.hTag)
            .foregroundStyle(colour)
            .background(Capsule().fill(tint))
            .fixedSize()
    }

    private var colour: Color { kind == .idea ? Theme.accent : (kind == .whatIf ? Theme.violet : Theme.warn) }
    private var tint: Color { kind == .idea ? Theme.accentTint : (kind == .whatIf ? Theme.violet.opacity(0.16) : Theme.warnTint) }
}

/// `colTag` of the mockup: a tag with the collection's 3 × 10 bar in its colour.
struct CollectionTag: View {
    let name: String
    let colour: UInt32

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(Color(hex: colour)).frame(width: 3, height: 10)
            Text(name).font(Theme.fontXS()).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 9).frame(height: Theme.hTag)
        .foregroundStyle(Theme.muted)
        .background(Capsule().fill(Theme.raised))
        .fixedSize()
    }
}

/// Mockup state `ideas`: three columns (idea / what-if / question) of free cards tagged with sheets and a collection. A card is
/// an idea, not script: it enters the script only through "→ Scene", the bible only through "→ Bible note". Cards are dragged
/// within a column (order) and across columns (the kind changes); every edit is one step of the project's undo manager.
struct IdeasView: View {
    let session: SessionModel
    let actions: DocumentWindowController
    @State private var drag: IdeaDrag?
    @State private var box = IdeaFrameBox()

    private var ideas: IdeasController { actions.ideasBoard }

    var body: some View {
        if !session.isProjectMember {
            LooseIdeasState(session: session, actions: actions)
        } else {
            board
        }
    }

    @ViewBuilder private var board: some View {
        @Bindable var s = session
        let columns = ideas.columns()
        VStack(spacing: 0) {
            ViewHeader(title: Loc.string("view.ideas"), tags: [Loc.count("ideas.cards", IdeasBoard.count(session.ideas, filter: .all)), Loc.string("ideas.notInScript")]) {
                Segmented(
                    items: IdeaKindFilter.allCases.map { .init(value: $0, title: Loc.string("ideas.filter." + $0.rawValue)) },
                    selection: $s.ideasKindFilter)
                if !ideas.collections.isEmpty {
                    Segmented(
                        items: [Segmented<String?>.Item(value: nil, title: Loc.string("ideas.collection.all"))]
                            + ideas.collections.map { .init(value: Optional($0), title: $0) },
                        selection: $s.ideasCollection)
                }
                SheetButton(title: Loc.string("ideas.new.idea"), symbol: "plus", kind: .primary, disabled: !ideas.canEdit) { ideas.beginDraft(.idea) }
            }
            ScrollView {
                HStack(alignment: .top, spacing: Theme.s3) {
                    ForEach(columns, id: \.kind) { column in IdeaColumn(kind: column.kind, cards: column.cards, view: self) }
                }
                .padding(.horizontal, Theme.s5).padding(.top, Theme.s2).padding(.bottom, Theme.s5)
                .coordinateSpace(name: "ideas")
                .onPreferenceChange(IdeaFrames.self) { frames in MainActor.assumeIsolated { box.frames = frames } }
                .overlay(alignment: .topLeading) { indicator }
            }
            .scrollIndicators(.automatic)
        }
        .onAppear { ideas.ensureSelection() }
        .onChange(of: session.ideas.cards.map(\.id)) { _, _ in ideas.ensureSelection() }
        .onChange(of: session.ideasKindFilter) { _, _ in ideas.ensureSelection() }
        .onChange(of: session.ideasCollection) { _, _ in ideas.ensureSelection() }
        .task(id: "\(session.projectRevision)|\(session.analysisRevision)") { await ideas.refreshSources() }
    }

    // MARK: Drag

    fileprivate func dragChanged(_ id: String, _ value: DragGesture.Value) {
        drag = IdeaDrag(id: id, translation: value.translation, target: target(at: value.location, dragging: id))
    }

    fileprivate func dragEnded(_ id: String) {
        defer { drag = nil }
        guard let target = drag?.target, drag?.id == id else { return }
        ideas.move(id, to: target.kind, slot: target.slot)
    }

    private func target(at point: CGPoint, dragging id: String) -> IdeaTarget? {
        var columnFrames: [IdeaKind: CGRect] = [:]
        var cardFrames: [IdeaKind: [(id: String, rect: CGRect)]] = [:]
        for column in ideas.columns() {
            if let frame = box.frames["column-" + column.kind.rawValue] { columnFrames[column.kind] = frame }
            cardFrames[column.kind] = column.cards.compactMap { card in box.frames[card.id].map { (card.id, $0) } }
        }
        guard let hit = IdeasBoard.dropTarget(at: point, columns: columnFrames, cards: cardFrames, dragging: id) else { return nil }
        return IdeaTarget(kind: hit.kind, slot: hit.slot)
    }

    @ViewBuilder private var indicator: some View {
        if let target = drag?.target, let column = box.frames["column-" + target.kind.rawValue] {
            let y: CGFloat? = {
                switch target.slot {
                case .before(let id): return box.frames[id].map { $0.minY - Theme.s3 / 2 }
                case .after(let id): return box.frames[id].map { $0.maxY + Theme.s3 / 2 }
                case .end:
                    let last = ideas.columns().first { $0.kind == target.kind }?.cards.last { $0.id != drag?.id }
                    return last.flatMap { box.frames[$0.id] }.map { $0.maxY + Theme.s3 / 2 } ?? column.minY + 24
                }
            }()
            if let y {
                Capsule().fill(Theme.accent).frame(width: column.width, height: 3)
                    .shadow(color: Theme.accent.opacity(0.6), radius: 6)
                    .offset(x: column.minX, y: y - 1.5)
                    .allowsHitTesting(false)
            }
        }
    }

    fileprivate func offset(of id: String) -> CGSize { drag?.id == id ? (drag?.translation ?? .zero) : .zero }
    fileprivate func isLifted(_ id: String) -> Bool { drag?.id == id }
}

/// One column: its kind and count, a "+", the cards, the draft being written, the dashed "New …" tile.
private struct IdeaColumn: View {
    let kind: IdeaKind
    let cards: [IdeaCard]
    let view: IdeasView

    private var ideas: IdeasController { view.actions.ideasBoard }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            HStack(spacing: 8) {
                IdeaKindTag(kind: kind)
                Tag(text: "\(cards.count)", mono: true)
                Spacer(minLength: 0)
                IconButton(symbol: "plus", help: Loc.string("ideas.new." + kind.rawValue), bare: true, disabled: !ideas.canEdit) { ideas.beginDraft(kind) }
            }
            ForEach(cards, id: \.id) { card in
                IdeaCardView(card: card, view: view)
                    .offset(view.offset(of: card.id))
                    .zIndex(view.isLifted(card.id) ? 1 : 0)
                    .background(GeometryReader { g in Color.clear.preference(key: IdeaFrames.self, value: [card.id: g.frame(in: .named("ideas"))]) })
                    .gesture(
                        DragGesture(minimumDistance: 4, coordinateSpace: .named("ideas"))
                            .onChanged { v in if ideas.canEdit, ideas.editingID != card.id { view.dragChanged(card.id, v) } }
                            .onEnded { _ in view.dragEnded(card.id) })
            }
            if ideas.draftKind == kind { IdeaDraftCard(kind: kind, ideas: ideas) }
            AddIdeaTile(kind: kind, disabled: !ideas.canEdit) { ideas.beginDraft(kind) }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .background(GeometryReader { g in Color.clear.preference(key: IdeaFrames.self, value: ["column-" + kind.rawValue: g.frame(in: .named("ideas"))]) })
    }
}

/// `.id-c`: kind tag, the text (15.5, line 1.5), the sheets' avatars and the collection's tag; hover or selection shows
/// → Scene and → Bible note. Click selects; double click (or the menu) edits in place.
private struct IdeaCardView: View {
    let card: IdeaCard
    let view: IdeasView
    @State private var hover = false
    @State private var tagging = false
    @FocusState private var focused: Bool

    private var ideas: IdeasController { view.actions.ideasBoard }
    private var session: SessionModel { view.session }
    private var selected: Bool { session.ideasSelection == card.id }
    private var editing: Bool { ideas.editingID == card.id }
    private var lifted: Bool { view.isLifted(card.id) }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.radiusLg) }

    var body: some View {
        @Bindable var c = ideas
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                IdeaKindTag(kind: card.kind)
                Spacer(minLength: 0)
            }
            .frame(minHeight: Theme.hTag)
            if editing {
                TextField("", text: $c.editText, prompt: Text(Loc.string("ideas.placeholder")).foregroundStyle(Theme.faint), axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 15.5)).lineSpacing(5).foregroundStyle(Theme.text)
                    .focused($focused)
                    .onSubmit { ideas.commitEdit() }
                    .onExitCommand { ideas.cancelEdit() }
                    .onAppear { focused = true }
                    .onChange(of: focused) { _, now in if !now { ideas.commitEdit() } }
            } else {
                Text(card.text.isEmpty ? Loc.string("ideas.placeholder") : card.text).font(.system(size: 15.5)).lineSpacing(5)
                    .foregroundStyle(card.text.isEmpty ? Theme.faint : Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(.top, 16).padding(.horizontal, 18).padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Theme.panel))
        .overlay(alignment: .topTrailing) { actionsRow.padding(12).opacity((hover || selected) && !lifted && !editing ? 1 : 0).animation(.easeOut(duration: 0.15), value: hover) }
        .overlay(shape.strokeBorder(selected ? Theme.accentLine : (hover || lifted ? Theme.line : Theme.lineSoft), lineWidth: 1))
        .overlay { if selected { shape.strokeBorder(Theme.accentLine, lineWidth: 1).padding(1) } }
        .shadow(lifted ? Theme.shadowLg : (hover || selected ? Theme.shadow : Theme.shadowSm))
        .scaleEffect(lifted ? 1.02 : 1)
        .opacity(lifted ? 0.92 : 1)
        .contentShape(shape)
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { ideas.beginEdit(card) }
        .onTapGesture { ideas.select(card.id) }
        .handCursor()
        .contextMenu {
            Button(Loc.string("ideas.edit")) { ideas.beginEdit(card) }.disabled(!ideas.canEdit)
            Button(Loc.string("ideas.delete")) { ideas.delete(card.id) }.disabled(!ideas.canEdit)
        }
        .animation(.easeOut(duration: 0.15), value: hover)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(card.text)
    }

    /// `.hov`: → Scene, → Bible note.
    private var actionsRow: some View {
        HStack(spacing: 6) {
            SheetButton(title: Loc.string("ideas.toScene"), symbol: "arrow.right", small: true) { ideas.toScene(card.id) }
                .disabled(!ideas.canInsertScene || card.text.isEmpty)
                .help(Loc.string(ideas.canInsertScene ? "ideas.toScene.help" : "ideas.toScene.disabled"))
            SheetButton(title: Loc.string("ideas.toNote"), symbol: "arrow.right", small: true) { ideas.toBibleNote(card.id) }
                .disabled(!ideas.canEdit || IdeaEdits.noteName(of: card).isEmpty)
                .help(Loc.string("ideas.toNote.help"))
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            HStack(spacing: -5) {
                ForEach(card.sheets.compactMap(ideas.sheetName), id: \.self) { Avatar(name: $0, size: 22, ring: Theme.panel) }
            }
            Spacer(minLength: 0)
            if let collection = card.collection {
                CollectionTag(name: collection, colour: CollectionPalette.rgb(of: collection, in: ideas.collections))
            }
            Button { tagging = true } label: {
                Image(systemName: "tag").font(.system(size: Theme.iconS - 3))
                    .frame(width: Theme.hTag, height: Theme.hTag).foregroundStyle(Theme.faint)
                    .background(Circle().fill(Theme.raised.opacity(hover || selected ? 1 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.hand)
            .opacity(hover || selected || tagging ? 1 : 0)
            .disabled(!ideas.canEdit)
            .help(Loc.string("ideas.tags.help"))
            .popover(isPresented: $tagging, arrowEdge: .bottom) { IdeaTagPicker(card: card, ideas: ideas, session: session) }
        }
        .frame(minHeight: Theme.hTag)
    }
}

/// A card being written in a column: becomes a card when committed with some text (↩), nothing when it is empty or cancelled (esc).
private struct IdeaDraftCard: View {
    let kind: IdeaKind
    let ideas: IdeasController
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var c = ideas
        let shape = RoundedRectangle(cornerRadius: Theme.radiusLg)
        VStack(alignment: .leading, spacing: 12) {
            IdeaKindTag(kind: kind)
            TextField("", text: $c.draftText, prompt: Text(Loc.string("ideas.placeholder")).foregroundStyle(Theme.faint), axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 15.5)).lineSpacing(5).foregroundStyle(Theme.text)
                .focused($focused)
                .onSubmit { ideas.commitDraft() }
                .onExitCommand { ideas.cancelDraft() }
                .onAppear { focused = true }
                .onChange(of: focused) { _, now in if !now { ideas.commitDraft() } }
        }
        .padding(.top, 16).padding(.horizontal, 18).padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Theme.panel))
        .overlay(shape.strokeBorder(Theme.accentLine, lineWidth: 1))
        .shadow(Theme.shadow)
    }
}

/// `.id-c.add`: the dashed tile at the end of a column.
private struct AddIdeaTile: View {
    let kind: IdeaKind
    let disabled: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: Theme.iconS - 1))
                Text(Loc.string("ideas.new." + kind.rawValue)).font(Theme.fontSM())
            }
            .foregroundStyle(hover ? Theme.muted : Theme.faint)
            .frame(maxWidth: .infinity, minHeight: 120)
            .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(hover ? Theme.accentTint : .clear))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(hover ? Theme.accentLine : Theme.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .contentShape(RoundedRectangle(cornerRadius: Theme.radiusLg))
        }
        .buttonStyle(.hand)
        .disabled(disabled)
        .onHover { hover = $0 }
    }
}

/// The tags of a card: the sheets of the bible (folded search) and the collection (from the membership, in its colour).
private struct IdeaTagPicker: View {
    let card: IdeaCard
    let ideas: IdeasController
    let session: SessionModel
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let sheets = session.bible.entries.filter { query.isEmpty || foldedIncludes($0.name + " " + $0.aliases.joined(separator: " "), query) }
        // The card as it is now (a toggle edits the file; this popover stays open).
        let current = ideas.card(card.id) ?? card
        VStack(alignment: .leading, spacing: Theme.s2) {
            FilterField(placeholder: Loc.string("ideas.tags.search"), text: $query, focus: $focused)
            ScrollView {
                Column(spacing: 2) {
                    SmallCaps(text: Loc.string("ideas.tags.sheets")).padding(.vertical, 4)
                    if sheets.isEmpty { Text(Loc.string("ideas.tags.noSheet")).font(Theme.fontSM()).foregroundStyle(Theme.faint).padding(.vertical, 6) }
                    ForEach(sheets, id: \.id) { sheet in
                        let on = current.sheets.contains(sheet.id)
                        PickRow(on: on, action: { ideas.toggleSheet(card.id, sheet: sheet.id) }) {
                            Avatar(name: sheet.name, size: 22)
                            Text(sheet.name).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(Loc.string("bible.kind." + sheet.kind.rawValue)).font(Theme.fontXS()).foregroundStyle(Theme.faint)
                        }
                    }
                    if query.isEmpty {
                        SmallCaps(text: Loc.string("ideas.tags.collection")).padding(.top, Theme.s2).padding(.bottom, 4)
                        PickRow(on: current.collection == nil, action: { ideas.setCollection(card.id, nil) }) {
                            Text(Loc.string("ideas.tags.noCollection")).font(Theme.fontSM()).foregroundStyle(Theme.muted)
                            Spacer(minLength: 0)
                        }
                        ForEach(ideas.collections, id: \.self) { name in
                            PickRow(on: current.collection == name, action: { ideas.setCollection(card.id, name) }) {
                                RoundedRectangle(cornerRadius: 3).fill(Color(hex: CollectionPalette.rgb(of: name, in: ideas.collections))).frame(width: 3, height: 14)
                                Text(name).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 300)
        }
        .frame(width: 280).padding(Theme.s2)
        .background(Theme.panel)
        .onAppear { focused = true }
    }
}

private struct PickRow<Content: View>: View {
    let on: Bool
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                content
                Image(systemName: "checkmark").font(.system(size: Theme.iconS - 2, weight: .semibold)).foregroundStyle(Theme.accent).opacity(on ? 1 : 0)
            }
            .padding(.horizontal, 8).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Theme.raised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
    }
}

/// The Ideas view of a loose script (the 3b empty state adapted): where ideas live, and the project to make.
struct LooseIdeasState: View {
    let session: SessionModel
    let actions: DocumentWindowController

    var body: some View {
        let hasFile = actions.document_?.fileURL != nil
        VStack(spacing: Theme.s2) {
            Image(systemName: "lightbulb").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.faint)
            Text(Loc.string("ideas.loose.title")).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text)
            Text(Loc.string("ideas.loose.body")).font(Theme.fontSM()).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            SheetButton(title: Loc.string("bible.loose.create"), symbol: "folder.badge.plus", kind: .primary, disabled: !hasFile) {
                actions.createProjectHere()
            }
            .padding(.top, Theme.s1)
            if !hasFile { Text(Loc.string("bible.loose.unsaved")).font(Theme.fontXS()).foregroundStyle(Theme.faint) }
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
