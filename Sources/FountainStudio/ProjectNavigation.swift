import FountainAppModel
import SwiftUI

/// The project block at the top of the navigator (mockup state `project`): 52 high like an outline row, a bar in the
/// colour of the current script's collection, the project's name and "Collection · Script", a chevron. A click opens the
/// popover (`ProjectPopoverView`, drawn by the shell over the navigator and the page).
struct ProjectBlock: View {
    let session: SessionModel
    let actions: DocumentWindowController
    let name: String
    @State private var hover = false

    private var line: String {
        [session.projectCollection, session.memberScriptName ?? session.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        let open = session.projectPopoverOpen
        Button { actions.toggleProjectPopover() } label: {
            HStack(spacing: 11) {
                RoundedRectangle(cornerRadius: 3).fill(Color(hex: session.projectCollectionColour))
                    .frame(width: 3, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(line).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
                }
                // No Spacer: it would take a second 11 pt gap from the text's column (the mockup's grid has one `1fr` column).
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down").font(.system(size: Theme.iconS - 2, weight: .medium)).foregroundStyle(Theme.faint)
            }
            .padding(.leading, 12).padding(.trailing, 11)  // the mockup's padding 0 10 0 11 plus its 1 pt border
            .frame(height: Theme.rowH)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(hover || open ? Theme.raised : Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
            .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
        .help(Loc.string("project.block.help"))
    }
}

/// The popover of the project block (`.pj-pop`): the project's scripts by collection, then the footer actions. 352 wide,
/// its arrow under the block. It sits over the navigator and the page, so the shell places it (left 16, 8 below the block).
struct ProjectPopoverView: View {
    let model: ProjectPopoverModel
    let folderName: String
    let actions: DocumentWindowController

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.groups) { group in
                        GroupHeader(group: group)
                        ForEach(group.rows) { row in
                            ScriptRow(row: row) { actions.openProjectScript(row.path) }
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: 380)
            .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 2) {
                FooterButton(symbol: "plus", title: Loc.format("project.popover.newScript", model.targetTitle)) {
                    actions.newScript(in: model.targetCollection)
                }
                FooterButton(symbol: "plus", title: Loc.string("project.popover.newCollection")) { actions.newCollection() }
                FooterButton(symbol: "folder", title: Loc.format("project.popover.reveal", folderName)) { actions.revealProject() }
            }
            .padding(.horizontal, 6).padding(.top, 8)
            .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
            .padding(.top, 8)
        }
        .padding(.top, 6).padding(.bottom, 8)
        .frame(width: 352)
        .background(ZStack { Blur(material: .hudWindow); Color(hex: 0x151b24, opacity: 0.96) })
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusLg))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.line, lineWidth: 1))
        .overlay(alignment: .topLeading) { Arrow().offset(x: 37.5, y: -8) }
        .shadow(Theme.shadowLg)
    }

    /// The little arrow (`::before`: a 12 pt square turned 45°, 40 pt from the left edge).
    private struct Arrow: View {
        var body: some View {
            ZStack {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: 8.5)); p.addLine(to: CGPoint(x: 8.5, y: 0)); p.addLine(to: CGPoint(x: 17, y: 8.5))
                    p.closeSubpath()
                }.fill(Color(hex: 0x1a212c))
                Path { p in
                    p.move(to: CGPoint(x: 0, y: 8.5)); p.addLine(to: CGPoint(x: 8.5, y: 0)); p.addLine(to: CGPoint(x: 17, y: 8.5))
                }.stroke(Theme.line, lineWidth: 1)
            }
            .frame(width: 17, height: 8.5)
            .allowsHitTesting(false)
        }
    }
}

private struct GroupHeader: View {
    let group: ProjectPopoverModel.Group

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3).fill(Color(hex: group.colour)).frame(width: 3, height: 14)
            Text(group.title.uppercased()).font(Theme.fontXS(.semibold)).tracking(0.96).foregroundStyle(Theme.faint)
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Tag(text: group.countText, mono: true)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
    }
}

private struct ScriptRow: View {
    let row: ProjectPopoverModel.Row
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                RoundedRectangle(cornerRadius: 3).fill(Color(hex: row.colour)).frame(width: 3, height: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                    Text(row.statusLine).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    Tag(text: Loc.count("stats.pages", row.pages), mono: true)
                    Tag(text: "≈ " + Loc.format("stats.minutes", row.minutes))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(row.isCurrent ? Theme.accentTint : (hover ? Theme.raised : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
        .padding(.horizontal, 6)
    }
}

/// `.pj-pf .btn.ghost`: 32 high, full width, label at the left.
private struct FooterButton: View {
    let symbol: String
    let title: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: Theme.iconS)).frame(width: Theme.iconS)
                Text(title).font(Theme.fontSM()).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14).frame(height: Theme.hL)
            .foregroundStyle(hover ? Theme.text : Theme.muted)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(hover ? Theme.raised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
    }
}
