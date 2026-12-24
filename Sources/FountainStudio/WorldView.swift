import AppKit
import FountainAppModel
import FountainCore
import SwiftUI

// Mockup state `world` (`.wd-grid`): the chronology (left) and the rules and glossary (right). The rules are edited HERE and
// nowhere else (plan I-P3); the glossary is the bible's concept sheets, read only. An event's sources are resolved against
// the CURRENT text of the cited script (I-P7) by script path + scene heading + quote, never by offsets.

/// The World page. The sources of the chronology resolve against the text of every cited script as it is NOW, read off the main
/// thread (the open script's own text is the editor's, live).
struct WorldPageView: View {
    let session: SessionModel
    let actions: DocumentWindowController
    @State private var texts: [String: String] = [:]
    @State private var composingRule = false
    @State private var newRule = ""
    @State private var composingEvent = false
    @State private var eventLabel = ""
    @State private var eventTitle = ""
    @State private var eventText = ""
    @State private var draggingRule: String?

    private var editable: Bool { !session.bibleReadOnly }

    /// What changes when a cited script does: the member paths and their modification dates.
    private var loadKey: String {
        let cited = Set(session.world.events.flatMap { $0.sources.map(\.script) })
        let scripts = (session.projectIndex?.scripts ?? []).map { "\($0.path)@\($0.modified?.timeIntervalSince1970 ?? 0)" }
        return cited.sorted().joined(separator: "|") + "#" + scripts.joined(separator: "|")
    }

    var body: some View {
        ScrollView {
            Split(ratio: 1.35, spacing: Theme.s5) {
                chronology
                Column(spacing: Theme.s5) {
                    rules
                    glossary
                }
            }
            .padding(.horizontal, Theme.s5).padding(.top, Theme.s2).padding(.bottom, Theme.s5)
        }
        .scrollIndicators(.never)
        .task(id: loadKey) { await loadTexts() }
    }

    private func loadTexts() async {
        guard let root = actions.document_?.projectSession?.layout.root else { return }
        let cited = Set(session.world.events.flatMap { $0.sources.map(\.script) })
        // A moved script is found again by its file name: read every member the cited paths could mean.
        let index = session.projectIndex ?? ProjectIndex()
        let paths = Set(cited.compactMap { WorldSources.script(of: SourceRef(script: $0, scene: "", quote: ""), in: index)?.path })
            .subtracting([session.projectScriptPath ?? ""])
        texts = await WorldSources.load(paths, root: root)
    }

    private func resolve(_ source: SourceRef) -> SourceResolution {
        let index = session.bibleIndex
        let own = session.projectScriptPath
        return WorldSources.resolve(source, in: index) { path in
            path == own ? actions.controller.text : texts[path]
        }
    }

    // MARK: Chronology

    private var chronology: some View {
        Column(spacing: Theme.s2) {
            PageHeading(title: Loc.string("world.chronology")) {
                Tag(text: Loc.string("world.storyOrder"))
                Tag(text: Loc.count("world.events", session.world.events.count), mono: true)
                Spacer(minLength: 0)
                if editable && !composingEvent { SheetButton(title: Loc.string("world.event.add"), symbol: "plus", kind: .normal, small: true) { composingEvent = true } }
            }
            if composingEvent {
                Column(spacing: 8) {
                    PlainField(placeholder: Loc.string("world.event.label.placeholder"), text: $eventLabel, submit: commitEvent)
                    PlainField(placeholder: Loc.string("world.event.title.placeholder"), text: $eventTitle, submit: commitEvent)
                    PlainField(placeholder: Loc.string("world.event.text.placeholder"), text: $eventText, submit: commitEvent)
                    HStack(spacing: 8) {
                        SheetButton(title: Loc.string("brief.add"), kind: .normal, small: true, action: commitEvent)
                        SheetButton(title: Loc.string("brief.cancel"), kind: .ghost, small: true) { resetEvent() }
                    }
                }
                .padding(.vertical, 6)
            }
            if session.world.events.isEmpty && !composingEvent {
                Text(Loc.string("world.chronology.empty")).font(Theme.fontSM()).foregroundStyle(Theme.faint).padding(.vertical, Theme.s2)
            }
            Column(spacing: 0) {
                ForEach(session.world.events, id: \.id) { event in
                    EventCard(
                        event: event, selected: session.worldSelection == event.id, resolve: resolve,
                        select: { session.worldSelection = event.id; session.showSheetInspector = true },
                        open: { path, offset in actions.openScene(inScript: path, offset: offset) },
                        missing: { session.statusMessage = Loc.string("world.source.notFound") })
                }
            }
            .padding(.leading, 26)
            .overlay(alignment: .topLeading) {
                if !session.world.events.isEmpty { Rectangle().fill(Theme.line).frame(width: 2).padding(.leading, 7).padding(.vertical, 12) }
            }
        }
    }

