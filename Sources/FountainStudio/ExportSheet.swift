import AppKit
import FountainAppModel
import FountainCore
import FountainPDF
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: Window controller side

extension DocumentWindowController {
    func openExport() {
        guard let window, !session.exportOpen else { return }
        let scene = session.analysis.scenes.last(where: { $0.offset <= session.caret })?.number
        let name = (document_?.displayName ?? session.documentName)
        var revision: ExportModel.RevisionContext?
        if let doc = document_, let locked = doc.lockedVersion, let baseline = doc.versionText(locked) {
            let r = doc.companions.project.revision
            revision = ExportModel.RevisionContext(baseline: baseline, colour: r.colour, lockedAt: r.lockedAt ?? locked.date)
        }
        let model = ExportModel(
            text: controller.text, name: name, currentScene: scene,
            format: controller.options.format, revision: revision)
        exportModel = model
        session.exportOpen = true
        session.paletteOpen = false
        session.displayOptionsOpen = false
        window.makeFirstResponder(window.contentView)
    }

    func closeExport() {
        guard session.exportOpen else { return }
        session.exportOpen = false
        exportModel = nil
        if session.view == .script { window?.makeFirstResponder(controller.textView) }
    }

    /// The suggested file name: the document's, with `.pdf`.
    private func suggestedPDFName(_ model: ExportModel) -> String {
        let base = (model.documentName as NSString).deletingPathExtension
        return (base.isEmpty ? "Screenplay" : base) + ".pdf"
    }

    /// Export…: the save panel, then the very bytes the preview shows.
    func exportToFile(then done: ((URL?) -> Void)? = nil) {
        guard let window, let model = exportModel, model.pageCount > 0 else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = suggestedPDFName(model)
        panel.message = Loc.string("export.panel.message")
        panel.directoryURL = document_?.fileURL?.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { done?(nil); return }
            MainActor.assumeIsolated { self?.write(model, to: url, then: done) }
        }
    }

    func write(_ model: ExportModel, to url: URL, then done: ((URL?) -> Void)? = nil) {
        do {
            try model.data.write(to: url, options: .atomic)
            session.statusMessage = Loc.string("export.saved")
            closeExport()
            done?(url)
        } catch {
            session.statusMessage = Loc.string("export.failed")
            done?(nil)
        }
    }

    /// Print…: the print panel of the system on the same pages.
    func printExport() {
        guard let window, let model = exportModel, let pdf = model.document, model.pageCount > 0,
            let op = makePrintOperation(for: pdf)
        else { return }
        op.jobTitle = model.documentName
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
}

// MARK: The sheet (mockup state `pdf`)

/// 1180 x 760 under the toolbar, window dimmed; header 60, footer 64, options column 380 (UI-DIRECTION, `fs-sheets.html`).
struct ExportSheetView: View {
    let model: ExportModel
    let actions: DocumentWindowController

