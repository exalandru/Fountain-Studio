import AppKit
import FountainAppModel
import FountainEditor
import SwiftUI

/// The accepted main window (mockup state `write`) around the editor.
struct ShellRoot: View {
    let session: SessionModel
    let actions: DocumentWindowController
    @State private var topEdge = false
    private let layout = SidebarLayout.shared

    /// The first-use question, under the toolbar's play button (mockup: 119 from the right edge).
    @ViewBuilder private var readingPopovers: some View {
        let reading = actions.readAloud
        if let model = reading.firstUse, !session.focusMode {
            Color.clear.contentShape(Rectangle()).onTapGesture { reading.dismissFirstUse() }
            FirstUseView(model: model, reading: reading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.trailing, 119).padding(.top, session.topInset + Theme.toolbarH + 5)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if !session.focusMode { ToolbarView(session: session, actions: actions) }
                HStack(spacing: 0) {
                    if session.showNavigator && session.view == .script && !session.focusMode {
                        NavigatorView(session: session, actions: actions)
                            .frame(width: layout.navigator)
                            .overlay(alignment: .trailing) { SidebarResizeHandle(side: .navigator, actions: actions) }
                            .transition(.identity)
                    }
                    MainArea(session: session, actions: actions)
                    // A loose script's Bible view is an empty state: no inspector beside it.
                    if session.inspectorShown && !session.focusMode && !((session.view == .bible || session.view == .ideas) && !session.isProjectMember) {
                        InspectorView(session: session, actions: actions)
                            .frame(width: layout.inspector)
                            .overlay(alignment: .leading) { SidebarResizeHandle(side: .inspector, actions: actions) }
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
            if session.projectPopoverOpen, let model = session.projectPopover, session.showNavigator, session.view == .script, !session.focusMode {
                // The project block's popover: over the navigator and the page, 8 below the block (toolbar 52 + 16 + 52 + 8).
                Color.clear.contentShape(Rectangle()).onTapGesture { actions.closeProjectPopover() }
                ProjectPopoverView(model: model, folderName: actions.projectFolderName, actions: actions)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, 16).padding(.top, Theme.toolbarH + Theme.s3 + Theme.rowH + 8)
            }
            readingPopovers
            if session.paletteOpen {
                PaletteView(session: session, actions: actions)
            }
            if session.exportOpen, let model = actions.exportModel {
                ExportSheetView(model: model, actions: actions)
            }
            if session.versionsOpen, let model = actions.versionsModel {
                VersionsSheetView(model: model, actions: actions)
            }
            if session.migrationOpen, let model = actions.migrationModel {
                MigrationSheetView(model: model)
            }
            if let voices = actions.readAloud.voices {
                VoicesSheetView(model: voices, reading: actions.readAloud, session: session)
            }
        }
        .speechMenu(open: Binding(get: { actions.readAloud.menu }, set: { actions.readAloud.menu = $0 }))
        .padding(.top, session.topInset)
        .background(Theme.bg)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onChange(of: session.focusMode) { _, _ in topEdge = false; actions.positionTrafficLights() }
        // Margin notes (D13): cards on the desk while the inspector is hidden, a popover from the marker while it is open.
        .onChange(of: session.showInspector, initial: true) { _, open in
            actions.controller.dismissPeek()
            actions.controller.notesBesideThePage = !open
        }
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
            // The editor alone decides the size of the area: the floating bars are an overlay, so their fixed widths
            // (a sheet is wider than a narrow area) never push the editor out of its column.
            EditorRepresentable(host: actions.editorHost)
                .opacity(session.view == .script ? 1 : 0)
                .allowsHitTesting(session.view == .script)
                .overlay { if session.view == .script { scriptOverlays } }
            if session.view != .script {
                switch session.view {
                case .board: BoardView(session: session, actions: actions)
                case .timeline: TimelineView(session: session, actions: actions)
                case .bible: BibleView(session: session, actions: actions)
                case .ideas: IdeasView(session: session, actions: actions)
                default: EmptyViewState(view: session.view)
                }
            }
        }
        // The floating bars have a fixed width: without this the column could not be narrower than the sheet.
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background(Theme.bg)
    }

