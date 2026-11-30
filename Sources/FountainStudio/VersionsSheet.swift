import AppKit
import FountainAppModel
import FountainCore
import FountainEditor
import FountainPDF
import SwiftUI

// MARK: Window controller side

extension DocumentWindowController {
    func openVersions() {
        guard let window, let document = document_, !session.versionsOpen else { return }
        versionsModel = VersionsModel(document: document)
        session.versionsOpen = true
        session.paletteOpen = false
        session.displayOptionsOpen = false
        if session.exportOpen { closeExport() }
        window.makeFirstResponder(window.contentView)
    }

    func closeVersions() {
        guard session.versionsOpen else { return }
        session.versionsOpen = false
        versionsModel = nil
        if session.view == .script { window?.makeFirstResponder(controller.textView) }
    }

    /// Restore this version / this scene: the sheet closes, the text is one edit away from undone.
    func restoreFromVersions(scene: Bool) {
        guard let model = versionsModel else { return }
        let done = scene ? model.restoreScene() : model.restoreVersion()
        guard done else { return }
        session.statusMessage = Loc.string(scene ? "versions.restoredScene" : "versions.restoredVersion")
        closeVersions()
    }

    /// The unsaved document's `Save…`: the standard save panel; the sheet follows once the file exists.
    func saveFromVersions() {
        document_?.save(nil)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, self.session.versionsOpen, let document = self.document_, document.fileURL != nil else { return }
            self.closeVersions()
            self.openVersions()
        }
    }
}

/// `dd/MM HH:mm`, with the year when it is not this one (`26/11 18:42`).
func versionStamp(_ ms: Double) -> String {
    let date = Date(timeIntervalSince1970: ms / 1000)
    let f = DateFormatter()
    f.dateFormat = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) ? "dd/MM HH:mm" : "dd/MM/yy HH:mm"
    return f.string(from: date)
}

// MARK: The sheet