    var body: some View {
        @Bindable var m = model
        ZStack(alignment: .top) {
            Color(red: 5 / 255, green: 7 / 255, blue: 10 / 255).opacity(0.55)
                .contentShape(Rectangle())
                .onTapGesture { actions.closeExport() }
            GeometryReader { geo in
                VStack(spacing: 0) {
                    header
                    HStack(spacing: 0) {
                        PreviewPane(model: model)
                        options
                            .frame(width: 380)
                            .background(Theme.panel)
                            .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
                    }
                    footer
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
        .onExitCommand { actions.closeExport() }
    }

    private var header: some View {
        @Bindable var m = model
        return HStack(spacing: Theme.s2) {
            Text(Loc.string("export.title")).font(Theme.fontLG(.semibold)).foregroundStyle(Theme.text)
            Tag(text: model.documentName, mono: true)
            if let ctx = model.revisionContext {
                Tag(text: Loc.format("revision.statusTag", Loc.string("revision.colour." + ctx.colour.rawValue)), style: .acc, symbol: "lock")
            }
            Spacer()
            Segmented(
                items: [
                    .init(value: PDFOptions.Content.script, title: Loc.string("export.mode.script")),
                    .init(value: .sides, title: Loc.string("export.mode.sides")),
                    .init(value: .titlePageOnly, title: Loc.string("export.mode.titlePage"), disabled: false),
                ],
                selection: $m.options.content)
        }
        .padding(.horizontal, Theme.s4).frame(height: 60)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private var options: some View {
        @Bindable var m = model
        return ScrollViewReader { proxy in ScrollView {
            VStack(spacing: Theme.s3) {
                group("export.group.paper") {
                    row("export.format") {
                        Segmented(
                            items: [
                                .init(value: PageFormat.letter, title: Loc.string("export.format.letter")),
                                .init(value: .a4, title: Loc.string("export.format.a4")),
                            ], selection: $m.options.format)
                    }
                }
                group("export.group.contents") {
                    stacked("export.sceneNumbers") {
                        Segmented(
                            items: PDFOptions.SceneNumbers.allCases.map { .init(value: $0, title: Loc.string("export.sceneNumbers." + $0.rawValue)) },
                            selection: $m.options.sceneNumbers, full: true)
                    }
                    switchRow("export.boldHeadings", on: $m.options.headingsBold)
                    switchRow("export.notes", hint: "export.notes.hint", on: $m.options.includeNotes)
                    switchRow("export.synopses", on: $m.options.includeSynopses)
                    if model.hasTitlePage && m.options.content == .script {
                        switchRow("export.titlePage", on: $m.options.includeTitlePage)
                    }
                    row("export.watermark") {
                        TextField("", text: $m.options.watermark, prompt: Text("DRAFT").foregroundStyle(Theme.faint))
                            .textFieldStyle(.plain).font(Theme.fontSM()).foregroundStyle(Theme.text)
                            .padding(.horizontal, 10).frame(width: 150, height: Theme.hL)
                            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
                            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
                    }
                }
                group("export.group.range") {
                    Segmented(
                        items: [
                            .init(value: ExportModel.Range.all, title: Loc.string("export.range.all")),
                            .init(value: .pages, title: Loc.string("export.range.pages")),
                            .init(value: .scenes, title: Loc.string("export.range.scenes")),
                        ], selection: $m.range, full: true)
                        .padding(.vertical, 8)
                    if model.range == .pages { pageFields }
                    if model.range == .scenes { sceneList }
                }
                if let ctx = model.revisionContext { revisionGroup(ctx).id("revision") }
            }
            .padding(Theme.s3)
        }
        .scrollIndicators(.never)
        .onChange(of: model.scrollToRevision) { _, _ in proxy.scrollTo("revision", anchor: .bottom) }
        }
    }

    /// The Revision group (mockup state `pdfrev`): colour, how it shows, asterisks, locked page numbers, revised pages only.
    private func revisionGroup(_ ctx: ExportModel.RevisionContext) -> some View {
        @Bindable var m = model
        let date = { () -> String in
            let f = DateFormatter()
            f.dateFormat = "dd/MM/yy"
            return f.string(from: Date(timeIntervalSince1970: ctx.lockedAt / 1000))
        }()
        return group("export.group.revision") {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Loc.string("export.revision.colour")).font(Theme.fontSM()).foregroundStyle(Theme.text)
                    Text(Loc.format("export.revision.current", Loc.string("revision.colour." + ctx.colour.rawValue).capitalized, date))
                        .font(Theme.fontXS()).foregroundStyle(Theme.faint)
                }
                HStack(spacing: 8) {
                    ForEach(RevisionColour.allCases, id: \.self) { colour in
                        let on = model.revisionColour == colour
                        Button { model.revisionColour = colour } label: {
                            Circle().fill(Color(hexString: colour.paper)).frame(width: 20, height: 20)
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.12)))
                                .padding(3)
                                .overlay(Circle().strokeBorder(on ? Color(hex: 0x8fcbff) : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.handLift).help(Loc.string("revision.colour." + colour.rawValue).capitalized)
                    }
                }
            }
            .padding(.vertical, 10)
            row("export.revision.showAs") {
                Segmented(
                    items: [
                        .init(value: PDFRevision.ColourMode.header, title: Loc.string("export.revision.header")),
                        .init(value: .page, title: Loc.string("export.revision.tint")),
                        .init(value: .both, title: Loc.string("export.revision.both")),
                    ], selection: $m.revisionColourMode)
            }
            switchRow("export.revision.marks", on: $m.revisionMarks)
            switchRow("export.revision.lockedPages", hint: "export.revision.lockedPages.hint", on: $m.revisionLockedPages)
            switchRow("export.revision.onlyRevised", on: $m.revisionOnlyRevised)
        }
    }

