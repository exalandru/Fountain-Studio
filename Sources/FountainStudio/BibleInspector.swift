import AppKit
import FountainAppModel
import FountainCore
import SwiftUI

/// The inspector of the Bible (mockup pane `entry`): portrait, name, tags, "Also called", the prose fields of the
/// kind, and "Appears in" (computed from the parse; a click goes to the scene). No tabs.
struct BibleInspector: View {
    let session: SessionModel
    let actions: DocumentWindowController

    var body: some View {
        // The pages of the project have their own inspector; the sheets' segments show the selected sheet.
        switch session.bibleTab {
        case .brief:
            if session.assistantSeesOpen && session.isProjectMember { AssistantSeesPanel(session: session, actions: actions) } else { quiet }
        case .world: EventInspector(session: session, actions: actions)
        case .canon, .characters, .locations, .notes: sheetInspector
        }
    }

    private var quiet: some View {
        Color.clear.frame(maxHeight: .infinity).background(Theme.panel).overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
    }

    private var sheetInspector: some View {
        let entry = session.bibleSelection.flatMap { id in session.bible.entries.first { $0.id == id } }
        return ScrollView {
            Column(spacing: Theme.s3) {
                if let entry {
                    EntryDetail(entry: entry, session: session, actions: actions).id(entry.id)
                } else {
                    Text(Loc.string("bible.inspector.none")).font(Theme.fontSM()).foregroundStyle(Theme.faint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.s3)
        }
        // Never shown: with a legacy always-visible scroller the content width flips between "overflows" and "fits"
        // by the scroller's width, the text re-wraps and the layout never settles (the window stops responding).
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
    }
}

private struct EntryDetail: View {
    let entry: BibleEntry
    let session: SessionModel
    let actions: DocumentWindowController
    @State private var targeted = false
    @State private var newAlias = ""
    @FocusState private var aliasFocused: Bool

    private var editable: Bool { !session.bibleReadOnly }
    /// The scenes of the sheet, grouped by script (one group for a loose script).
    private var groups: [BibleScriptAppearances] { BibleModel.appearances(of: entry, in: session.bibleIndex) }

    var body: some View {
        let groups = groups
        let list = groups.flatMap(\.appearances)
        let image = entry.image.flatMap { name -> NSImage? in
            _ = session.bibleImageRevision
            return actions.document_?.bibleThumbnail(name, maxPixel: 1_000)
        }
        Column(spacing: Theme.s3) {
            // `.portrait`: 4:3, radius-lg, the replace button at the top right (the remove button beside it).
            Portrait(name: entry.name, image: image, initialsSize: 48)
                .aspectRatio(session.bibleTab == .canon ? 21.0 / 8.0 : 4.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusLg))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(targeted ? Theme.accent : .clear, lineWidth: 2))
                .overlay(alignment: .topTrailing) {
                    if editable {
                        HStack(spacing: 6) {
                            if entry.image != nil {
                                OverlayButton(symbol: "xmark", help: Loc.string("bible.portrait.remove")) { actions.document_?.removeBiblePortrait(entry.id) }
                            }
                            OverlayButton(symbol: "photo.badge.plus", help: Loc.string(entry.image == nil ? "bible.portrait.add" : "bible.portrait.replace")) {
                                actions.choosePortrait(for: entry.id)
                            }
                        }
                        .padding(10)
                    }
                }
                .onDrop(of: [.fileURL, .image], isTargeted: $targeted) { providers in
                    editable && actions.dropPortrait(providers, entry: entry.id)
                }

            Column(spacing: 8) {
                // Canon segment (mockup `.ins-hd`): the sheet being filled.
                if session.bibleTab == .canon { Tag(text: Loc.string("canon.inspector.filling")) }
                CommitField(value: entry.name, placeholder: Loc.string("bible.new.name"), font: Theme.fontLG(.semibold), multiline: false, editable: editable, inset: 0) {
                    actions.document_?.renameBibleEntry(entry.id, to: $0)
                }
                FlowLayout(spacing: 6) {
                    Tag(text: Loc.string("bible.kind." + entry.kind.rawValue), style: .acc)
                    if entry.kind == .character || entry.kind == .location {
                        Tag(text: Loc.count("stats.scenes", list.count), mono: true)
                    }
                    if entry.kind == .character {
                        Tag(text: Loc.count("inspector.lines", list.reduce(0) { $0 + $1.lines }), mono: true)
                    }
                    if BibleModel.isOrphan(entry, session.bibleIndex) {
                        Tag(text: Loc.string(session.isProjectMember ? "bible.orphan.project" : "bible.orphan"), style: .warn)
                    }
                }
            }

            // Aliases and prose fields: `.kv`, a 96 px label column and the value. (Not a `Grid`: with the vertical
            // text fields it sizes its cells exponentially and the window stops responding.)
            Column(spacing: 10) {
                KeyValueRow(gap: 12) {
                    label("bible.alsoCalled").padding(.top, 4)
                    aliases
                }
                ForEach(entry.kind.fields, id: \.self) { field in
                    KeyValueRow(gap: 6) {
                        label("bible.field." + field).padding(.top, 5)
                        CommitField(
                            value: entry.fields[field] ?? "", placeholder: Loc.string("bible.field.placeholder"), font: Theme.fontSM(),
                            multiline: true, editable: editable
                        ) { actions.document_?.setBibleField(entry.id, field: field, text: $0) }
                    }
                }
            }

            if entry.kind == .character {
                ReadingVoiceSection(entry: entry, session: session, actions: actions, scripts: groups.filter { $0.appearances.contains { $0.lines > 0 } }.count)
            }

            if session.bibleTab == .canon { CanonCallouts(canon: actions.canonReview) }

            if entry.kind == .character { RelationsSection(entry: entry, session: session, actions: actions) }

            // Objects and notions have no counterpart in the parse: nothing to derive, so no list.
            if entry.kind == .character || entry.kind == .location { Column(spacing: 0) {
                Text(Loc.string("bible.appearsIn")).font(Theme.fontXS()).foregroundStyle(Theme.muted).padding(.bottom, 6)
                Column(spacing: 0) {
                    if list.isEmpty {
                        Text(Loc.string(session.isProjectMember ? "bible.noAppearances.project" : "bible.noAppearances")).font(Theme.fontSM()).foregroundStyle(Theme.faint)
                            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    }
                    ForEach(groups) { group in
                        // A project's scenes are grouped under the name of their script; a loose script has no header.
                        if session.isProjectMember {
                            Text(group.name).font(Theme.fontXS(.semibold)).foregroundStyle(Theme.muted).lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).padding(.top, 4)
                        }
                        ForEach(group.appearances) { a in
                            AppearanceRow(appearance: a) { actions.openScene(inScript: group.path, offset: a.offset) }
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
            } }

            CanonSection(entry: entry, session: session, actions: actions)

            if editable { DraftButton(entry: entry, assistant: actions.assistant) }

            if editable {
                Button { actions.document_?.deleteBibleEntry(entry.id) } label: {
                    Text(Loc.string("bible.delete")).font(Theme.fontSM())
                        .foregroundStyle(Theme.down)
                        .padding(.horizontal, 14).frame(height: Theme.hL)
                        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.handLift)
            }
        }
    }

    private func label(_ key: String) -> some View {
        Text(Loc.string(key)).font(Theme.fontXS()).foregroundStyle(Theme.muted).frame(width: 96, alignment: .leading)
    }

    private var aliases: some View {
        FlowLayout(spacing: 6) {
            ForEach(entry.aliases, id: \.self) { alias in
                HStack(spacing: 6) {
                    Text(alias).font(Theme.fontXS()).lineLimit(1)
                    if editable {
                        Button { actions.document_?.removeBibleAlias(entry.id, alias) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(.handLift)
                        .help(Loc.string("bible.alias.remove"))
                    }
                }
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 9).frame(height: Theme.hTag)
                .background(Capsule().fill(Theme.raised))
            }
            if editable {
                TextField("", text: $newAlias, prompt: Text(Loc.string("bible.alias.add")).foregroundStyle(Theme.faint))
                    .textFieldStyle(.plain).font(Theme.fontXS()).foregroundStyle(Theme.text)
                    .focused($aliasFocused)
                    .onSubmit {
                        actions.document_?.addBibleAlias(entry.id, newAlias)
                        newAlias = ""
                        aliasFocused = true
                    }
                    .padding(.horizontal, 9).frame(width: 110, height: Theme.hTag)
                    .background(Capsule().strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// « Draft the empty fields »: the assistant writes only what the screenplay establishes, only into empty fields.
private struct DraftButton: View {
    let entry: BibleEntry
    let assistant: AssistantController

    var body: some View {
        let run = assistant.bibleDrafts[entry.id] ?? AssistantController.Run()
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                SheetButton(
                    title: Loc.string(run.running ? "assistant.stop" : "bible.draft"), symbol: run.running ? "stop.fill" : "sparkles",
                    kind: .normal
                ) { run.running ? assistant.cancelDraft(entry.id) : assistant.draftBible(entry.id) }
                if run.running {
                    ProgressDot()
                    Text(Loc.format("bible.drafting", entry.name)).font(Theme.fontXS()).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            if let error = run.error { Text(error).font(Theme.fontXS()).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// `.li` of the "Appears in" card: colour bar, `number · title`, length.
private struct AppearanceRow: View {
    let appearance: BibleAppearance
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 3).fill(Theme.sceneColour(appearance.colour)).frame(width: 3, height: 20)
            Text("\(appearance.number) · \(appearance.title)").font(Theme.fontSM()).foregroundStyle(hover ? Theme.accent : Theme.text)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Text(appearance.length).font(Theme.mono(11)).foregroundStyle(Theme.faint)
        }
        .frame(minHeight: 36)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: open)
        .handCursor()
        .help(Loc.string("bible.openInScript"))
    }
}

/// A text value edited in place and committed when the field loses the focus or on Return: one undo step per
/// edit, not per keystroke. The plain look of the mockup's values; a field background appears on hover and focus.
struct CommitField: View {
    let value: String
    let placeholder: String
    let font: Font
    let multiline: Bool
    let editable: Bool
    /// Horizontal padding inside the field background (the value rows pull their label closer by the same amount).
    var inset: CGFloat = 6
    let commit: (String) -> Void
    @State private var text: String
    @State private var hover = false
    @FocusState private var focused: Bool

    init(value: String, placeholder: String, font: Font, multiline: Bool, editable: Bool, inset: CGFloat = 6, commit: @escaping (String) -> Void) {
        self.inset = inset
        self.value = value
        self.placeholder = placeholder
        self.font = font
        self.multiline = multiline
        self.editable = editable
        self.commit = commit
        _text = State(initialValue: value)
    }

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.faint), axis: multiline ? .vertical : .horizontal)
            .textFieldStyle(.plain).font(font).foregroundStyle(Theme.text).lineSpacing(multiline ? 3 : 0)
            .focused($focused)
            .disabled(!editable)
            .onSubmit(flush)
            .padding(.horizontal, inset).padding(.vertical, multiline ? 4 : 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(focused ? Theme.sunken : (hover && editable ? Theme.sunken.opacity(0.7) : .clear)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focused ? Theme.line : .clear))
            .onHover { hover = $0 }
            .onChange(of: focused) { _, now in if !now { flush() } }
            .onChange(of: value) { _, new in if !focused { text = new } }
            .onDisappear(perform: flush)
    }

    private func flush() {
        guard text != value else { return }
        commit(text)
    }
}


/// Mockup "Relationships": the sheets this one is linked to, each with a short text (stored on the sheet in `bible.json`,
/// `relations`). Add (pick another sheet), edit the text, remove: one undo step each, on the PROJECT's undo manager.
private struct RelationsSection: View {
    let entry: BibleEntry
    let session: SessionModel
    let actions: DocumentWindowController

    private var editable: Bool { !session.bibleReadOnly }

    var body: some View {
        let others = session.bible.canonicallyOrdered().entries.filter { other in
            other.id != entry.id && !entry.relations.contains { $0.target == other.id }
        }
        Column(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "link").font(.system(size: 10)).foregroundStyle(Theme.muted)
                Text(Loc.string("relation.title")).font(Theme.fontXS()).foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                if editable && !others.isEmpty {
                    Menu {
                        ForEach(others, id: \.id) { other in
                            Button(other.name) { actions.document_?.addRelation(entry.id, to: other.id) }
                        }
                    } label: {
                        Image(systemName: "plus").font(.system(size: Theme.iconS - 2)).foregroundStyle(Theme.muted)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(Loc.string("relation.add"))
                }
            }
            if !entry.relations.isEmpty {
                Column(spacing: 0) {
                    ForEach(entry.relations, id: \.target) { relation in
                        RelationRow(entry: entry, relation: relation, session: session, actions: actions, editable: editable)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
            }
        }
    }
}

/// One relationship: a colour bar, the other sheet's name (a click selects it), the text; remove shows on hover. A target
/// that no sheet has any more is dimmed and says so; the relation stays until the author removes it.
private struct RelationRow: View {
    let entry: BibleEntry
    let relation: BibleRelation
    let session: SessionModel
    let actions: DocumentWindowController
    let editable: Bool
    @State private var hover = false

    var body: some View {
        let other = session.bible.entries.first { $0.id == relation.target }
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(Theme.avatarColour(other?.name ?? "?")).frame(width: 3).padding(.vertical, 2)
            Column(spacing: 1) {
                Text(other?.name ?? Loc.string("relation.gone")).font(Theme.fontSM(.semibold)).foregroundStyle(other == nil ? Theme.faint : Theme.text).lineLimit(1)
                    .onTapGesture { if let other { session.bibleSelection = other.id; session.bibleTab = BibleTab(kind: other.kind) } }
                CommitField(value: relation.text, placeholder: Loc.string("relation.placeholder"), font: Theme.fontXS(), multiline: true, editable: editable, inset: 0) {
                    actions.document_?.setRelation(entry.id, to: relation.target, text: $0)
                }
            }
            if editable { RowRemoveButton(help: Loc.string("relation.remove")) { actions.document_?.removeRelation(entry.id, to: relation.target) }.opacity(hover ? 1 : 0) }
        }
        .padding(.vertical, 6)
        .opacity(other == nil ? 0.6 : 1)
        .onHover { hover = $0 }
    }
}