struct VersionsSheetView: View {
    let model: VersionsModel
    let actions: DocumentWindowController

    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 5 / 255, green: 7 / 255, blue: 10 / 255).opacity(0.55)
                .contentShape(Rectangle())
                .onTapGesture { actions.closeVersions() }
            GeometryReader { geo in
                VStack(spacing: 0) {
                    header
                    if model.isSaved {
                        HStack(spacing: 0) {
                            left.frame(width: 320)
                            right
                        }
                        footer
                    } else {
                        emptyState
                        footer
                    }
                }
                .frame(width: min(1180, geo.size.width - 24), height: min(760, geo.size.height - 12))
                .background(Theme.bg)
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusXl))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusXl).strokeBorder(Theme.line, lineWidth: 1))
                .shadow(Theme.shadowLg)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(.top, Theme.toolbarH)
        }
        .onExitCommand { actions.closeVersions() }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: Theme.s2) {
            Text(Loc.string("versions.title")).font(Theme.fontLG(.semibold)).foregroundStyle(Theme.text)
            Tag(text: model.documentName, mono: true)
            Spacer()
            if model.isSaved { Tag(text: Loc.format("versions.storedBeside", model.folderName + "/versions/")) }
        }
        .padding(.horizontal, Theme.s4).frame(height: 60)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    /// Mockup state `vempty`: one explanation and the action that unblocks it, instead of an error.
    private var emptyState: some View {
        VStack(spacing: 0) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 30)).foregroundStyle(Theme.accent)
                .frame(width: 64, height: 64)
                .background(RoundedRectangle(cornerRadius: 16).fill(Theme.raised))
                .padding(.bottom, 16)
            Text(Loc.string("versions.empty.title")).font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text)
                .padding(.bottom, 10)
            Text(Loc.string("versions.empty.body")).font(Theme.fontMD()).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center).frame(maxWidth: 450).lineSpacing(4)
                .padding(.bottom, 18)
            SheetButton(title: Loc.string("versions.empty.save"), kind: .primary) { actions.saveFromVersions() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }

    // Left: take + list

    private var left: some View {
        @Bindable var m = model
        return VStack(spacing: 0) {
            HStack(spacing: Theme.s2) {
                TextField("", text: $m.nameField, prompt: Text(Loc.string("versions.namePlaceholder")).foregroundStyle(Theme.faint))
                    .textFieldStyle(.plain).font(Theme.fontSM()).foregroundStyle(Theme.text)
                    .padding(.horizontal, 10).frame(height: Theme.hL)
                    .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
                    .onSubmit { model.take() }
                SheetButton(title: Loc.string("versions.take"), symbol: "camera", kind: .primary, disabled: !model.canTake) { model.take() }
            }
            .padding(Theme.s3)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
            ScrollView {
                VStack(spacing: 2) {
                    nowRow
                    ForEach(model.rows) { row in versionRow(row) }
                }
                .padding(Theme.s1 + 2)
            }
            .scrollIndicators(.never)
        }
        .background(Theme.panel)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1) }
    }

    private var nowRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(Loc.string("versions.now")).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text)
                Tag(text: Loc.string("versions.current"), style: .acc)
            }
            Text(Loc.string("versions.currentDocument")).font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.faint)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func versionRow(_ row: VersionsModel.Row) -> some View {
        VersionRowView(model: model, row: row)
    }

    // Right: summary, scenes, then / now

    private var right: some View {
        VStack(spacing: 0) {
            if model.damaged { damagedBanner }
            if let entry = model.selectedEntry, let comparison = model.comparison {
                summary(entry, comparison)
                HStack(spacing: 0) {
                    sceneList(comparison)
                        .frame(width: 260)
                        .overlay(alignment: .trailing) { Rectangle().fill(Theme.lineSoft).frame(width: 1) }
                    diffPane(entry, comparison)
                }
            } else if model.comparing {
                Spacer()
            } else {
                VStack(spacing: 8) {
                    Text(Loc.string(model.rows.isEmpty ? "versions.none.title" : "versions.pick")).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text)
                    if model.rows.isEmpty {
                        Text(Loc.string("versions.none.body")).font(Theme.fontSM()).foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center).frame(maxWidth: 380).lineSpacing(3)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var damagedBanner: some View {
        HStack(spacing: Theme.s2) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warn)
            VStack(alignment: .leading, spacing: 2) {
                Text(Loc.string("versions.damaged.title")).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text)
                Text(Loc.count("versions.damaged.body", model.recoverableCount)).font(Theme.fontXS()).foregroundStyle(Theme.muted)
            }
            Spacer()
            SheetButton(title: Loc.string("versions.repair"), kind: .normal, disabled: model.recoverableCount == 0) { model.repair() }
        }
        .padding(.horizontal, Theme.s4).padding(.vertical, Theme.s2)
        .background(Theme.warnTint)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func summary(_ entry: VersionsModel.Row, _ c: VersionComparison) -> some View {
        FlowLayout(spacing: 6) {
            Text(Loc.format("versions.comparedWithNow", entry.name)).font(Theme.fontSM()).foregroundStyle(Theme.muted).padding(.trailing, 6)
            if c.isIdentical {
                Tag(text: Loc.string("versions.identical"), style: .live)
            } else {
                if c.modified > 0 { Tag(text: Loc.format("versions.modified", c.modified), style: .warn) }
                if c.added > 0 { Tag(text: Loc.format("versions.added", c.added), style: .live) }
                if c.removed > 0 { Tag(text: Loc.format("versions.removed", c.removed), style: .down) }
                if c.moved > 0 { Tag(text: Loc.format("versions.moved", c.moved), style: .acc) }
                Tag(text: "+\(c.linesAdded) / −\(c.linesRemoved) " + Loc.string("versions.lines"), mono: true)
            }
        }
        .padding(.horizontal, Theme.s4).padding(.vertical, Theme.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
    }

    private func sceneList(_ c: VersionComparison) -> some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(Array(c.rows.enumerated()), id: \.offset) { i, row in
                    SceneRowView(row: row, comparison: c, selected: model.selectedRow == i) { model.selectedRow = i }
                }
            }
            .padding(Theme.s1 + 2)
        }
        .scrollIndicators(.never)
    }

    private func diffPane(_ entry: VersionsModel.Row, _ c: VersionComparison) -> some View {
        let paragraphs = model.selectedSceneRow.map { c.paragraphs(for: $0) } ?? (then: [], now: [])
        return ScrollView {
            HStack(alignment: .top, spacing: Theme.s3) {
                diffColumn(title: Loc.string("versions.then") + " · " + versionStamp(entry.date), paragraphs: paragraphs.then, isThen: true)
                diffColumn(title: Loc.string("versions.nowColumn"), paragraphs: paragraphs.now, isThen: false)
            }
            .padding(.horizontal, Theme.s4).padding(.vertical, Theme.s3)
        }
        .scrollIndicators(.never)
    }

    private func diffColumn(title: String, paragraphs: [DiffParagraph], isThen: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.s1) {
            SmallCaps(text: title)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, p in DiffParagraphView(paragraph: p, isThen: isThen) }
                if paragraphs.isEmpty { Text("—").font(Theme.mono(12)).foregroundStyle(Theme.paperNight.faint) }
            }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.paperNight.paper))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var footer: some View {
        HStack(spacing: Theme.s2) {
            if model.isSaved {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: 12))
                    Text(Loc.string("versions.restoreHint")).font(Theme.fontSM())
                }
                .foregroundStyle(Theme.muted)
            }
            Spacer()
            SheetButton(title: Loc.string("versions.close"), kind: .ghost) { actions.closeVersions() }
            if model.isSaved {
                SheetButton(title: Loc.string("versions.restoreScene"), kind: .normal, disabled: !model.canRestoreScene) { actions.restoreFromVersions(scene: true) }
                SheetButton(title: Loc.string("versions.restoreVersion"), kind: .primary, disabled: !model.canRestoreVersion) { actions.restoreFromVersions(scene: false) }
            }
        }
        .padding(.horizontal, Theme.s4).frame(height: 64)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

