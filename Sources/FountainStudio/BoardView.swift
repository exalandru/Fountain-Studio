import FountainAppModel
import FountainCore
import SwiftUI

/// Card frames in the board's content space, collected from the cards on screen (lazy: only the realised
/// ones). Kept out of observed state: scrolling must not re-render the board.
private struct CardFrames: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

@MainActor
private final class FrameBox {
    var frames: [Int: CGRect] = [:]
}

struct BoardDrag: Equatable {
    var scene: Int
    var translation: CGSize
    var target: DropTarget?
    var actOf: [Int]
}

/// Mockup state `board`: scene cards grouped by act / location / character. The board never stores the
/// order; a drop asks the editor for one text edit (I4).
struct BoardView: View {
    let session: SessionModel
    let actions: DocumentWindowController
    @State private var drag: BoardDrag?
    @State private var box = FrameBox()
    @State private var filterOpen = false
    @FocusState private var filterFocused: Bool

    var body: some View {
        @Bindable var s = session
        let analysis = session.analysis
        let groups = BoardModel.groups(analysis, by: session.boardGrouping, filter: session.boardFilter)
        VStack(spacing: 0) {
            ViewHeader(title: Loc.string("view.board"), tags: headerTags(analysis, groups)) {
                ViewLabel(text: Loc.string("board.colour"))
                    .padding(.trailing, 2)
                Segmented(
                    items: [SceneColourMode.intExt, .timeOfDay, .none].map { .init(value: $0, title: Loc.string("board.colour." + $0.rawValue)) },
                    selection: $s.colourMode)
                Segmented(
                    items: BoardGrouping.allCases.map { .init(value: $0, title: Loc.string($0.titleKey)) },
                    selection: $s.boardGrouping)
                filterButton
            }
            if analysis.scenes.isEmpty {
                QuietMessage(text: Loc.string("board.empty"))
            } else if groups.isEmpty {
                QuietMessage(text: Loc.string("board.noMatch"))
            } else {
                cards(groups, analysis)
            }
        }
    }

    private func headerTags(_ analysis: ScriptAnalysis, _ groups: [BoardGroup]) -> [String] {
        var tags = [Loc.count("stats.scenes", analysis.scenes.count)]
        switch session.boardGrouping {
        case .act: tags.append(Loc.count("board.acts", groups.filter { $0.id != "act-none" }.count))
        case .location: tags.append(Loc.count("board.locations", groups.count))
        case .character: tags.append(Loc.count("stats.characters", groups.count))
        }
        return tags
    }

    private var filterButton: some View {
        let active = !session.boardFilter.isEmpty
        return Button { filterOpen.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease").font(.system(size: Theme.iconS - 1))
                Text(Loc.string("board.filter")).font(Theme.fontSM())
            }
            .padding(.horizontal, 14).frame(height: Theme.hL)
            .foregroundStyle(active ? Theme.accent : Theme.text)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(active ? Theme.accentTint : Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(active ? Theme.accentLine : Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.handLift)
        .popover(isPresented: $filterOpen, arrowEdge: .bottom) {
            @Bindable var s = session
            FilterField(placeholder: Loc.string("board.filter.placeholder"), text: $s.boardFilter, focus: $filterFocused)
                .frame(width: 280).padding(Theme.s2)
                .background(Theme.panel)
                .onAppear { filterFocused = true }
                .onSubmit { filterOpen = false }
        }
    }

    // MARK: Cards

    private func cards(_ groups: [BoardGroup], _ analysis: ScriptAnalysis) -> some View {
        let current = session.currentSceneIndex
        let reorder = session.boardGrouping.allowsReorder && session.boardFilter.isEmpty
        let showHeaders = !(groups.count == 1 && groups[0].title.isEmpty)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.s4) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: Theme.s2) {
                        if showHeaders { groupHeader(group) }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: Theme.s3)], spacing: Theme.s3) {
                            ForEach(group.sceneIndexes, id: \.self) { i in
                                card(analysis.scenes[i], current: current, reorder: reorder, analysis: analysis)
                            }
                            if session.boardGrouping == .act { NewSceneCard() }
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.s5).padding(.top, Theme.s2).padding(.bottom, Theme.s5)
            .coordinateSpace(name: "board")
            .onPreferenceChange(CardFrames.self) { frames in MainActor.assumeIsolated { box.frames = frames } }
            .overlay(alignment: .topLeading) { indicator }
        }
        .scrollIndicators(.automatic)
    }

    private func groupHeader(_ group: BoardGroup) -> some View {
        HStack(spacing: Theme.s2) {
            Text(group.title.isEmpty ? Loc.string("board.noAct") : group.title)
                .font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
            if !group.synopsis.isEmpty {
                Text(group.synopsis).font(Theme.fontSM()).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Tag(text: Loc.count("stats.scenes", group.sceneIndexes.count), mono: true)
        }
    }

    @ViewBuilder private var indicator: some View {
        if let target = drag?.target {
            let r = target.frame.rect
            let x = target.side == .leading ? r.minX - Theme.s3 / 2 : r.maxX + Theme.s3 / 2
            Capsule().fill(Theme.accent).frame(width: 3, height: r.height)
                .shadow(color: Theme.accent.opacity(0.6), radius: 6)
                .offset(x: x - 1.5, y: r.minY)
                .allowsHitTesting(false)
        }
    }

    private func card(_ scene: OutlineScene, current: Int?, reorder: Bool, analysis: ScriptAnalysis) -> some View {
        let dragged = drag?.scene == scene.index
        return BoardCard(scene: scene, selected: scene.index == current, lifted: dragged,
            open: { actions.goTo(offset: scene.offset) })
            .offset(dragged ? (drag?.translation ?? .zero) : .zero)
            .zIndex(dragged ? 1 : 0)
            .background(GeometryReader { g in
                Color.clear.preference(key: CardFrames.self, value: [scene.index: g.frame(in: .named("board"))])
            })
            .onTapGesture(count: 2) { actions.goTo(offset: scene.offset) }
            .onTapGesture { actions.selectScene(offset: scene.offset) }
            .handCursor()
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named("board"))
                    .onChanged { v in if reorder { dragChanged(scene.index, v, analysis) } }
                    .onEnded { v in if reorder { dragEnded(scene.index, v, analysis) } })
    }

    private func dragChanged(_ index: Int, _ v: DragGesture.Value, _ analysis: ScriptAnalysis) {
        let actOf = drag?.actOf ?? BoardModel.actOfScene(analysis)
        let frames = box.frames.map { DropFrame(scene: $0.key, rect: $0.value) }
        let target = BoardModel.dropTarget(at: v.location, frames: frames, dragging: index, actOf: actOf)
        drag = BoardDrag(scene: index, translation: v.translation, target: target, actOf: actOf)
    }

    private func dragEnded(_ index: Int, _ v: DragGesture.Value, _ analysis: ScriptAnalysis) {
        defer { drag = nil }
        guard let target = drag?.target, drag?.scene == index else { return }
        let scenes = analysis.scenes
        guard scenes.indices.contains(index), scenes.indices.contains(target.slot.sceneIndex) else { return }
        let after: Bool
        if case .after = target.slot { after = true } else { after = false }
        actions.moveScene(id: scenes[index].id, relativeTo: scenes[target.slot.sceneIndex].id, after: after, label: scenes[index].number)
    }
}

