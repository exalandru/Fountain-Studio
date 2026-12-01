import FountainAppModel
import SwiftUI

/// Right inspector (340): Scene · Context · Assistant · Stats.
struct InspectorView: View {
    let session: SessionModel
    let actions: DocumentWindowController

    var body: some View {
        if session.view == .bible { BibleInspector(session: session, actions: actions) } else if session.view == .ideas { IdeasInspector(session: session, actions: actions) } else { sceneInspector }
    }

    private var sceneInspector: some View {
        @Bindable var s = session
        return VStack(spacing: 0) {
            Segmented(
                items: InspectorTab.allCases.map {
                    .init(value: $0, title: Loc.string($0.titleKey))
                },
                selection: $s.inspectorTab, full: true)
                .padding(.horizontal, Theme.s3).padding(.top, Theme.s3)
            if session.inspectorTab == .context {
                // Its own scroll view: the Ask field stays at the bottom (`.cx-askbar`).
                ContextTab(session: session, actions: actions).padding(.top, Theme.s3)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.s3) {
                        switch session.inspectorTab {
                        case .assistant: AssistantTab(session: session, actions: actions)
                        case .scene: SceneInspector(scene: session.currentScene, revision: session.revision, revisedOffsets: session.revisedOffsets)
                        case .stats: StatsTab(session: session, actions: actions)
                        case .context: EmptyView()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.s3)
                }
                // Never shown, as in the Bible inspector: a legacy scroller that takes layout width must not exist here either.
                .scrollIndicators(.never)
            }
        }
        .frame(maxHeight: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
    }
}

private struct SceneInspector: View {
    let scene: OutlineScene?
    let revision: SessionModel.RevisionStatus?
    let revisedOffsets: [Int]

    /// Some changed line of the locked draft's comparison lies inside the scene (the offsets are sorted).
    private func isRevised(_ sc: OutlineScene) -> Bool {
        var lo = 0, hi = revisedOffsets.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if revisedOffsets[mid] < sc.offset { lo = mid + 1 } else { hi = mid }
        }
        return lo < revisedOffsets.count && revisedOffsets[lo] < sc.end
    }

    private func label(_ key: String) -> some View {
        Text(Loc.string(key)).font(Theme.fontXS()).foregroundStyle(Theme.muted).padding(.bottom, 6)
    }

    var body: some View {
        if let sc = scene {
            VStack(alignment: .leading, spacing: 8) {
                FlowLayout(spacing: 6) {
                    Tag(text: Loc.format("inspector.sceneNumber", sc.number), mono: true)
                    let place = [sc.intExtLabel, sc.timeLabel].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !place.isEmpty { Tag(text: place) }
                    Tag(text: Loc.format("inspector.page", sc.page), mono: true)
                    Tag(text: Loc.format("inspector.length", sc.length), mono: true)
                }
                Text(sc.title).font(Theme.fontLG(.semibold)).tracking(-0.17).foregroundStyle(Theme.text)
            }
            VStack(alignment: .leading, spacing: 0) {
                label("inspector.synopsis")
                Text(sc.synopsis.isEmpty ? Loc.string("inspector.noSynopsis") : sc.synopsis)
                    .font(Theme.fontSM()).lineSpacing(3.5)
                    .foregroundStyle(sc.synopsis.isEmpty ? Theme.faint : Theme.text)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
                    .padding(.horizontal, 11).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
            }
            if !sc.characters.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    label("inspector.inScene")
                    VStack(spacing: 0) {
                        ForEach(sc.characters, id: \.name) { c in
                            HStack(spacing: 10) {
                                Text(Theme.initials(c.name)).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.bg)
                                    .frame(width: 24, height: 24).background(Circle().fill(Theme.avatarColour(c.name)))
                                Text(c.name).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                                Spacer(minLength: 0)
                                Text(Loc.count("inspector.lines", c.lines)).font(Theme.mono(11)).foregroundStyle(Theme.faint)
                            }
                            .frame(minHeight: 36)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
                }
            }
            if !sc.notes.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    label("inspector.notes")
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(sc.notes.enumerated()), id: \.offset) { _, note in
                            Text(note).font(Theme.fontSM()).lineSpacing(2.5).foregroundStyle(Theme.muted)
                                .padding(.leading, 10).padding(.vertical, 2)
                                .overlay(alignment: .leading) { Rectangle().fill(Theme.warn).frame(width: 2) }
                        }
                    }
                }
            }
            if let revision {
                let revised = isRevised(sc)
                VStack(alignment: .leading, spacing: 0) {
                    label("revision.inspector.title")
                    Tag(text: Loc.format(revised ? "revision.inspector.revised" : "revision.inspector.unchanged", revision.baselineName), style: revised ? .warn : .plain)
                }
            }
        } else {
            Text(Loc.string("inspector.noScene")).font(Theme.fontSM()).foregroundStyle(Theme.faint)
        }
    }
}
