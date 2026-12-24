import AppKit
import FountainAppModel
import FountainCore
import SwiftUI
import UniformTypeIdentifiers

/// Mockup state `bible`: a full view with a 4-column gallery of large portrait cards (initials until an image is
/// dropped), Characters / Locations / Notes with counts, a search field and a dashed "New …" card. The names
/// the script uses without a sheet follow the sheets as suggestions (one click makes the sheet).
struct BibleView: View {
    let session: SessionModel
    let actions: DocumentWindowController
    @FocusState private var searchFocused: Bool

    var body: some View {
        // The bible lives in a project (Q2): a loose script shows what to do about it, not a bible.
        if !session.isProjectMember { LooseBibleState(session: session, actions: actions) } else { projectBible }
    }

    @ViewBuilder private var projectBible: some View {
        @Bindable var s = session
        // The facts come from every script of the project (this window's own text live), or from this script alone.
        let index = session.bibleIndex
        let counts = BibleModel.counts(session.bible, index)
        let cards = BibleModel.cards(session.bible, index, tab: session.bibleTab, search: session.bibleSearch)
        VStack(spacing: 0) {
            header(counts: counts, search: $s.bibleSearch)
            if session.companionBibleSheets > 0 && !session.bibleReadOnly {
                LeftoverBibleBanner(sheets: session.companionBibleSheets) { actions.mergeCompanionBible() }
            }
            switch session.bibleTab {
            case .brief: BriefPageView(session: session, actions: actions)
            case .world: WorldPageView(session: session, actions: actions)
            case .canon: CanonReviewView(session: session, actions: actions)
            case .characters, .locations, .notes:
                if cards.isEmpty && !session.bibleSearch.isEmpty {
                    QuietMessage(text: Loc.string("bible.noMatch"))
                } else {
                    gallery(cards)
                }
            }
        }
        .task(id: "\(session.projectRevision)|\(session.analysisRevision)") { await actions.canonReview.refreshSources() }
        .onAppear { ensureSelection(cards) }
        .onChange(of: session.bibleTab) { _, _ in ensureSelection(BibleModel.cards(session.bible, session.bibleIndex, tab: session.bibleTab)) }
        .onChange(of: session.bible.entries.count) { _, _ in ensureSelection(BibleModel.cards(session.bible, session.bibleIndex, tab: session.bibleTab)) }
    }