    private func commitEvent() {
        actions.document_?.addEvent(label: eventLabel, title: eventTitle, text: eventText)
        if let added = session.world.events.last { session.worldSelection = added.id; session.showSheetInspector = true }
        resetEvent()
    }

    private func resetEvent() { composingEvent = false; eventLabel = ""; eventTitle = ""; eventText = "" }

    // MARK: Rules

    private var rules: some View {
        Column(spacing: Theme.s2) {
            PageHeading(title: Loc.string("world.rules"), count: session.world.rules.count) {
                Tag(text: Loc.string("world.rules.hint"), truncates: true)
                Spacer(minLength: 0)
                if editable && !composingRule { SheetButton(title: Loc.string("world.rule.add"), symbol: "plus", kind: .normal, small: true) { composingRule = true } }
            }
            if session.world.rules.isEmpty && !composingRule {
                Text(Loc.string("world.rules.empty")).font(Theme.fontSM()).foregroundStyle(Theme.faint).padding(.vertical, Theme.s1)
            }
            Column(spacing: 0) {
                ForEach(Array(session.world.rules.enumerated()), id: \.element.id) { index, rule in
                    RuleRow(number: index + 1, rule: rule, editable: editable, dragging: $draggingRule, actions: actions)
                }
            }
            if composingRule {
                HStack(spacing: 8) {
                    PlainField(placeholder: Loc.string("world.rule.placeholder"), text: $newRule, submit: commitRule)
                    SheetButton(title: Loc.string("brief.add"), kind: .normal, small: true, action: commitRule)
                    SheetButton(title: Loc.string("brief.cancel"), kind: .ghost, small: true) { composingRule = false; newRule = "" }
                }
            }
        }
    }

    private func commitRule() {
        actions.document_?.addRule(newRule)
        composingRule = false
        newRule = ""
    }

    // MARK: Glossary (the concept sheets)

    private var glossary: some View {
        let terms = WorldModel.glossary(session.bible)
        return Column(spacing: Theme.s2) {
            PageHeading(title: Loc.string("world.glossary")) {
                Tag(text: Loc.string("world.glossary.hint"), truncates: true)
                Tag(text: "\(terms.count)", mono: true)
                Spacer(minLength: 0)
                Button { session.bibleTab = .notes } label: {
                    Text(Loc.string("world.glossary.open")).font(Theme.fontSM()).foregroundStyle(Theme.accent)
                }
                .buttonStyle(.handLift)
            }
            if terms.isEmpty { Text(Loc.string("world.glossary.empty")).font(Theme.fontSM()).foregroundStyle(Theme.faint) }
            Column(spacing: 0) {
                ForEach(Array(terms.enumerated()), id: \.element.id) { index, term in
                    GlossaryRow(term: term, first: index == 0) {
                        session.bibleSelection = term.id
                        session.showSheetInspector = true
                        session.bibleTab = .notes
                    }
                }
            }
        }
    }
}

/// `.wd-ev`: a dot on the line, the title and label, the text and the sources.
private struct EventCard: View {
    let event: WorldEvent
    let selected: Bool
    let resolve: (SourceRef) -> SourceResolution
    let select: () -> Void
    let open: (String, Int) -> Void
    let missing: () -> Void
    @State private var hover = false

    var body: some View {
        Column(spacing: 6) {
            HStack(spacing: 10) {
                Text(event.title.isEmpty ? Loc.string("world.event.new") : event.title).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !event.label.isEmpty { Tag(text: event.label, mono: true) }
            }
            if !event.text.isEmpty {
                Text(event.text).font(Theme.fontSM()).foregroundStyle(Theme.muted).lineSpacing(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            if !event.sources.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(Array(event.sources.enumerated()), id: \.offset) { _, source in SourceChip(source: source, resolution: resolve(source), open: open, missing: missing) }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(selected || hover ? Theme.panel : .clear))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(selected ? Theme.accentLine : .clear))
        .overlay(alignment: .topLeading) {
            Circle().fill(selected ? Theme.accent : Theme.bg).frame(width: 12, height: 12)
                .overlay(Circle().strokeBorder(selected ? Theme.accent : Theme.faint, lineWidth: 2))
                .offset(x: -24, y: 18)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: select)
        .handCursor()
    }
}

/// A citation chip: "The Last Signal · Sc. 9". Resolved, a click opens the script at the scene; not found, it is dimmed,
/// says so, and stays in the file.
struct SourceChip: View {
    let source: SourceRef
    let resolution: SourceResolution
    let open: (String, Int) -> Void
    let missing: () -> Void

