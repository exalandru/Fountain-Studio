import AppKit
import FountainAppModel
import FountainEditor
import SwiftUI

/// The accepted main window (mockup state `write`) around the editor.
struct ShellRoot: View {
    let session: SessionModel
    let actions: DocumentWindowController
    @State private var topEdge = false

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if !session.focusMode { ToolbarView(session: session, actions: actions) }
                HStack(spacing: 0) {
                    if session.showNavigator && session.view == .script && !session.focusMode {
                        NavigatorView(session: session, actions: actions)
                            .frame(width: Theme.sidebarW)
                            .transition(.identity)
                    }
                    MainArea(session: session, actions: actions)
                    if session.showInspector && !session.focusMode {
                        InspectorView(session: session, actions: actions)
                            .frame(width: Theme.inspectorW)
                    }
                }
                if !session.focusMode { StatusBar(session: session) }
            }
            if session.focusMode {
                FocusTop()
                // The toolbar comes back when the pointer reaches the top edge.
                Color.clear.frame(height: 6).contentShape(Rectangle()).onHover { if $0 { topEdge = true } }
                if topEdge {
                    ToolbarView(session: session, actions: actions)
                        .shadow(Theme.shadow)
                        .onHover { if !$0 { topEdge = false } }
                }
            }
            if session.displayOptionsOpen && !session.focusMode {
                // Closes on a click anywhere else; sits under the eye button (centred on it).
                Color.clear.contentShape(Rectangle()).onTapGesture { session.displayOptionsOpen = false }
                DisplayOptionsView(session: session, actions: actions)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.trailing, 80).padding(.top, session.topInset + Theme.toolbarH + 4)
            }
            if session.paletteOpen {
                PaletteView(session: session, actions: actions)
            }
            if session.assistantSettingsOpen, let model = actions.assistantSettings {
                AssistantSettingsSheet(model: model, actions: actions)
            }
            if session.exportOpen, let model = actions.exportModel {
                ExportSheetView(model: model, actions: actions)
            }
            if session.versionsOpen, let model = actions.versionsModel {
                VersionsSheetView(model: model, actions: actions)
            }
        }
        .padding(.top, session.topInset)
        .background(Theme.bg)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onChange(of: session.focusMode) { _, _ in topEdge = false; actions.positionTrafficLights() }
        // Margin notes (D13): cards on the desk while the inspector is hidden, a popover from the marker while it is open.
        .onChange(of: session.showInspector, initial: true) { _, open in actions.controller.notesBesideThePage = !open }
    }
}

private struct FocusTop: View {
    var body: some View {
        HStack(spacing: 6) {
            Text(Loc.string("focus.hintBefore")).font(Theme.fontXS()).foregroundStyle(Theme.faint)
            Text("esc")
                .font(Theme.mono(11)).foregroundStyle(Theme.faint)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.sunken))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.lineSoft))
            Text(Loc.string("focus.hintAfter")).font(Theme.fontXS()).foregroundStyle(Theme.faint)
            Spacer()
        }
        .padding(.leading, 96)
        .frame(height: 40)
        .frame(maxWidth: .infinity)
        .background(Theme.bg)
    }
}

/// Script view: the editor and the floating line bar; the other views show a quiet empty state.
struct MainArea: View {
    let session: SessionModel
    let actions: DocumentWindowController