    /// Two rows (mockup `.vhead`): the title, its "Project-wide" tag and the search; then the segments and what belongs to
    /// the segment (the Brief's "Sent to the assistant" tag and "What the assistant sees" button, the World's two tags).
    private func header(counts: [BibleTab: Int], search: Binding<String>) -> some View {
        @Bindable var s = session
        return Column(spacing: Theme.s2) {
            HStack(spacing: Theme.s2) {
                Text(session.projectName.map { Loc.format("bible.title.project", $0) } ?? Loc.string("view.bible"))
                    .font(Theme.fontLG(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Tag(text: Loc.string("bible.projectWide"), symbol: "globe")
                Spacer(minLength: Theme.s2)
                // The search field is on every segment that lists something: the sheets' galleries and the canon's proposals.
                if session.bibleTab.isGallery || session.bibleTab == .canon {
                    FilterField(placeholder: Loc.string("bible.search"), text: search, focus: $searchFocused).frame(width: 220)
                }
                SheetButton(title: Loc.string("canon.extract"), symbol: "sparkles", kind: .normal) { session.bibleTab = .canon }
            }
            .frame(minHeight: Theme.hL)
            HStack(spacing: Theme.s2) {
                Segmented(
                    items: BibleTab.allCases.map {
                        .init(value: $0, title: Loc.string($0.titleKey), count: count(of: $0, counts))
                    },
                    selection: $s.bibleTab)
                Spacer(minLength: Theme.s2)
                tools
            }
        }
        .padding(.horizontal, Theme.s5).padding(.top, Theme.s4).padding(.bottom, Theme.s2)
    }

    /// Brief and World show no count of sheets; Canon counts the proposals waiting for the author.
    private func count(of tab: BibleTab, _ counts: [BibleTab: Int]) -> Int? {
        switch tab {
        case .brief, .world: return nil
        case .canon: return session.canon.proposals.items.count
        case .characters, .locations, .notes: return counts[tab] ?? 0
        }
    }

    @ViewBuilder private var tools: some View {
        switch session.bibleTab {
        case .brief:
            Tag(text: Loc.string("sees.sent"), style: .acc, symbol: "sparkles")
            SeesButton(open: session.assistantSeesOpen && session.showSheetInspector, tokens: actions.assistant.liveProjectContext()?.tokenEstimate ?? 0) {
                session.assistantSeesOpen = !(session.assistantSeesOpen && session.showSheetInspector)
                if session.assistantSeesOpen { session.showSheetInspector = true }
            }
        case .world:
            Tag(text: Loc.string("world.tag.all"))
            Tag(text: Loc.string("world.tag.home"))
        case .canon:
            Tag(text: Loc.string("canon.tag"))
        case .characters, .locations, .notes:
            EmptyView()
        }
    }

    /// The inspector always shows a sheet of the tab when there is one (the mockup opens with the first selected).
    private func ensureSelection(_ cards: [BibleCard]) {
        guard session.bibleTab.isGallery else { return }
        let entries = cards.compactMap(\.entryID)
        if let current = session.bibleSelection, entries.contains(current) { return }
        session.bibleSelection = entries.first
    }

    private func gallery(_ cards: [BibleCard]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: Theme.s3, alignment: .top)], spacing: Theme.s3) {
                ForEach(cards) { card in
                    BibleCardView(
                        card: card, selected: card.entryID != nil && card.entryID == session.bibleSelection,
                        image: card.image.flatMap { _ in thumbnail(card) }, editable: !session.bibleReadOnly,
                        select: { choose(card) },
                        pick: { pickPortrait(card) },
                        drop: { providers in dropPortrait(providers, on: card) })
                }
                if !session.bibleReadOnly && session.bibleSearch.isEmpty { AddEntryCard(tab: session.bibleTab, assistant: actions.assistant, create: create) }
            }
            .padding(.horizontal, Theme.s5).padding(.top, Theme.s2).padding(.bottom, Theme.s5)
        }
        .scrollIndicators(.automatic)
        .overlay(alignment: .bottom) {
            if session.bibleReadOnly {
                Tag(text: Loc.string("bible.readOnly"), style: .warn).padding(Theme.s3)
            }
        }
    }

    private func thumbnail(_ card: BibleCard) -> NSImage? {
        guard let name = card.image else { return nil }
        _ = session.bibleImageRevision
        return actions.document_?.bibleThumbnail(name, maxPixel: 720)
    }

    private func choose(_ card: BibleCard) {
        if let id = card.entryID { session.bibleSelection = id; session.showSheetInspector = true; return }
        guard !session.bibleReadOnly else { return }
        actions.document_?.createBibleEntry(kind: card.kind, name: card.name)
    }

    private func create(kind: BibleEntryKind, name: String) {
        actions.document_?.createBibleEntry(kind: kind, name: name)
    }

    private func pickPortrait(_ card: BibleCard) {
        guard !session.bibleReadOnly else { return }
        let id = card.entryID ?? actions.document_?.createBibleEntry(kind: card.kind, name: card.name)
        if let id { actions.choosePortrait(for: id) }
    }

    private func dropPortrait(_ providers: [NSItemProvider], on card: BibleCard) -> Bool {
        guard !session.bibleReadOnly else { return false }
        let id = card.entryID ?? actions.document_?.createBibleEntry(kind: card.kind, name: card.name)
        guard let id else { return false }
        return actions.dropPortrait(providers, entry: id)
    }
}

/// The Brief's "What the assistant sees ≈ 4.2k tokens" button: lit while the panel is open.
private struct SeesButton: View {
    let open: Bool
    let tokens: Int
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "eye").font(.system(size: Theme.iconS - 1))
                Text(Loc.string("sees.title")).font(Theme.fontSM())
                Tag(text: AssistantSeesModel.shortTokenLabel(tokens), mono: true)
            }
            .padding(.horizontal, 12).frame(height: Theme.hL)
            .foregroundStyle(open ? Theme.accent : (hover ? Theme.text : Theme.muted))
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(open ? Theme.accentTint : Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(open ? Theme.accentLine : Theme.line))
            .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
    }
}

/// A member script whose companion still holds its own bible: one click opens the merge sheet.
private struct LeftoverBibleBanner: View {
    let sheets: Int
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.merge").font(.system(size: Theme.iconS)).foregroundStyle(Theme.warn)
                Text(Loc.count("bible.banner", sheets)).font(Theme.fontSM()).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: Theme.iconS - 2)).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 14).frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(hover ? Theme.raised : Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft, lineWidth: 1))
            .overlay(alignment: .leading) {
                UnevenRoundedRectangle(topLeadingRadius: Theme.radiusLg, bottomLeadingRadius: Theme.radiusLg).fill(Theme.warn).frame(width: 2)
            }
            .contentShape(RoundedRectangle(cornerRadius: Theme.radiusLg))
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
        .padding(.horizontal, Theme.s5).padding(.bottom, Theme.s2)
    }
}