// MARK: Rows

private struct VersionRowView: View {
    let model: VersionsModel
    let row: VersionsModel.Row
    @State private var hover = false
    @State private var confirmDelete = false
    @FocusState private var renameFocus: Bool

    private var selected: Bool { model.selectedID == row.id }

    private var detail: String {
        var text = versionStamp(row.date)
        if let c = model.lineChanges[row.id], c.added + c.removed > 0 {
            text += " · +\(c.added) / −\(c.removed) " + Loc.string("versions.lines")
        }
        return text
    }

    var body: some View {
        @Bindable var m = model
        return VStack(alignment: .leading, spacing: 6) {
            if model.renaming == row.id {
                TextField("", text: $m.renameText)
                    .textFieldStyle(.plain).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.sunken))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.accentLine))
                    .focused($renameFocus)
                    .onSubmit { model.commitRename() }
                    .onExitCommand { model.renaming = nil }
                    .onAppear { renameFocus = true }
            } else {
                Text(row.name).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1).padding(.trailing, hover || selected ? 64 : 0)
            }
            Text(detail).font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.faint).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(selected ? Theme.accentTint : (hover ? Theme.raised : .clear)))
        .overlay(alignment: .topTrailing) {
            if (hover || selected) && model.renaming != row.id && !model.isReadOnly {
                HStack(spacing: 4) {
                    smallButton("pencil", help: "versions.rename") { model.beginRename(row) }
                    smallButton("trash", help: "versions.delete") { confirmDelete = true }
                }
                .padding(8)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selectedID = row.id }
        .handCursor()
        .onHover { hover = $0 }
        .confirmationDialog(Loc.format("versions.delete.confirm", row.name), isPresented: $confirmDelete) {
            Button(Loc.string("versions.delete"), role: .destructive) { model.delete(row) }
            Button(Loc.string("versions.cancel"), role: .cancel) {}
        }
    }

    private func smallButton(_ symbol: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Theme.muted)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.sunken))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
        }
        .buttonStyle(.hand).help(Loc.string(help))
    }
}

private struct SceneRowView: View {
    let row: VersionSceneRow
    let comparison: VersionComparison
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    private var colour: Color {
        let scene = row.nowIndex.map { comparison.current.scenes[$0] } ?? row.thenIndex.map { comparison.version.scenes[$0] }
        return Theme.sceneColour(sceneColourKind(intExt: scene?.intExt, timeOfDay: scene?.timeOfDay, mode: .intExt))
    }

