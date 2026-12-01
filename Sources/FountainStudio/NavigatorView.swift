import FountainAppModel
import SwiftUI

/// Left navigator (272): filter, Scenes / Characters / Locations. Rows have a colour bar and a name, no icons.
struct NavigatorView: View {
    let session: SessionModel
    let actions: DocumentWindowController
    @FocusState private var filterFocused: Bool

    var body: some View {
        @Bindable var s = session
        VStack(spacing: 0) {
            VStack(spacing: Theme.s2) {
                // A project's script: the project block first (a loose script's navigator is unchanged).
                if let name = session.projectName { ProjectBlock(session: session, actions: actions, name: name) }
                FilterField(placeholder: Loc.string(session.navigatorTab.filterKey), text: $s.navigatorFilter, hint: "⌘⇧O", focus: $filterFocused)
                Segmented(
                    items: NavigatorTab.allCases.map { .init(value: $0, title: Loc.string($0.titleKey)) },
                    selection: $s.navigatorTab, full: true)
            }
            .padding(.horizontal, Theme.s3).padding(.top, Theme.s3).padding(.bottom, Theme.s2)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    switch session.navigatorTab {
                    case .scenes: ScenesList(session: session, actions: actions)
                    case .characters:
                        ForEach(session.visibleCharacters) { c in
                            NameRow(name: c.name, bar: Theme.avatarColour(c.name), meta: "\(c.speeches)") { actions.goTo(offset: c.firstOffset) }
                        }
                    case .locations:
                        ForEach(session.visibleLocations) { l in
                            NameRow(name: l.name, bar: l.mixed ? Theme.violet : Theme.accent, meta: "\(l.count)") { actions.goTo(offset: l.firstOffset) }
                        }
                    }
                }
                .padding(.leading, 11).padding(.trailing, 20).padding(.bottom, Theme.s3)  // (the mockup's rows end 20 pt before the edge: the scroller's gutter)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxHeight: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1) }
        .onChange(of: session.filterFocusRequest) { _, _ in filterFocused = true }
    }
}

private struct ScenesList: View {
    let session: SessionModel
    let actions: DocumentWindowController

    var body: some View {
        let current = session.currentSceneIndex
        ForEach(session.visibleItems) { item in
            switch item {
            case .section(let sec):
                HStack(spacing: 8) {
                    Text(sec.title.uppercased()).font(Theme.fontXS(.semibold)).tracking(0.72).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
                    Text(sec.synopsis).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).padding(.top, Theme.s3).padding(.bottom, 6)
                .contentShape(Rectangle())
                .onTapGesture { actions.goTo(offset: sec.offset) }
                .handCursor()
            case .scene(let sc):
                SceneRow(scene: sc, current: sc.index == current) { actions.goTo(offset: sc.offset) }
            }
        }
    }
}

struct SceneRow: View {
    let scene: OutlineScene
    let current: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Text(scene.number).font(Theme.mono(Theme.fontXSSize)).foregroundStyle(current ? Theme.accent : Theme.faint)
                    .frame(width: 26, alignment: .trailing)
                RoundedRectangle(cornerRadius: 3).fill(Theme.sceneColour(scene.colour)).frame(width: 3, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(scene.title).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                    Text(scene.synopsis).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(scene.length).font(Theme.mono(11)).foregroundStyle(Theme.faint)
            }
            .padding(.leading, 6).padding(.trailing, 8)
            .frame(height: Theme.rowH)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(current ? Theme.accentTint : (hover ? Theme.raised : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
    }
}

private struct NameRow: View {
    let name: String
    let bar: Color
    let meta: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 3).fill(bar).frame(width: 3, height: 22)
                Text(name).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 0)
                Text(meta).font(Theme.mono(11)).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 8).frame(height: 44)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(hover ? Theme.raised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
    }
}