    var body: some View {
        let name = ProjectIndex.displayName(of: source.script)
        Button {
            switch resolution {
            case .found(let path, let offset, _): open(path, offset)
            case .notFound: missing()
            }
        } label: {
            switch resolution {
            case .found(_, _, let scene):
                Tag(text: "\(name) · " + Loc.format("world.source.scene", scene), mono: true)
            case .notFound:
                Tag(text: "\(name) · \(source.scene)", mono: true, detail: Loc.string("world.source.notFound.short")).opacity(0.5)
            }
        }
        .buttonStyle(.handLift)
        .help(Loc.string(resolution == .notFound ? "world.source.notFound" : "world.source.open"))
    }
}

/// A rule: its number, its text; on hover a pencil (edit in place) and a remove button. Dragged to reorder.
private struct RuleRow: View {
    let number: Int
    let rule: WorldRule
    let editable: Bool
    @Binding var dragging: String?
    let actions: DocumentWindowController
    @State private var hover = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.faint).frame(width: 26, alignment: .leading)
            if editing {
                TextField("", text: $draft, prompt: Text(Loc.string("world.rule.placeholder")).foregroundStyle(Theme.faint), axis: .vertical)
                    .textFieldStyle(.plain).font(Theme.fontMD()).foregroundStyle(Theme.text).lineSpacing(3).focused($focused)
                    .onSubmit(commit)
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, now in if !now && editing { commit() } }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.sunken))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            } else {
                Text(rule.text).font(Theme.fontMD()).foregroundStyle(Theme.text).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onTapGesture(count: 2) { beginEditing() }
            }
            if editable && !editing {
                HStack(spacing: 2) {
                    IconButton(symbol: "pencil", help: Loc.string("world.rule.edit"), bare: true, action: beginEditing)
                    RowRemoveButton(help: Loc.string("world.rule.remove")) { actions.document_?.deleteRule(rule.id) }
                }
                .opacity(hover ? 1 : 0)
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(hover && !editing ? Theme.panel : .clear))
        .overlay(alignment: .top) { if number > 1 { Rectangle().fill(Theme.lineSoft).frame(height: 1) } }
        .onHover { hover = $0 }
        .reorderable(id: rule.id, enabled: editable && !editing, dragging: $dragging) { from, to in actions.document_?.moveRule(from, onto: to) }
    }

    private func beginEditing() {
        draft = rule.text
        editing = true
        focused = true
    }

    private func commit() {
        guard editing else { return }
        editing = false
        if draft != rule.text { actions.document_?.setRule(rule.id, text: draft) }
    }
}

/// `.wd-gl`: a term (a concept sheet) and its definition; read only here, a click opens the sheet in Bible › Notes.
private struct GlossaryRow: View {
    let term: BibleEntry
    let first: Bool
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        let definition = WorldModel.definition(of: term)
        KeyValueRow(labelWidth: 120, gap: 14) {
            Text(term.name).font(Theme.fontSM(.semibold)).foregroundStyle(hover ? Theme.accent : Theme.text)
            Text(definition.isEmpty ? Loc.string("world.glossary.noDefinition") : definition).font(Theme.fontSM())
                .foregroundStyle(definition.isEmpty ? Theme.faint : Theme.muted).lineSpacing(2)
                .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.lineSoft))
        }
        .padding(.vertical, 10)
        .overlay(alignment: .top) { if !first { Rectangle().fill(Theme.lineSoft).frame(height: 1) } }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: open)
        .handCursor()
    }
}

/// Mockup pane `event` (the World segment's inspector): the selected event, edited in place.
struct EventInspector: View {
    let session: SessionModel
    let actions: DocumentWindowController
    @State private var texts: [String: String] = [:]

    private var editable: Bool { !session.bibleReadOnly }