    /// The scene's location, title-cased, as the navigator lists it (`City Street`).
    private var title: String {
        let scene = row.nowIndex.map { comparison.current.scenes[$0] } ?? row.thenIndex.map { comparison.version.scenes[$0] }
        return scene.map(ScriptAnalysis.sceneTitle) ?? row.heading
    }

    private var tag: (String, Tag.Style)? {
        switch row.status {
        case .same: return nil
        case .modified: return (Loc.string("versions.status.modified"), .warn)
        case .added: return (Loc.string("versions.status.added"), .live)
        case .removed: return (Loc.string("versions.status.removed"), .down)
        case .moved: return (Loc.string("versions.status.moved"), .acc)
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Text(row.number).font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.faint).frame(width: 26, alignment: .trailing)
                RoundedRectangle(cornerRadius: 3).fill(colour).frame(width: 3, height: 26)
                Text(title).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if let tag { Tag(text: tag.0, style: tag.1) }
            }
            .padding(.leading, 4).padding(.trailing, 8).frame(height: 44)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(selected ? Theme.accentTint : (hover ? Theme.raised : .clear)))
            .opacity(row.status == .same ? 0.45 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
    }
}

/// One paragraph of the Then / Now columns: the element's place on the page, its status colour, changed words marked.
private struct DiffParagraphView: View {
    let paragraph: DiffParagraph
    let isThen: Bool

    private var leading: CGFloat {
        switch paragraph.kind {
        case .character: return 86
        case .dialogue, .lyrics: return 38
        case .parenthetical: return 62
        default: return 0
        }
    }
    private var trailing: CGFloat { paragraph.kind == .dialogue || paragraph.kind == .lyrics ? 38 : 0 }

    private var statusColour: Color? {
        switch paragraph.status {
        case .same: return nil
        case .removed: return Theme.down
        case .added: return Theme.live
        // The mockup: the old wording of a changed paragraph is on the red side, the new one on the amber side.
        // A changed paragraph whose old text lost no word (a pure insertion) stays plain on the Then side.
        case .changed: return isThen ? (paragraph.words.contains { $0.marked } ? Theme.down : nil) : Theme.warn
        }
    }

    private var content: Text {
        let text = paragraph.kind == .character || paragraph.kind == .sceneHeading || paragraph.kind == .transition ? paragraph.text.uppercased() : paragraph.text
        guard paragraph.status == .changed else { return Text(text) }
        var out = AttributedString()
        for word in paragraph.words {
            var piece = AttributedString(paragraph.kind == .character ? word.text.uppercased() : word.text)
            if word.marked {
                if isThen {
                    piece.strikethroughStyle = .single
                    piece.foregroundColor = Theme.down
                } else {
                    piece.foregroundColor = Theme.live
                    piece.backgroundColor = Theme.live.opacity(0.16)
                }
            }
            out += piece
        }
        return Text(out)
    }

    var body: some View {
        content
            .font(Font.courierPrime(size: 12.5, bold: paragraph.kind == .sceneHeading))
            .foregroundStyle(Theme.paperNight.ink)
            .lineSpacing(1.5)
            .multilineTextAlignment(paragraph.kind == .transition ? .trailing : .leading)
            .frame(maxWidth: .infinity, alignment: paragraph.kind == .transition ? .trailing : .leading)
            .padding(.leading, 4 + leading).padding(.trailing, 4 + trailing).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3).fill((statusColour ?? .clear).opacity(statusColour == Theme.live ? 0.12 : (statusColour == Theme.warn ? 0.12 : 0.14))))
            .overlay(alignment: .leading) { if let statusColour { Rectangle().fill(statusColour).frame(width: 2) } }
            .padding(.bottom, paragraph.kind == .character || paragraph.kind == .parenthetical ? 0 : 12)
    }
}

extension Font {
    /// Courier Prime (the face the script is set in) at `size` points.
    static func courierPrime(size: CGFloat, bold: Bool) -> Font { Font(PrintFonts.font(size: size, bold: bold, italic: false)) }
}
