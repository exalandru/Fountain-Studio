import FountainAppModel
import FountainCore
import SwiftUI

/// Mockup state `timeline`: scenes as wide as they are long, an act band, one lane per character, and the
/// playhead where the caret is. Positions come from `TimelineModel` (eighths of a page).
struct TimelineView: View {
    let session: SessionModel
    let actions: DocumentWindowController
    @State private var drag: BoardDrag?
    @State private var scrollPosition = ScrollPosition()

    private static let labelW: CGFloat = 170
    private static let rulerH: CGFloat = 22, actsH: CGFloat = 26, scenesH: CGFloat = 64, laneH: CGFloat = 30, gap: CGFloat = 6
    private static let sepH: CGFloat = 17  // 1 pt rule, 8 pt margin each side
    /// Narrowest a page is drawn: long scripts scroll sideways instead of shrinking to nothing.
    private static let minPerPage: CGFloat = 40

    var body: some View {
        @Bindable var s = session
        let analysis = session.analysis
        let model = TimelineModel(analysis, lanes: session.timelineLanes)
        VStack(spacing: 0) {
            ViewHeader(
                title: Loc.string("view.timeline"),
                tags: [Loc.count("stats.pages", analysis.stats.pages), "≈ " + Loc.format("stats.minutes", analysis.stats.minutes)]
            ) {
                Segmented(
                    items: [
                        .init(value: false, title: Loc.string("timeline.mode.pages")),
                        .init(value: true, title: Loc.string("timeline.mode.story"), disabled: true, help: Loc.string("timeline.mode.story.arrives")),
                    ],
                    selection: .constant(false))
                Segmented(
                    items: TimelineLanes.allCases.map { .init(value: $0, title: Loc.string($0.titleKey)) },
                    selection: $s.timelineLanes)
            }
            if analysis.scenes.isEmpty {
                QuietMessage(text: Loc.string("timeline.empty"))
            } else {
                GeometryReader { geo in
                    let viewport = max(geo.size.width - 2 * Theme.s5 - Self.labelW, 200)
                    let per8 = max(viewport / CGFloat(max(model.total, 1)), Self.minPerPage / 8)
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: Theme.s3) {
                            HStack(alignment: .top, spacing: 0) {
                                labels(model)
                                ScrollView(.horizontal) {
                                    lanes(model, analysis, per8: per8)
                                        .frame(width: CGFloat(model.total) * per8)
                                }
                                .scrollPosition($scrollPosition)
                                .scrollIndicators(.automatic)
                                .onAppear {
                                    // Open with the playhead in the middle of the view (a lazy row cannot scrollTo an id exactly).
                                    if let at = model.playhead(analysis, caret: session.caret) {
                                        scrollPosition.scrollTo(x: max(0, CGFloat(at) * per8 - viewport / 2))
                                    }
                                }
                            }
                            legend
                        }
                        .padding(.horizontal, Theme.s5).padding(.top, Theme.s2).padding(.bottom, Theme.s5)
                    }
                }
            }
        }
    }

    // MARK: Left column

    private func labels(_ model: TimelineModel) -> some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            Color.clear.frame(height: Self.rulerH)
            label(Loc.string("timeline.row.acts"), height: Self.actsH)
            label(Loc.string("timeline.row.scenes"), height: Self.scenesH)
            Color.clear.frame(height: Self.sepH - Self.gap)
            ForEach(model.lanes) { lane in
                HStack(spacing: 8) {
                    if case .name(let n) = lane.tone, lane.initials != nil { Avatar(name: n) }
                    else if case .scene(let k) = lane.tone {
                        RoundedRectangle(cornerRadius: 3).fill(Theme.sceneColour(k)).frame(width: 3, height: 18)
                    } else if case .name(let n) = lane.tone {
                        RoundedRectangle(cornerRadius: 3).fill(Theme.avatarColour(n)).frame(width: 3, height: 18)
                    }
                    Text(lane.label).font(Theme.fontSM()).foregroundStyle(Theme.muted).lineLimit(1)
                }
                .frame(height: Self.laneH, alignment: .leading)
                .frame(width: Self.labelW, alignment: .leading)
                .clipped()
            }
        }
        .frame(width: Self.labelW, alignment: .leading)
    }

    private func label(_ text: String, height: CGFloat) -> some View {
        Text(text).font(Theme.fontSM()).foregroundStyle(Theme.muted).frame(height: height)
            .frame(width: Self.labelW, alignment: .leading)
    }

    // MARK: Lanes

    private func lanes(_ model: TimelineModel, _ analysis: ScriptAnalysis, per8: CGFloat) -> some View {
        let current = session.currentSceneIndex
        let width = CGFloat(model.total) * per8
        let laneTop = Self.rulerH + Self.gap + Self.actsH + Self.gap + Self.scenesH + Self.gap + (Self.sepH - Self.gap) + Self.gap
        let gridH = laneTop + CGFloat(model.lanes.count) * (Self.laneH + Self.gap)
        let scenesTop = Self.rulerH + Self.gap + Self.actsH + Self.gap
        return ZStack(alignment: .topLeading) {
            ruler(model, per8: per8, width: width)
            acts(model, per8: per8).offset(y: Self.rulerH + Self.gap)
            // Scenes are contiguous: a lazy row realises only the blocks in view.
            LazyHStack(alignment: .top, spacing: 0) {
                ForEach(analysis.scenes.indices, id: \.self) { i in
                    sceneBlock(analysis.scenes[i], model: model, per8: per8, selected: i == current, analysis: analysis)
                }
            }
            .offset(y: scenesTop)
            Rectangle().fill(Theme.lineSoft).frame(width: width, height: 1)
                .offset(y: scenesTop + Self.scenesH + Self.gap + 8)
            presence(model, per8: per8, width: width, top: laneTop, height: gridH - laneTop)
                .offset(y: laneTop)
            if let target = drag?.target {
                let r = sceneRect(target.slot.sceneIndex, model, per8)
                Capsule().fill(Theme.accent).frame(width: 3, height: Self.scenesH)
                    .shadow(color: Theme.accent.opacity(0.6), radius: 6)
                    .offset(x: (target.side == .leading ? r.minX : r.maxX) - 1.5, y: scenesTop)
                    .allowsHitTesting(false)
            }
            if let at = model.playhead(analysis, caret: session.caret) {
                playhead(height: gridH).offset(x: CGFloat(at) * per8 - 1)
            }
        }
        .frame(width: width, height: gridH, alignment: .topLeading)
        .coordinateSpace(name: "timeline")
    }

    private func sceneRect(_ i: Int, _ model: TimelineModel, _ per8: CGFloat) -> CGRect {
        CGRect(x: CGFloat(model.starts[i]) * per8, y: 0, width: CGFloat(model.lengths[i]) * per8, height: Self.scenesH)
    }

    private func ruler(_ model: TimelineModel, per8: CGFloat, width: CGFloat) -> some View {
        let pages = model.pages
        // A label every `step` pages so that two never touch.
        let step = max(1, Int((34 / (per8 * 8)).rounded(.up)))
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Theme.line).frame(width: width, height: 1).offset(y: Self.rulerH)
            ForEach(Array(stride(from: 0, to: pages.count, by: step)), id: \.self) { k in
                Text(pages[k].label).font(Theme.mono(11)).foregroundStyle(Theme.faint)
                    .fixedSize()
                    .position(x: max(CGFloat(pages[k].at) * per8, 5), y: Self.rulerH - 11)
            }
        }
        .frame(width: width, height: Self.rulerH + 1, alignment: .topLeading)
    }

    private func acts(_ model: TimelineModel, per8: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.acts) { act in
                Text(act.title.uppercased()).font(Theme.fontXS(.semibold)).tracking(0.72).foregroundStyle(Theme.muted)
                    .lineLimit(1).padding(.horizontal, 10)
                    .frame(width: max(CGFloat(act.length) * per8 - 3, 4), height: Self.actsH, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raised))
                    .clipped()
                    .offset(x: CGFloat(act.start) * per8)
            }
        }
    }

    private func sceneBlock(_ scene: OutlineScene, model: TimelineModel, per8: CGFloat, selected: Bool, analysis: ScriptAnalysis) -> some View {
        let i = scene.index
        let rect = sceneRect(i, model, per8)
        let dragged = drag?.scene == i
        return TimelineScene(scene: scene, width: max(rect.width - 3, 2), selected: selected, lifted: dragged)
            .offset(x: dragged ? (drag?.translation.width ?? 0) : 0)
            .frame(width: rect.width, alignment: .leading)
            .id(i)
            .zIndex(dragged ? 1 : 0)
            .onTapGesture(count: 2) { actions.goTo(offset: scene.offset) }
            .onTapGesture { actions.selectScene(offset: scene.offset) }
            .handCursor()
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named("timeline"))
                    .onChanged { v in dragChanged(i, v, model, per8, analysis) }
                    .onEnded { _ in dragEnded(i, analysis) })
    }

    private func dragChanged(_ i: Int, _ v: DragGesture.Value, _ model: TimelineModel, _ per8: CGFloat, _ analysis: ScriptAnalysis) {
        let actOf = drag?.actOf ?? BoardModel.actOfScene(analysis)
        // One row: only the horizontal position says where the scene goes.
        let frames = analysis.scenes.indices.map { DropFrame(scene: $0, rect: sceneRect($0, model, per8)) }
        let target = BoardModel.dropTarget(at: CGPoint(x: v.location.x, y: Self.scenesH / 2), frames: frames, dragging: i, actOf: actOf)
        drag = BoardDrag(scene: i, translation: v.translation, target: target, actOf: actOf)
    }

    private func dragEnded(_ i: Int, _ analysis: ScriptAnalysis) {
        defer { drag = nil }
        guard let target = drag?.target, drag?.scene == i else { return }
        let scenes = analysis.scenes
        guard scenes.indices.contains(i), scenes.indices.contains(target.slot.sceneIndex) else { return }
        let after: Bool
        if case .after = target.slot { after = true } else { after = false }
        actions.moveScene(id: scenes[i].id, relativeTo: scenes[target.slot.sceneIndex].id, after: after, label: scenes[i].number)
    }

    /// One Canvas for every lane: rows and presence bars are drawn, not instantiated.
    private func presence(_ model: TimelineModel, per8: CGFloat, width: CGFloat, top: CGFloat, height: CGFloat) -> some View {
        let lanes = model.lanes
        let tones: [Color] = lanes.map {
            switch $0.tone {
            case .name(let n): return Theme.avatarColour(n)
            case .scene(let k): return Theme.sceneColour(k)
            }
        }
        return Canvas { ctx, _ in
            for (row, lane) in lanes.enumerated() {
                let y = CGFloat(row) * (Self.laneH + Self.gap)
                ctx.fill(Path(roundedRect: CGRect(x: 0, y: y, width: width, height: Self.laneH), cornerRadius: 6), with: .color(Theme.sunken))
                for i in lane.sceneIndexes where i < model.starts.count {
                    let r = CGRect(x: CGFloat(model.starts[i]) * per8, y: y + 7, width: max(CGFloat(model.lengths[i]) * per8 - 3, 2), height: Self.laneH - 14)
                    ctx.fill(Path(roundedRect: r, cornerRadius: 4), with: .color(tones[row]))
                }
            }
        }
        .frame(width: width, height: max(height, 1))
        .allowsHitTesting(false)
    }

    private func playhead(height: CGFloat) -> some View {
        Rectangle().fill(Theme.accent).frame(width: 2, height: height)
            .clipShape(Capsule())
            .shadow(color: Color(hex: 0x5eb8ff, opacity: 0.6), radius: 6)
            .overlay(alignment: .top) { Circle().fill(Theme.accent).frame(width: 10, height: 10).offset(y: -4) }
            .allowsHitTesting(false)
    }

    private var legend: some View {
        HStack(spacing: Theme.s3) {
            ForEach(["width", "rows", "line", "drag"], id: \.self) { k in
                Text(Loc.string("timeline.legend." + k))
                if k != "drag" { Text("·") }
            }
        }
        .font(Theme.fontXS()).foregroundStyle(Theme.faint)
    }
}