    private var pageFields: some View {
        @Bindable var m = model
        return HStack(spacing: Theme.s2) {
            Text(Loc.string("export.range.from")).font(Theme.fontSM()).foregroundStyle(Theme.muted)
            Stepper(value: $m.pageFrom, in: 1...model.scriptPages) { Text("\(model.pageFrom)").font(Theme.mono(12)).foregroundStyle(Theme.text) }
            Text(Loc.string("export.range.to")).font(Theme.fontSM()).foregroundStyle(Theme.muted)
            Stepper(value: $m.pageTo, in: model.pageFrom...model.scriptPages) { Text("\(model.pageTo)").font(Theme.mono(12)).foregroundStyle(Theme.text) }
        }
        .padding(.bottom, 8)
    }

    private var sceneList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.scenes, id: \.number) { s in
                        let on = model.options.sceneSelection.contains(s.number)
                        Button { model.toggleScene(s.number) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? Theme.accent : Theme.faint)
                                Text(s.number).font(Theme.mono(11)).foregroundStyle(Theme.faint).frame(width: 28, alignment: .trailing)
                                Text(s.heading).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 6).frame(height: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.hand)
                    }
                }
            }
            .frame(maxHeight: 220)
            if model.options.sceneSelection.isEmpty {
                Text(Loc.string("export.scenes.none")).font(Theme.fontXS()).foregroundStyle(Theme.warn).padding(.top, 6)
            }
        }
        .padding(.bottom, 8)
    }

    private var footer: some View {
        HStack(spacing: Theme.s2) {
            HStack(spacing: Theme.s1) {
                Tag(text: Loc.count("export.pages", model.pageCount), mono: true)
                Tag(text: Loc.string(model.options.format == .letter ? "export.format.letter" : "export.format.a4"), mono: true)
                if model.revisionContext != nil { Tag(text: Loc.count("export.revisedPages", model.revisedPages), mono: true) }
            }
            Spacer()
            SheetButton(title: Loc.string("export.cancel"), kind: .ghost) { actions.closeExport() }
            SheetButton(title: Loc.string("export.print"), symbol: "printer", kind: .normal, disabled: model.pageCount == 0) { actions.printExport() }
            SheetButton(title: Loc.string("export.export"), kind: .primary, disabled: model.pageCount == 0) { actions.exportToFile() }
        }
        .padding(.horizontal, Theme.s4).frame(height: 64)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    // MARK: Form grammar (fieldset cards, rows of min height 48)

    private func group(_ key: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SmallCaps(text: Loc.string(key)).padding(.top, 14).padding(.bottom, 6)
            content()
        }
        .padding(.horizontal, Theme.s3).padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.fieldset))
    }

    private func row(_ key: String, hint: String? = nil, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: Theme.s2) {
            label(key, hint: hint)
            Spacer(minLength: 0)
            control()
        }
        .frame(minHeight: 48)
    }

    private func stacked(_ key: String, @ViewBuilder _ control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            label(key, hint: nil)
            control()
        }
        .padding(.vertical, 8)
    }

    private func switchRow(_ key: String, hint: String? = nil, on: Binding<Bool>) -> some View {
        row(key, hint: hint) { Switch(on: on.wrappedValue) { on.wrappedValue.toggle() } }
    }

    private func label(_ key: String, hint: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Loc.string(key)).font(Theme.fontSM()).foregroundStyle(Theme.text)
            if let hint { Text(Loc.string(hint)).font(Theme.fontXS()).foregroundStyle(Theme.faint) }
        }
    }
}