    var body: some View {
        let event = session.worldSelection.flatMap { id in session.world.events.first { $0.id == id } }
        ScrollView {
            Column(spacing: Theme.s3) {
                if let event {
                    detail(event).id(event.id)
                } else {
                    Text(Loc.string("world.event.none")).font(Theme.fontSM()).foregroundStyle(Theme.faint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.s3)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
        .task(id: event?.sources.map(\.script).joined(separator: "|") ?? "") {
            guard let root = actions.document_?.projectSession?.layout.root, let event else { return }
            let index = session.projectIndex ?? ProjectIndex()
            let paths = Set(event.sources.compactMap { WorldSources.script(of: $0, in: index)?.path }).subtracting([session.projectScriptPath ?? ""])
            texts = await WorldSources.load(paths, root: root)
        }
    }

    @ViewBuilder private func detail(_ event: WorldEvent) -> some View {
        Column(spacing: Theme.s3) {
            CommitField(value: event.label, placeholder: Loc.string("world.event.label.placeholder"), font: Theme.fontXS(), multiline: false, editable: editable, inset: 0) {
                actions.document_?.setEvent(event.id, label: $0)
            }
            CommitField(value: event.title, placeholder: Loc.string("world.event.title.placeholder"), font: Theme.fontLG(.semibold), multiline: false, editable: editable, inset: 0) {
                actions.document_?.setEvent(event.id, title: $0)
            }
            Column(spacing: 6) {
                Text(Loc.string("world.event.text")).font(Theme.fontXS()).foregroundStyle(Theme.muted)
                CommitField(value: event.text, placeholder: Loc.string("bible.field.placeholder"), font: Theme.fontSM(), multiline: true, editable: editable, inset: 10) {
                    actions.document_?.setEvent(event.id, text: $0)
                }
                .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
            }
            if !event.sources.isEmpty {
                Column(spacing: 6) {
                    Text(Loc.string("world.event.shownIn")).font(Theme.fontXS()).foregroundStyle(Theme.muted)
                    ForEach(Array(event.sources.enumerated()), id: \.offset) { index, source in
                        SourceCard(
                            source: source, resolution: resolve(source), editable: editable,
                            open: { path, offset in actions.openScene(inScript: path, offset: offset) },
                            remove: { actions.document_?.removeEventSource(event.id, at: index) })
                    }
                }
            }
            who(event)
            if editable {
                SheetButton(title: Loc.string("world.event.remove"), kind: .normal) {
                    actions.document_?.deleteEvent(event.id)
                    session.worldSelection = nil
                }
            }
        }
    }

    private func resolve(_ source: SourceRef) -> SourceResolution {
        let own = session.projectScriptPath
        return WorldSources.resolve(source, in: session.bibleIndex) { path in path == own ? actions.controller.text : texts[path] }
    }

    private func who(_ event: WorldEvent) -> some View {
        let tags = WorldModel.tags(of: event, in: session.bible)
        let unused = session.bible.canonicallyOrdered().entries.filter { entry in !event.sheets.contains(entry.id) }
        return Column(spacing: 6) {
            Text(Loc.string("world.event.who")).font(Theme.fontXS()).foregroundStyle(Theme.muted)
            Column(spacing: 0) {
                ForEach(tags) { tag in
                    HStack(spacing: 10) {
                        Avatar(name: tag.name ?? "?", size: 22)
                        Text(tag.name ?? Loc.string("world.sheet.gone")).font(Theme.fontSM()).foregroundStyle(tag.isDangling ? Theme.faint : Theme.text).lineLimit(1)
                        Spacer(minLength: 0)
                        if editable { RowRemoveButton(help: Loc.string("world.event.sheet.remove")) { actions.document_?.removeEventSheet(event.id, sheet: tag.id) } }
                    }
                    .opacity(tag.isDangling ? 0.5 : 1)
                    .frame(minHeight: 36)
                    .onTapGesture { if !tag.isDangling { session.bibleSelection = tag.id; session.bibleTab = BibleTab(kind: tag.kind ?? .character) } }
                }
                if editable && !unused.isEmpty {
                    Menu {
                        ForEach(unused, id: \.id) { entry in Button(entry.name) { actions.document_?.addEventSheet(event.id, sheet: entry.id) } }
                    } label: {
                        Text(Loc.string("world.event.addSheet")).font(Theme.fontSM()).foregroundStyle(Theme.muted)
                    }
                    .menuStyle(.borderlessButton).fixedSize().frame(minHeight: 32)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
        }
    }
}

/// `.pj-cite` in the event inspector: script · scene and the quote; dimmed with "Source not found" when it does not resolve.
private struct SourceCard: View {
    let source: SourceRef
    let resolution: SourceResolution
    let editable: Bool
    let open: (String, Int) -> Void
    let remove: () -> Void
    @State private var hover = false

    var body: some View {
        let name = ProjectIndex.displayName(of: source.script)
        Column(spacing: 4) {
            HStack(spacing: 6) {
                Text(name).font(Theme.fontXS(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                switch resolution {
                case .found(_, _, let scene): Text("· " + Loc.format("world.source.scene", scene)).font(Theme.fontXS()).foregroundStyle(Theme.faint)
                case .notFound: Text("· " + source.scene).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
                }
                Spacer(minLength: 0)
                if editable { RowRemoveButton(help: Loc.string("world.source.remove"), action: remove).opacity(hover ? 1 : 0) }
                Image(systemName: "arrow.up.right").font(.system(size: 10)).foregroundStyle(Theme.faint)
            }
            Text(resolution == .notFound ? Loc.string("world.source.notFound") : "“\(source.quote)”")
                .font(resolution == .notFound ? Theme.fontXS() : Theme.mono(Theme.fontXSSize))
                .foregroundStyle(resolution == .notFound ? Theme.warn : Theme.muted).lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
        .opacity(resolution == .notFound ? 0.6 : 1)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { if case .found(let path, let offset, _) = resolution { open(path, offset) } }
        .handCursor()
    }
}
