import AppKit
import FountainAppModel
import FountainCore
import SwiftUI

/// The Context tab (plan step 5, P7, mockup state `context`): what the project knows about the scene of the caret, without
/// asking anyone. Follows the caret (`ContextFollower`: rebuilt on a scene change, a new analysis or a project change,
/// never per keystroke). A section with nothing in it is not drawn. A loose script shows the Bible's empty state (Q2).
/// The "Ask the universe" field sits at the bottom, disabled until plan step 7.
struct ContextTab: View {
    let session: SessionModel
    let actions: DocumentWindowController
    @State private var peek: PeekCard?

    var body: some View {
        if !session.isProjectMember {
            ScrollView { LooseBibleState(session: session, actions: actions).padding(Theme.s3).padding(.top, Theme.s4) }
                .scrollIndicators(.never)
                .frame(maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                ScrollView {
                    Column(spacing: Theme.s3) { content }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.s3)
                }
                .scrollIndicators(.never)
                AskBar()
            }
            .frame(maxHeight: .infinity)
            .onChange(of: ContextFollower.key(of: session), initial: true) { actions.context.update(from: session) }
        }
    }

    @ViewBuilder private var content: some View {
        if let model = actions.context.model {
            header(model.scene)
            if !model.people.isEmpty { people(model) }
            if let place = model.place { location(place) }
            if !model.canon.isEmpty { canon(model.canon) }
            if !model.ideas.isEmpty { ideas(model.ideas) }
        } else {
            Text(Loc.string("inspector.noScene")).font(Theme.fontSM()).foregroundStyle(Theme.faint)
        }
    }

    // MARK: Sections

    /// `.ins-hd`: Sc. n, INT · Day, "Follows the caret", the scene's title.
    private func header(_ scene: OutlineScene) -> some View {
        Column(spacing: 8) {
            HStack(spacing: 8) {
                Tag(text: Loc.format("inspector.sceneNumber", scene.number), mono: true)
                let place = [scene.intExtLabel, scene.timeLabel].filter { !$0.isEmpty }.joined(separator: " · ")
                if !place.isEmpty { Tag(text: place) }
                Spacer(minLength: 0)
                Tag(text: Loc.string("context.follows"), dot: Theme.live)
            }
            Text(scene.title).font(Theme.fontLG(.semibold)).tracking(-0.17).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sectionHead(_ key: String, count: Int? = nil) -> some View {
        HStack(spacing: 8) {
            SmallCaps(text: Loc.string(key))
            if let count { Tag(text: "\(count)", mono: true) }
            Spacer(minLength: 0)
        }
    }

    private func people(_ model: ContextModel) -> some View {
        Column(spacing: 8) {
            sectionHead("context.inScene", count: model.people.count)
            ForEach(model.people) { person in
                PersonCard(person: person, currentPath: session.projectScriptPath, actions: actions) { open(person) }
                    .popover(isPresented: Binding(get: { peek?.id == person.sheetID && person.sheetID != nil }, set: { if !$0 { peek = nil } }), arrowEdge: .leading) {
                        if let card = peek { actions.peekCardView(card, inPopover: true) }
                    }
            }
        }
    }

    /// A click on a character with a sheet opens its peek (beside the card: the inspector is open).
    private func open(_ person: ContextModel.Person) {
        guard let id = person.sheetID else { return }
        peek = PeekModel.card(for: id, bible: session.bible, index: session.bibleIndex)
    }

    private func location(_ place: ContextModel.Place) -> some View {
        Column(spacing: 8) {
            sectionHead("context.location")
            ContextCard {
                Text(place.name).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text)
                if !place.atmosphere.isEmpty { KeyValue(label: Loc.string("context.feel")) { Text(place.atmosphere) } }
                if !place.elsewhere.isEmpty {
                    KeyValue(label: Loc.string("context.seenIn")) {
                        Column(spacing: 2) {
                            ForEach(place.elsewhere) { script in
                                LinkText(text: Loc.format("context.seenInScript", script.name, script.numbers.joined(separator: ", "))) {
                                    actions.openScene(inScript: script.path, offset: script.offset)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func canon(_ facts: [ContextModel.Fact]) -> some View {
        Column(spacing: 8) {
            sectionHead("context.canon", count: facts.count)
            ContextCard(spacing: 0) {
                ForEach(Array(facts.enumerated()), id: \.element.id) { i, fact in
                    Column(spacing: 6) {
                        Text(fact.text).font(Theme.fontSM()).foregroundStyle(Theme.text).lineSpacing(2.5)
                            .fixedSize(horizontal: false, vertical: true)
                        FlowLayout(spacing: 6) {
                            ForEach(Array(fact.sources.enumerated()), id: \.offset) { _, source in
                                if let scene = source.scene {
                                    Button { actions.openScene(inScript: scene.path, offset: scene.offset) } label: { Tag(text: scene.label, mono: true) }
                                        .buttonStyle(.hand)
                                } else {
                                    Tag(text: Loc.format("context.sourceNotFound", source.script), style: .warn)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.top, i == 0 ? -8 : 0)
                    .padding(.bottom, i == facts.count - 1 ? -8 : 0)
                    .overlay(alignment: .top) { if i > 0 { Rectangle().fill(Theme.lineSoft).frame(height: 1) } }
                }
            }
        }
    }

    private func ideas(_ ideas: [ContextModel.Idea]) -> some View {
        Column(spacing: 8) {
            sectionHead("context.ideas", count: ideas.count)
            ForEach(ideas) { idea in
                Column(spacing: 6) {
                    Text(idea.text).font(Theme.fontSM()).foregroundStyle(Theme.muted).lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                    FlowLayout(spacing: 6) {
                        Tag(text: Loc.string("context.idea." + idea.kind.rawValue), style: idea.kind == .idea ? .acc : .plain)
                        ForEach(idea.names, id: \.self) { name in Avatar(name: name) }
                    }
                }
                .padding(.leading, 10).padding(.vertical, 2)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.accentLine).frame(width: 2) }
            }
        }
    }
}

/// `.card` of the tab: sunken, soft border, 12 / 14 padding.
private struct ContextCard<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: Content

    var body: some View {
        Column(spacing: spacing) { content }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }
}

/// `.cx-kv` row: a 64 pt faint label, the value in muted XS.
private struct KeyValue<Value: View>: View {
    let label: String
    @ViewBuilder let value: Value

    var body: some View {
        KeyValueRow(labelWidth: 64, gap: 10) {
            Text(label).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            value.font(Theme.fontXS()).foregroundStyle(Theme.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// `.pj-lk`: an accent link.
private struct LinkText: View {
    let text: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(text).font(Theme.fontXS()).foregroundStyle(Theme.accent).underline(hover).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
    }
}

/// A character present: avatar and name (a click opens its peek), role, relations to the others here, last appearance in
/// another script (a click opens it there), one real line.
private struct PersonCard: View {
    let person: ContextModel.Person
    let currentPath: String?
    let actions: DocumentWindowController
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        ContextCard {
            Button(action: open) {
                HStack(spacing: 10) {
                    Avatar(name: person.name)
                    Text(person.name).font(Theme.fontSM(.semibold)).foregroundStyle(hover && person.sheetID != nil ? Theme.accent : Theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.hand)
            .disabled(person.sheetID == nil)
            .onHover { hover = $0 }
            .help(person.sheetID == nil ? "" : Loc.string("context.peekHelp"))
            if !person.role.isEmpty { KeyValue(label: Loc.string("context.role")) { Text(person.role) } }
            ForEach(Array(person.relations.enumerated()), id: \.offset) { _, relation in
                KeyValue(label: Loc.format("context.with", relation.other.capitalized)) { Text(relation.text) }
            }
            if let last = person.lastElsewhere {
                KeyValue(label: Loc.string("context.lastSeen")) {
                    LinkText(text: last.label) { actions.openScene(inScript: last.path, offset: last.offset) }
                }
            }
            if let line = person.line {
                Button { actions.openScene(inScript: line.scene.path, offset: line.scene.offset) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("“" + line.text + "”").font(.courierPrime(size: 12.5, bold: false)).foregroundStyle(Theme.text)
                            .lineSpacing(3).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        Text(line.scene.label).font(.system(size: 11.5)).foregroundStyle(Theme.faint).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10).padding(.vertical, 1)
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 2) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.hand)
                .help(line.scene.path == currentPath ? Loc.string("peek.goToScene") : Loc.format("peek.opens", line.scene.script))
            }
        }
    }
}

/// `.cx-askbar`: the "Ask the universe" field, drawn disabled until plan step 7 (nothing reaches a model, I-P8).
private struct AskBar: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").font(.system(size: Theme.iconS - 1)).foregroundStyle(Theme.accent)
            Text(Loc.string("context.ask.placeholder")).font(Theme.fontSM()).foregroundStyle(Theme.faint).lineLimit(1)
            Spacer(minLength: 0)
            Text("↩").font(Theme.mono(11)).foregroundStyle(Theme.faint)
        }
        .padding(.horizontal, 10)
        .frame(height: Theme.hL)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line, lineWidth: 1))
        .opacity(0.5)
        .help(Loc.string("context.ask.later"))
        .accessibilityLabel(Loc.string("context.ask.placeholder"))
        .padding(.horizontal, Theme.s3).padding(.top, 12).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}