private struct BoardCard: View {
    let scene: OutlineScene
    let selected: Bool
    let lifted: Bool
    let open: () -> Void
    @State private var hover = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.radiusLg) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(scene.number).font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.faint)
                Tag(text: scene.length, mono: true)
                Spacer(minLength: 0)
            }
            Text(scene.title).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineSpacing(1.5).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(scene.synopsis).font(Theme.fontSM()).foregroundStyle(Theme.muted).lineSpacing(3).lineLimit(3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack(spacing: 6) {
                let setting = BoardModel.settingTag(scene)
                if !setting.isEmpty { Tag(text: setting) }
                Spacer(minLength: 0)
                HStack(spacing: -5) {
                    ForEach(Array(scene.characters.prefix(4)), id: \.name) { Avatar(name: $0.name, size: 22, ring: Theme.panel) }
                }
            }
        }
        .padding(.top, 14).padding(.horizontal, 16).padding(.bottom, 12)
        .frame(maxWidth: .infinity, minHeight: 150)
        .background(shape.fill(Theme.panel))
        .overlay(alignment: .top) { Rectangle().fill(Theme.sceneColour(scene.colour)).frame(height: 3) }
        .overlay(alignment: .topTrailing) {
            Button(action: open) {
                Image(systemName: "doc.text").font(.system(size: Theme.iconS - 1))
                    .frame(width: Theme.hS, height: Theme.hS).foregroundStyle(Theme.text)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Theme.bg.opacity(0.72)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.hand)
            .help(Loc.string("board.openInScript"))
            .padding(10)
            .opacity(hover && !lifted ? 1 : 0)
            .animation(.easeOut(duration: 0.15), value: hover)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(selected ? Theme.accentLine : (hover || lifted ? Theme.line : Theme.lineSoft), lineWidth: 1))
        .overlay { if selected { shape.strokeBorder(Theme.accentLine, lineWidth: 1).padding(1) } }
        .shadow(lifted ? Theme.shadowLg : (hover || selected ? Theme.shadow : Theme.shadowSm))
        .scaleEffect(lifted ? 1.02 : 1)
        .opacity(lifted ? 0.92 : 1)
        .offset(y: hover && !lifted ? -1 : 0)
        .contentShape(shape)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
    }
}

/// The dashed tile of the mockup. New scenes are written in the script: it is shown, dimmed.
private struct NewSceneCard: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus").font(.system(size: Theme.iconS - 1))
            Text(Loc.string("board.newScene")).font(Theme.fontSM())
        }
        .foregroundStyle(Theme.faint)
        .frame(maxWidth: .infinity, minHeight: 150)
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
        .opacity(0.6)
        .help(Loc.string("board.newScene.arrives"))
    }
}