private struct TimelineScene: View {
    let scene: OutlineScene
    let width: CGFloat
    let selected: Bool
    let lifted: Bool
    @State private var hover = false

    private var pad: CGFloat { width > 40 ? 7 : 3 }

    var body: some View {
        let c = Theme.sceneColour(scene.colour)
        VStack(alignment: .leading, spacing: 0) {
            // A block too narrow for its number shows the colour only (the whole scene is in the tooltip).
            if width >= CGFloat(scene.number.count) * 7 + 2 * pad {
                Text(scene.number).font(Theme.mono(11)).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
            }
            if width > 52 {
                Text(scene.title).font(.system(size: 11.5)).lineSpacing(0.5).foregroundStyle(Theme.text).lineLimit(2)
            }
        }
        .padding(.horizontal, pad).padding(.vertical, 6).padding(.top, 3)
        .frame(width: width, height: Self.height, alignment: .topLeading)
        // `color-mix(in srgb, var(--c) 22%, var(--panel))` (32 % on hover); the selected block adds the accent tint.
        // (Two `.background`s stack the LATER one behind: a panel applied first would hide the tint.)
        .background(
            ZStack {
                Theme.panel
                c.opacity(hover || lifted ? 0.32 : 0.22)
                if selected { Theme.accentTint }
            })
        .overlay(alignment: .top) { Rectangle().fill(c).frame(height: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay { if selected { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.accent, lineWidth: 2) } }
        .shadow(lifted ? Theme.shadow : Theme.Shadow(color: .clear, radius: 0, y: 0))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help(scene.heading)
    }

    static let height: CGFloat = 64
}