/// `.btn`: 32 high; ghost has no fill, primary is the accent.
struct SheetButton: View {
    enum Kind { case ghost, normal, primary }
    let title: String
    var symbol: String?
    /// The symbol after the title (« Manage usage ↗ »).
    var trailingSymbol = false
    var kind: Kind = .normal
    var disabled = false
    /// `.btn.s`: 28 high (inspector rows).
    var small = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol, !trailingSymbol { Image(systemName: symbol).font(.system(size: Theme.iconS - 1)) }
                Text(title).font(Theme.fontSM(kind == .primary ? .semibold : .regular)).lineLimit(1).fixedSize()
                if let symbol, trailingSymbol { Image(systemName: symbol).font(.system(size: Theme.iconS - 3)) }
            }
            .padding(.horizontal, small ? 10 : 14).frame(height: small ? Theme.hS : Theme.hL)
            .foregroundStyle(kind == .primary ? Color(hex: 0x06121f) : (hover ? Theme.text : (kind == .ghost ? Theme.muted : Theme.text)))
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(kind == .normal ? Theme.line : .clear))
            .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
        }
        .buttonStyle(.hand)
        .disabled(disabled).opacity(disabled ? 0.4 : 1)
        .onHover { hover = $0 }
    }

    private var fill: Color {
        switch kind {
        case .primary: return hover ? Theme.accent.opacity(0.9) : Theme.accent
        case .normal: return hover ? Theme.raised : Theme.sunken
        case .ghost: return hover ? Theme.raised : .clear
        }
    }
}

// MARK: Preview

private struct PreviewPane: View {
    let model: ExportModel

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.sunken
            PDFPreview(model: model).padding(.vertical, 24).padding(.horizontal, 32)
            HStack(spacing: 2) {
                navButton("chevron.left", help: "export.previous", disabled: model.currentPage <= 0) { model.go(to: model.currentPage - 1) }
                Text(Loc.format("export.pageOf", model.pageCount == 0 ? 0 : model.currentPage + 1, model.pageCount))
                    .font(Theme.mono(12)).foregroundStyle(Theme.muted).padding(.horizontal, 12)
                navButton("chevron.right", help: "export.next", disabled: model.currentPage >= model.pageCount - 1) { model.go(to: model.currentPage + 1) }
            }
            .padding(4)
            .background(Capsule().fill(Theme.raised.opacity(0.92)))
            .overlay(Capsule().strokeBorder(Theme.line))
            .shadow(Theme.shadow)
            .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func navButton(_ symbol: String, help: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 32, height: 28).foregroundStyle(Theme.text).contentShape(Rectangle())
        }
        .buttonStyle(.handLift).disabled(disabled).opacity(disabled ? 0.35 : 1).help(Loc.string(help))
    }
}

/// The exported pages in a PDFView: one page at a time, scaled to fit; the model's page follows the view.
private struct PDFPreview: NSViewRepresentable {
    let model: ExportModel

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.displayMode = .singlePage
        v.autoScales = true
        v.displaysPageBreaks = false
        v.backgroundColor = NSColor(srgbRed: 0x10 / 255, green: 0x15 / 255, blue: 0x1c / 255, alpha: 1)  // Theme.sunken
        v.pageShadowsEnabled = true
        context.coordinator.view = v
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.pageChanged), name: .PDFViewPageChanged, object: v)
        return v
    }

    func updateNSView(_ v: PDFView, context: Context) {
        context.coordinator.model = model
        if v.document !== model.document { v.document = model.document }
        if let doc = v.document, model.currentPage < doc.pageCount, let page = doc.page(at: model.currentPage), v.currentPage !== page {
            v.go(to: page)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    @MainActor final class Coordinator: NSObject {
        var model: ExportModel
        weak var view: PDFView?
        init(_ model: ExportModel) { self.model = model }
        @objc func pageChanged() {
            guard let v = view, let doc = v.document, let page = v.currentPage else { return }
            let index = doc.index(for: page)
            if index != model.currentPage { model.currentPage = index }
        }
    }
}
