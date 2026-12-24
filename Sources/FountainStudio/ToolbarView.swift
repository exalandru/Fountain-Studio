import FountainAppModel
import SwiftUI

/// Toolbar (52): sidebar toggle, title + draft state, centred view switcher, then Find, Versions,
/// Export, divider, Assistant, inspector toggle.
struct ToolbarView: View {
    let session: SessionModel
    let actions: DocumentWindowController

    /// "Project › Script" for a project's script (the chevron dimmed, as in the mockup), the script's name alone otherwise.
    @ViewBuilder private var title: some View {
        if let project = session.projectName {
            Text("\(Text(project))\(Text(" › ").font(Theme.fontSM()).foregroundStyle(Theme.faint))\(Text(session.memberScriptName ?? session.title))")
                .font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
        } else {
            Text(session.title).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
        }
    }

    var body: some View {
        let view = Binding(get: { session.view }, set: { actions.perform(.showView($0)) })
        ZStack {
            HStack(spacing: Theme.s2) {
                // Room for the traffic lights the window draws in this row.
                Color.clear.frame(width: session.topInset > 0 ? 0 : 62, height: 1)
                IconButton(symbol: "sidebar.left", help: Loc.string("toolbar.navigator"), on: session.showNavigator && session.view == .script, bare: true) {
                    actions.perform(.toggleNavigator)
                }
                VStack(alignment: .leading, spacing: 0) {
                    title
                    Text(session.subtitle).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                }
                .padding(.leading, 4)
                Spacer(minLength: 0)
                IconButton(symbol: "magnifyingglass", help: Loc.string("toolbar.find") + " (⌘F)") { actions.perform(.find) }
                IconButton(symbol: "play.fill", help: Loc.string("toolbar.read") + " (⌥⌘R)", on: actions.readAloud.isActive || actions.readAloud.firstUse != nil) {
                    actions.perform(.readAloud)
                }
                IconButton(symbol: "viewfinder", help: Loc.string("toolbar.focus") + " (⇧⌘F)", on: session.focusMode) { actions.perform(.focusMode) }
                IconButton(symbol: "eye", help: Loc.string("toolbar.display"), on: session.displayOptionsOpen) { session.displayOptionsOpen.toggle() }
                Rectangle().fill(Theme.line).frame(width: 1, height: 20).padding(.horizontal, 2)
                IconButton(symbol: "clock.arrow.circlepath", help: Loc.string("toolbar.versions"), on: session.versionsOpen) { actions.perform(.showVersions) }
                IconButton(symbol: "square.and.arrow.up", help: Loc.string("toolbar.export") + " (⇧⌘E)", on: session.exportOpen) { actions.perform(.exportPDF) }
                Rectangle().fill(Theme.line).frame(width: 1, height: 20).padding(.horizontal, 2)
                IconButton(symbol: "sparkles", help: Loc.string("toolbar.assistant"), on: session.showInspector && session.inspectorTab == .assistant && session.view != .bible && session.view != .ideas) {
                    actions.perform(.showAssistant)
                }
                IconButton(symbol: "sidebar.right", help: Loc.string("toolbar.inspector"), on: session.inspectorShown) {
                    actions.perform(.toggleInspector)
                }
            }
            .padding(.horizontal, Theme.s3)
            Segmented(
                items: ShellView.allCases.map { .init(value: $0, title: Loc.string($0.titleKey), symbol: $0.symbol) },
                selection: view)
        }
        .frame(height: Theme.toolbarH)
        .frame(maxWidth: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}