    var body: some View {
        ZStack {
            EditorRepresentable(host: actions.editorHost)
                .opacity(session.view == .script ? 1 : 0)
                .allowsHitTesting(session.view == .script)
            if session.view == .script {
                if session.hasSelection && !session.focusMode {
                    // Above the selection, its left edge at the selection's (the mockup's bar starts 5 pt before it).
                    SelectionBar(session: session, actions: actions)
                        .alignmentGuide(.top) { $0[.bottom] }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.leading, max(8, session.selectionAnchor.minX - 5))
                        .padding(.top, max(48, session.selectionAnchor.minY - 8))
                }
                if let tool = actions.assistant.tool, !tool.detached, !session.focusMode {
                    // Under the selection, its left edge a little before the selection's, kept inside the page area. With no
                    // room below (the line bar docks at the bottom), it opens above the selection bar instead.
                    GeometryReader { geo in
                        let height = tool.estimatedHeight
                        let below = tool.anchor.minY + 30
                        let room = geo.size.height - 56
                        let top = below + height <= room ? below : max(60, tool.anchor.minY - 52 - height)
                        ToolPopoverCard(tool: tool, owner: actions.assistant)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(.leading, min(max(8, tool.anchor.minX - 30), max(8, geo.size.width - 388)))
                            .padding(.top, min(max(60, top), max(60, room - height)))
                    }
                }
                ElementBar(session: session, actions: actions)
                    .opacity(session.focusMode ? 0 : 1)
                    // Docked: the bar's left edge is the sheet's, its bottom edge the bottom of the script view.
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, session.sheetWidth > 0 ? session.sheetLeading : max(0, (800 - actions.controller.metrics.pageWidth) / 2))
                if session.focusMode {
                    HStack(spacing: 6) {
                        Tag(text: session.pageStatus, mono: true)
                        Tag(text: Loc.format("focus.words", session.wordsSinceOpen), mono: true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(Theme.s4)
                    .allowsHitTesting(false)
                }
            } else {
                switch session.view {
                case .board: BoardView(session: session, actions: actions)
                case .timeline: TimelineView(session: session, actions: actions)
                case .bible: BibleView(session: session, actions: actions)
                default: EmptyViewState(view: session.view)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }
}

struct EditorRepresentable: NSViewRepresentable {
    let host: EditorHostView
    func makeNSView(context: Context) -> EditorHostView { host }
    func updateNSView(_ nsView: EditorHostView, context: Context) {}
}

struct EmptyViewState: View {
    let view: ShellView
    var body: some View {
        VStack(spacing: Theme.s2) {
            Image(systemName: view.symbol).font(.system(size: 28, weight: .light)).foregroundStyle(Theme.faint)
            Text(Loc.string(view.arrivesKey ?? view.titleKey)).font(Theme.fontMD()).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The floating line bar: the Fountain element of the caret line, ⇥ / ↩ hints.
struct ElementBar: View {
    let session: SessionModel
    let actions: DocumentWindowController

    private var dock: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: Theme.radiusXl, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: Theme.radiusXl)
    }

    private var current: BarElement? { session.currentElement.map { BarElement.allCases[$0.rawValue - 1] } }

    private func title(_ e: BarElement) -> String {
        Loc.string(LineElementCommand(rawValue: (BarElement.allCases.firstIndex(of: e) ?? 0) + 1)!.titleKey)
    }

    var body: some View {
        let selection = Binding<LineElementCommand?>(
            get: { session.currentElement }, set: { if let v = $0 { actions.perform(.setElement(v)) } })
        HStack(spacing: Theme.s2) {
            Text(Loc.string("linebar.line")).font(Theme.fontXS()).foregroundStyle(Theme.faint)
            Segmented(
                items: LineElementCommand.allCases.map { .init(value: Optional($0), title: Loc.string($0.titleKey)) },
                selection: selection)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Text("⇥ " + title(LineBarModel.tabNext(current)))
                if let c = current { Text("↩ " + title(LineBarModel.returnNext(c))) }
            }
            .font(Theme.mono(11)).foregroundStyle(Theme.faint)
            .padding(.leading, 4).padding(.trailing, 8)
        }
        // Docked to the bottom edge of the sheet's column: as wide as the sheet, attached to the bottom, rounded on top.
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
        .frame(width: session.sheetWidth > 0 ? session.sheetWidth : actions.controller.metrics.pageWidth)
        .background(ZStack { Blur(material: .hudWindow); Theme.panel.opacity(0.78) })
        .clipShape(dock)
        .overlay(dock.strokeBorder(Theme.line, lineWidth: 1))
        .fixedSize()
    }
}

struct StatusBar: View {
    let session: SessionModel

    private var language: String {
        let code = NSSpellChecker.shared.language()
        let locale = Locale(identifier: code)
        let name = Locale.current.localizedString(forIdentifier: code) ?? code
        _ = locale
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    var body: some View {
        HStack(spacing: Theme.s2) {
            Text(session.pageStatus).font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.muted)
            Text("·")
            Text(session.sceneStatus).font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.muted)
            Tag(text: "≈ " + Loc.format("stats.minutes", session.analysis.stats.minutes), mono: true, height: 20)
            Tag(text: Loc.format("stats.words", StatsSummary.grouped(session.analysis.stats.words)), mono: true, height: 20)
            if let revision = session.revision {
                Tag(
                    text: Loc.format("revision.statusTag", Loc.string("revision.colour." + revision.colour.rawValue)),
                    style: .acc, symbol: "lock", height: 20)
            }
            if let message = session.statusMessage { Text(message).font(Theme.fontXS()).foregroundStyle(Theme.warn) }
            Spacer()
            Tag(
                text: Loc.string(session.isEdited ? "status.edited" : "status.saved"),
                dot: session.isEdited ? Theme.warn : Theme.live, height: 20)
            Tag(text: language, height: 20)
        }
        .font(Theme.fontXS())
        .foregroundStyle(Theme.faint)
        .padding(.horizontal, Theme.s3)
        .frame(height: Theme.statusH)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}