/// The Bible view of a loose script (plan Q2): no sheets, no inspector. It says where the bible lives and offers to make
/// the project; a bible the script's companion still holds moves into it. The Context tab of a loose script shows it too.
struct LooseBibleState: View {
    let session: SessionModel
    let actions: DocumentWindowController

    var body: some View {
        let hasFile = actions.document_?.fileURL != nil
        VStack(spacing: Theme.s2) {
            Image(systemName: "book.closed").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.faint)
            Text(Loc.string("bible.loose.title")).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text)
            Text(Loc.string("bible.loose.body")).font(Theme.fontSM()).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            if session.companionBibleSheets > 0 {
                Text(Loc.count("bible.loose.sheets", session.companionBibleSheets)).font(Theme.fontSM()).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            }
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

/// `.be`: portrait (4:3), name, two lines of prose, tags. Hover raises the shadow and shows the portrait button.
private struct BibleCardView: View {
    let card: BibleCard
    let selected: Bool
    let image: NSImage?
    let editable: Bool
    let select: () -> Void
    let pick: () -> Void
    let drop: ([NSItemProvider]) -> Bool
    @State private var hover = false
    @State private var targeted = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.radiusLg) }

    var body: some View {
        VStack(spacing: 0) {
            Portrait(name: card.name, image: image, initialsSize: 34)
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
                .overlay(alignment: .topTrailing) {
                    if editable {
                        OverlayButton(symbol: "photo.badge.plus", help: Loc.string(image == nil ? "bible.portrait.add" : "bible.portrait.replace"), action: pick)
                            .padding(8)
                            .opacity(hover ? 1 : 0)
                            .animation(.easeOut(duration: 0.15), value: hover)
                    }
                }
            VStack(alignment: .leading, spacing: 8) {
                Text(card.name).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(card.summary).font(Theme.fontSM()).foregroundStyle(Theme.muted).lineSpacing(2).lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
                FlowLayout(spacing: 6) {
                    if card.kind == .object || card.kind == .concept { Tag(text: Loc.string("bible.kind." + card.kind.rawValue)) }
                    if card.kind == .character || card.kind == .location { Tag(text: Loc.count("stats.scenes", card.sceneCount), mono: true) }
                    if card.isSuggestion { Tag(text: Loc.string("bible.suggested"), style: .acc) }
                    if card.orphaned { Tag(text: Loc.string("bible.orphan"), style: .warn) }
                }
                .frame(maxWidth: .infinity, minHeight: Theme.hTag, alignment: .leading)
            }
            .padding(.top, 12).padding(.horizontal, 14).padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(shape.fill(Theme.panel))
        .opacity(card.isSuggestion ? 0.78 : 1)
        .clipShape(shape)
        .overlay(shape.strokeBorder(targeted ? Theme.accent : (selected ? Theme.accentLine : (hover ? Theme.line : Theme.lineSoft)), lineWidth: 1))
        .overlay { if selected { shape.strokeBorder(Theme.accentLine, lineWidth: 1).padding(1) } }
        .shadow(hover || selected ? Theme.shadow : Theme.shadowSm)
        .contentShape(shape)
        .onHover { hover = $0 }
        .onTapGesture(perform: select)
        .handCursor()
        .onDrop(of: [.fileURL, .image], isTargeted: $targeted, perform: drop)
        .animation(.easeOut(duration: 0.15), value: hover)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(card.name)
    }
}

/// `.be.add`: the dashed tile at the end of the gallery; a click opens the name field.
private struct AddEntryCard: View {
    let tab: BibleTab
    let assistant: AssistantController
    let create: (BibleEntryKind, String) -> Void
    @State private var open = false
    @State private var hover = false

    var body: some View {
        VStack(spacing: Theme.s2) {
            Image(systemName: "plus").font(.system(size: Theme.iconL))
            Text(Loc.string("bible.new." + tab.rawValue)).font(Theme.fontSM())
            if tab == .characters { SuggestNamePill(assistant: assistant) { create(.character, $0) } }
        }
        .foregroundStyle(hover ? Theme.muted : Theme.faint)
        .frame(maxWidth: .infinity, minHeight: 260)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(hover ? Theme.accentTint : .clear))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(hover ? Theme.accentLine : Theme.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
        .contentShape(RoundedRectangle(cornerRadius: Theme.radiusLg))
        .onHover { hover = $0 }
        .onTapGesture { open = true }
        .handCursor()
        .popover(isPresented: $open, arrowEdge: .bottom) {
            NewEntryPopover(tab: tab) { kind, name in open = false; create(kind, name) }
        }
        .animation(.easeOut(duration: 0.15), value: hover)
    }
}