    private var scriptOverlays: some View {
        ZStack {
                if session.hasSelection && !session.focusMode {
                    // Above the selection, its left edge at the selection's (the mockup's bar starts 5 pt before it).
                    SelectionBar(session: session, actions: actions)
                        .alignmentGuide(.top) { $0[.bottom] }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.leading, max(8, session.selectionAnchor.minX - 5))
                        .padding(.top, max(48, session.selectionAnchor.minY - 8))
                }
                if let tool = actions.assistant.tool, !session.focusMode {
                    // Under the selection (above the selection bar when there is no room below); once dragged, where the
                    // author left it. Always inside the area (`ToolPlacement`).
                    GeometryReader { geo in
                        let size = tool.cardSize == .zero ? CGSize(width: 380, height: tool.estimatedHeight) : tool.cardSize
                        let origin = ToolPlacement.resolve(kept: tool.origin, selection: tool.anchor, size: size, in: geo.size)
                        ToolPopoverCard(tool: tool, owner: actions.assistant)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(.leading, origin.x)
                            .padding(.top, origin.y)
                            .onAppear { tool.area = geo.size; tool.placed = origin }
                            .onChange(of: geo.size) { _, new in tool.area = new }
                            .onChange(of: origin) { _, new in tool.placed = new }
                    }
                }
                ElementBar(session: session, actions: actions)
                    // The reading bar takes the line bar's place.
                    .opacity(session.focusMode || !session.display.lineBar || actions.readAloud.isActive ? 0 : 1)
                    .allowsHitTesting(session.display.lineBar && !session.focusMode && !actions.readAloud.isActive)
                    .accessibilityHidden(actions.readAloud.isActive)
                    // Docked: the bar's left edge is the sheet's, its bottom edge the bottom of the script view.
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, session.sheetWidth > 0 ? session.sheetLeading : max(0, (800 - actions.controller.metrics.pageWidth) / 2))
                if actions.readAloud.isActive {
                    let reading = actions.readAloud
                    if reading.optionsOpen {
                        Color.clear.contentShape(Rectangle()).onTapGesture { reading.optionsOpen = false; reading.menu = nil }
                        ReadingOptionsView(reading: reading)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .padding(.bottom, 82)
                    }
                    ReadingBar(reading: reading)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, Theme.s4)
                }
                if session.focusMode {
                    HStack(spacing: 6) {
                        Tag(text: session.pageStatus, mono: true)
                        Tag(text: Loc.format("focus.words", session.wordsSinceOpen), mono: true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(Theme.s4)
                    .allowsHitTesting(false)
                }
        }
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
        .frame(minWidth: min(760, session.sheetWidth > 0 ? session.sheetWidth : actions.controller.metrics.pageWidth), alignment: .leading)  // as wide as the sheet (zoomed, at most one unzoomed sheet), never narrower than its own content
        .background(ZStack { Blur(material: .hudWindow); Theme.panel.opacity(0.78) })
        .clipShape(dock)
        .overlay(dock.strokeBorder(Theme.line, lineWidth: 1))
        .fixedSize()
    }
}

struct StatusBar: View {
    let session: SessionModel

    /// The language tag: what the checker uses now (Automatic shows the language found in the script).
    private var language: String {
        SpellingChoice.statusTitle(choice: Preferences.shared.spelling, checkerLanguage: NSSpellChecker.shared.language())
    }

    /// Same choices and same stored value as Settings > General > Spelling: an AppKit menu under the tag.
    private var spellingMenu: some View {
        Button { SpellingMenuTarget.shared.show() } label: { Tag(text: language, height: 20) }
            .buttonStyle(HandButtonStyle(hover: .lift, radius: 10))
            .help(Loc.string("status.spelling.help"))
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
            spellingMenu
        }
        .font(Theme.fontXS())
        .foregroundStyle(Theme.faint)
        .padding(.horizontal, Theme.s3)
        .frame(height: Theme.statusH)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// The menu of the status bar's language tag. The current choice is checked; picking one stores it in `Preferences`.
@MainActor
final class SpellingMenuTarget: NSObject {
    static let shared = SpellingMenuTarget()

    func menu() -> NSMenu {
        let menu = NSMenu()
        let current = Preferences.shared.spelling
        for item in SpellingChoice.choices() {
            if item.separatorBefore { menu.addItem(.separator()) }
            let entry = NSMenuItem(title: item.title, action: #selector(pick(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = item.id
            entry.state = item.id == current ? .on : .off
            menu.addItem(entry)
        }
        return menu
    }

    func show() { menu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }

    @objc private func pick(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { Preferences.shared.setSpelling(id) }
    }
}

/// The inner edge of a sidebar: a resize cursor, a drag that sets the width (clamped, stored app-wide), a double click
/// that brings the mockup's width back.
struct SidebarResizeHandle: View {
    let side: SidebarLayout.Side
    let actions: DocumentWindowController
    @State private var startWidth: CGFloat?

    var body: some View {
        let layout = SidebarLayout.shared
        Color.clear
            .frame(width: 8)
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: side == .navigator ? .trailing : .leading))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = startWidth ?? layout.width(side)
                        startWidth = start
                        let dx = drag.translation.width
                        layout.set(side, side == .navigator ? start + dx : start - dx, windowWidth: actions.window?.contentView?.bounds.width ?? 1440)
                    }
                    .onEnded { _ in startWidth = nil })
            .onTapGesture(count: 2) { layout.reset(side) }
    }
}