/// « Suggest a name »: ideas for a character that does not exist yet; a click makes the sheet. The assistant runs
/// only when the author presses Suggest.
private struct SuggestNamePill: View {
    let assistant: AssistantController
    let create: (String) -> Void
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").font(.system(size: Theme.iconS - 1))
                Text(Loc.string("bible.suggestName")).font(Theme.fontXS())
            }
            .padding(.horizontal, 12).frame(height: Theme.hS)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .help(Loc.string("bible.suggestName.help"))
        .popover(isPresented: $open, arrowEdge: .bottom) { NameIdeas(assistant: assistant) { open = false; create($0) } }
    }
}

private struct NameIdeas: View {
    let assistant: AssistantController
    let pick: (String) -> Void
    @State private var style: CharacterNameStyle = .common
    @State private var ideas: [String] = []
    @State private var running = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Segmented(
                items: CharacterNameStyle.allCases.map { .init(value: $0, title: Loc.string("assistant.names.style." + $0.rawValue)) },
                selection: $style, full: true, height: Theme.hS)
            HStack(spacing: 8) {
                SheetButton(title: Loc.string(running ? "assistant.stop" : "assistant.names.suggest"), symbol: running ? "stop.fill" : "sparkles") {
                    if running { task?.cancel(); running = false; return }
                    running = true
                    error = nil
                    task = Task {
                        do { ideas = try await assistant.newNameIdeas(style: style) } catch { if !Task.isCancelled { self.error = AssistantController.message(for: error) } }
                        running = false
                    }
                }
                if running { ProgressDot() }
            }
            if let error { Text(error).font(Theme.fontXS()).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true) }
            FlowLayout(spacing: 8) { ForEach(ideas, id: \.self) { idea in Chip(text: idea) { pick(idea) } } }
            if !ideas.isEmpty { Text(Loc.string("bible.suggestName.hint")).font(Theme.fontXS()).foregroundStyle(Theme.faint) }
        }
        .padding(14).frame(width: 300).background(Theme.panel)
    }
}

private struct NewEntryPopover: View {
    let tab: BibleTab
    let create: (BibleEntryKind, String) -> Void
    @State private var name = ""
    @State private var kind: BibleEntryKind = .object
    @FocusState private var focused: Bool

    private var resolvedKind: BibleEntryKind { tab == .notes ? kind : tab.kinds[0] }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            if tab == .notes {
                Segmented(
                    items: [BibleEntryKind.object, .concept].map { .init(value: $0, title: Loc.string("bible.kind." + $0.rawValue)) },
                    selection: $kind, full: true)
            }
            FilterFieldPlain(placeholder: Loc.string("bible.new.name"), text: $name, focus: $focused, submit: submit)
            HStack {
                Spacer()
                Button(action: submit) {
                    Text(Loc.string("bible.new.create")).font(Theme.fontSM())
                        .padding(.horizontal, 14).frame(height: Theme.hL)
                        .foregroundStyle(Theme.accent)
                        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.accentTint))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.accentLine))
                }
                .buttonStyle(.hand)
                .disabled(sanitizeBibleName(name).isEmpty)
                .opacity(sanitizeBibleName(name).isEmpty ? 0.4 : 1)
            }
        }
        .frame(width: 260).padding(Theme.s2)
        .background(Theme.panel)
        .onAppear { focused = true }
    }

    private func submit() {
        guard !sanitizeBibleName(name).isEmpty else { return }
        create(resolvedKind, name)
    }
}

/// A name field without the magnifier (`FilterField` is the search field).
struct FilterFieldPlain: View {
    let placeholder: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var submit: () -> Void = {}

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.faint))
            .textFieldStyle(.plain).font(Theme.fontSM()).foregroundStyle(Theme.text)
            .focused(focus)
            .onSubmit(submit)
            .padding(.horizontal, 10).frame(height: Theme.hL)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// The portrait (or, until one is dropped, the initials on a gradient of the name's colour).
struct Portrait: View {
    let name: String
    let image: NSImage?
    var initialsSize: CGFloat = 34

    var body: some View {
        // The picture fills the frame (cropped to 4:3), the placeholder is a gradient with the initials.
        Color.clear
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Theme.portraitGradient(name)
                        Text(Theme.initials(name)).font(.system(size: initialsSize, weight: .bold))
                            .tracking(initialsSize * 0.02).foregroundStyle(Color(hex: 0xe8edf5, opacity: 0.5))
                    }
                }
            }
            .clipped()
    }
}

/// `.ov`: the 28 px button over a picture, blurred dark.
struct OverlayButton: View {
    let symbol: String
    var help = ""
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: Theme.iconS - 1))
                .frame(width: Theme.hS, height: Theme.hS).foregroundStyle(Theme.text)
                .background(ZStack { Blur(material: .hudWindow); Theme.bg.opacity(hover ? 0.4 : 0.72) })
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
