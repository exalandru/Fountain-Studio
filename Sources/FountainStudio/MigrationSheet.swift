import AppKit
import FountainAppModel
import FountainCore
import FountainStore
import SwiftUI

// MARK: Window controller side

extension DocumentWindowController {
    /// Opens the creation / merge sheet over this window (UI-DIRECTION: the sheet grammar, like Export and Versions).
    func openMigration(_ model: MigrationModel) {
        guard let window, !session.migrationOpen else { return }
        model.onCancel = { [weak self] in self?.closeMigration() }
        model.onFinished = { [weak self] outcome, warning in
            guard let self else { return }
            self.closeMigration()
            ProjectCreation.announce(outcome, warning: warning, folder: model.folder, from: self.document_)
        }
        migrationModel = model
        session.migrationOpen = true
        session.paletteOpen = false
        session.displayOptionsOpen = false
        if session.exportOpen { closeExport() }
        if session.versionsOpen { closeVersions() }
        window.makeFirstResponder(window.contentView)
        model.load()
    }

    func closeMigration() {
        guard session.migrationOpen else { return }
        session.migrationOpen = false
        migrationModel = nil
        if session.view == .script { window?.makeFirstResponder(controller.textView) }
    }

    /// `Create project here…` of a loose script: the project is made around the script's folder.
    func createProjectHere() {
        guard let url = document_?.fileURL, document_?.projectSession == nil else { return }
        openMigration(MigrationModel(createIn: url.deletingLastPathComponent()))
    }

    /// The Bible banner of a member script that still holds its own bible: merge it into the project.
    func mergeCompanionBible() {
        guard let document = document_, let url = document.fileURL, let project = document.projectSession else { return }
        openMigration(MigrationModel(merge: url, into: project))
    }
}

/// The entry points that do not belong to one window.
@MainActor
enum ProjectCreation {
    /// `File > New Project…`: a folder chosen with the open panel (it can make folders); a folder already in a project is
    /// refused with an alert that offers to open that project's folder; else the sheet opens over the front window, or in
    /// a window of its own (app-modal) when there is none.
    static func newProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = Loc.string("migrate.panel.message")
        panel.prompt = Loc.string("migrate.panel.choose")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        present(folder: folder)
    }

    static func present(folder: URL, frontWindow: DocumentWindowController? = ProjectCreation.frontWindow()) {
        let model = MigrationModel(createIn: folder)
        if let found = model.existing {
            alreadyInProject(found, chosen: folder)
            return
        }
        if let frontWindow {
            frontWindow.openMigration(model)
        } else {
            MigrationWindowController.runModal(model)
        }
    }

    static func frontWindow() -> DocumentWindowController? {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.windowController as? DocumentWindowController
    }

    private static func alreadyInProject(_ found: ProjectDiscovery, chosen: URL) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = Loc.string("project.exists.title")
        switch found {
        case .project(let root, let folderName):
            let name = folderName.lowercased().hasSuffix(".fountainproject") ? String(folderName.dropLast(".fountainproject".count)) : folderName
            alert.informativeText = Loc.format("project.exists.message", chosen.lastPathComponent, name)
            alert.addButton(withTitle: Loc.string("project.exists.open"))
            alert.addButton(withTitle: Loc.string("migrate.cancel"))
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(root) }
        case .ambiguous, .loose:
            alert.informativeText = Loc.string("project.exists.ambiguous")
            alert.addButton(withTitle: Loc.string("project.write.ok"))
            alert.runModal()
        }
    }

    /// The status bar of every window under the folder (and of the one that started it) says what was done.
    static func announce(_ outcome: MigrationModel.Outcome, warning: String?, folder: URL, from origin: FountainDocument?) {
        let message: String
        switch outcome {
        case .created(let sheets, let scripts): message = Loc.format("migrate.status.created", sheets, scripts)
        case .merged(let sheets): message = Loc.format("migrate.status.merged", sheets)
        }
        let text = warning.map { message + " · " + $0 } ?? message
        var told: [FountainDocument] = BibleMigration.documents(under: folder)
        if let origin, !told.contains(where: { $0 === origin }) { told.append(origin) }
        for document in told { document.session.statusMessage = text }
    }
}

extension BibleMigration {
    /// The open documents whose file lies under `folder`.
    @MainActor
    static func documents(under folder: URL) -> [FountainDocument] {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        return NSDocumentController.shared.documents.compactMap { $0 as? FountainDocument }.filter {
            $0.fileURL.map { $0.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root) } ?? false
        }
    }
}

/// The same sheet in a window of its own, for `New Project…` when no document window is there to carry it (app-modal).
@MainActor
final class MigrationWindowController: NSWindowController {
    static func runModal(_ model: MigrationModel) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = Loc.string("migrate.window.title")
        window.contentView = NSHostingView(rootView: MigrationSheetView(model: model, standalone: true).preferredColorScheme(.dark))
        window.isReleasedWhenClosed = false
        window.center()
        let finish: () -> Void = {
            NSApp.stopModal()
            window.close()
        }
        model.onCancel = finish
        model.onFinished = { outcome, warning in
            finish()
            ProjectCreation.announce(outcome, warning: warning, folder: model.folder, from: nil)
        }
        model.load()
        NSApp.runModal(for: window)
    }
}

// MARK: The sheet (mockup state `migrate`)

/// 1180 x 760 under the toolbar, window dimmed; header 60, footer 64, left column 380 (UI-DIRECTION, `fs-project.html` state
/// `migrate`). ONE view for both modes: create (title "Create project · name") and merge (title "Merge bible · script").
struct MigrationSheetView: View {
    let model: MigrationModel
    var standalone = false

    var body: some View {
        if standalone {
            sheet.frame(width: 1180, height: 760).background(Theme.panel)
                .onExitCommand { model.onCancel() }
        } else {
            ZStack(alignment: .top) {
                Color(red: 5 / 255, green: 7 / 255, blue: 10 / 255).opacity(0.55)
                    .contentShape(Rectangle())
                    .onTapGesture { model.onCancel() }
                GeometryReader { geo in
                    sheet
                        .frame(width: min(1180, geo.size.width - 24), height: min(760, geo.size.height - 12))
                        .background(Theme.panel)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusXl))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radiusXl).strokeBorder(Theme.line, lineWidth: 1))
                        .shadow(Theme.shadowLg)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(.top, Theme.toolbarH)
            }
            .onExitCommand { model.onCancel() }
        }
    }

    private var sheet: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                left.frame(width: 380)
                    .background(Theme.bg)
                    .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1) }
                right
            }
            footer
        }
        .background(
            // ⌘↩ = the primary button, when it is enabled.
            Button("") { model.run() }.keyboardShortcut(.return, modifiers: .command).disabled(!model.canRun).opacity(0).frame(width: 0, height: 0)
        )
    }

    // MARK: Header

    private var title: String {
        Loc.format(model.mode == .create ? "migrate.title.create" : "migrate.title.merge", model.name)
    }

    private var header: some View {
        HStack(spacing: Theme.s2) {
            Text(title).font(Theme.fontLG(.semibold)).foregroundStyle(Theme.text).lineLimit(1).padding(.trailing, 6)
            if model.mode == .create {
                Tag(text: Loc.count("migrate.tag.scripts", model.scriptCount), mono: true)
            }
            Tag(text: Loc.count("migrate.tag.bibles", model.bibleCount), mono: true)
            if model.mode == .create {
                Tag(text: Loc.count("migrate.tag.collections", model.collectionCount), mono: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.s4).frame(height: 60)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    // MARK: Left column

    private func fieldset(_ key: String, trailing: String? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                SmallCaps(text: Loc.string(key))
                Spacer(minLength: 0)
                if let trailing { Tag(text: trailing, mono: true) }
            }
            content()
        }
        .padding(.top, 10).padding(.horizontal, 14).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.fieldset))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft, lineWidth: 1))
    }

    private var left: some View {
        ScrollView {
            VStack(spacing: 12) {
                fieldset("migrate.folder") {
                    formRow("migrate.where") {
                        HStack(spacing: 8) {
                            field { Text((model.folder.path as NSString).abbreviatingWithTildeInPath + "/").lineLimit(1).truncationMode(.head) }
                            if model.mode == .create { SheetButton(title: Loc.string("migrate.choose"), kind: .normal) { chooseFolder() } }
                        }
                    }
                    formRow("migrate.name") {
                        let nameBinding = Binding(get: { model.name }, set: { model.name = $0 })
                        field {
                            if model.mode == .create {
                                TextField("", text: nameBinding, prompt: Text(model.folder.lastPathComponent).foregroundStyle(Theme.faint))
                                    .textFieldStyle(.plain).foregroundStyle(Theme.text)
                            } else {
                                Text(model.session?.name ?? model.name).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            Text(".fountainproject").font(Theme.mono(11)).foregroundStyle(Theme.faint).lineLimit(1)
                        }
                    }
                }
                if model.mode == .create { collections }
                moves
            }
            .padding(.horizontal, Theme.s3).padding(.vertical, 12)
        }
        .scrollIndicators(.never)
    }

    private func formRow(_ key: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(Loc.string(key)).font(Theme.fontXS()).foregroundStyle(Theme.muted).frame(width: 64, alignment: .leading)
            content()
        }
    }

    /// `.fld`: 32 high, sunken, bordered.
    private func field(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) { content() }
            .font(Theme.fontSM()).foregroundStyle(Theme.text)
            .padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading).frame(height: Theme.hL)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = model.folder
        panel.message = Loc.string("migrate.panel.message")
        panel.prompt = Loc.string("migrate.panel.choose")
        if panel.runModal() == .OK, let url = panel.url { model.choose(folder: url) }
    }

    private var collections: some View {
        let scripts = model.discovery.scripts
        let names = model.collectionNames
        return fieldset("migrate.collections", trailing: "\(names.count)") {
            ForEach(Array(model.collectionGroups.enumerated()), id: \.offset) { offset, group in
                let colour = Theme.collectionColour(group.index)
                HStack(spacing: 8) {
                    Capsule().fill(colour).frame(width: 3, height: 14)
                    Text(group.name ?? Loc.string("migrate.root")).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Spacer(minLength: 0)
                    Tag(text: Loc.count("migrate.tag.scripts", group.scripts.count), mono: true)
                }
                .frame(minHeight: 26).padding(.top, offset == 0 ? 0 : 4)
                ForEach(group.scripts, id: \.path) { script in
                    HStack(spacing: 10) {
                        Capsule().fill(colour).frame(width: 3, height: 18)
                        Text(script.name).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer(minLength: 0)
                        Tag(text: Loc.count("migrate.pages", script.pages), mono: true)
                    }
                    .padding(.leading, 12).frame(minHeight: 26)
                }
            }
            if scripts.isEmpty && !model.isLoading {
                Text(Loc.count("migrate.tag.scripts", 0)).font(Theme.fontXS()).foregroundStyle(Theme.faint)
            }
        }
    }

    private var moves: some View {
        fieldset("migrate.moves") {
            ForEach(model.discovery.sources.filter(\.hasSheets), id: \.scriptPath) { source in
                HStack(spacing: 8) {
                    Text(Loc.format("migrate.moves.bible", source.scriptName)).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                    Spacer(minLength: 0)
                    Tag(text: Loc.count("migrate.moves.sheets", source.bible.entries.count), mono: true)
                }
                .frame(minHeight: 26)
            }
            HStack(spacing: 8) {
                Text(Loc.string("migrate.moves.images")).font(Theme.fontSM()).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                Tag(text: Loc.count("migrate.moves.files", model.portraitCount), mono: true)
            }
            .frame(minHeight: 26)
            Text(Loc.string(model.mode == .create ? "migrate.note.create" : "migrate.note.merge"))
                .font(Theme.fontXS()).foregroundStyle(Theme.faint).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Right column

    private var right: some View {
        let plan = model.plan
        let total = plan.conflicts.count
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        SmallCaps(text: Loc.string("migrate.merged"))
                        Spacer(minLength: 0)
                        Tag(text: Loc.count("migrate.result", plan.counts.resultSheets))
                    }
                    FlowLayout(spacing: 6) {
                        if plan.counts.identicalSheets > 0 { Tag(text: Loc.count("migrate.identicalSheets", plan.counts.identicalSheets), style: .live) }
                        if plan.counts.identicalFields > 0 { Tag(text: Loc.count("migrate.identicalFields", plan.counts.identicalFields), style: .live) }
                        if plan.counts.filledFields > 0 { Tag(text: Loc.count("migrate.filledFields", plan.counts.filledFields), style: .live) }
                        if plan.counts.aliasMatches > 0 { Tag(text: Loc.count("migrate.aliasMatches", plan.counts.aliasMatches), style: .live) }
                        if plan.counts.newSheets > 0 { Tag(text: Loc.count("migrate.newSheets", plan.counts.newSheets), style: .live) }
                    }
                    ForEach(plan.aliasMatches) { match in aliasRow(match) }
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        SmallCaps(text: Loc.string("migrate.conflicts"))
                        if total > 0 {
                            Tag(text: model.undecided > 0 ? Loc.format("migrate.conflicts.left", model.undecided, total) : Loc.string("migrate.conflicts.allDecided"),
                                style: model.undecided > 0 ? .warn : .live)
                        }
                        Spacer(minLength: 0)
                        Tag(text: Loc.string("migrate.conflicts.rule"))
                    }
                    if total == 0 {
                        Text(Loc.string("migrate.conflicts.none")).font(Theme.fontSM()).foregroundStyle(Theme.faint).padding(.vertical, 4)
                    }
                    ForEach(plan.conflicts) { conflict in conflictRow(conflict) }
                }
            }
            .padding(.horizontal, Theme.s4).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity)
    }

    private func aliasRow(_ match: BibleAliasMatch) -> some View {
        let line = Loc.format(match.isSeparate ? "migrate.alias.lineSeparate" : "migrate.alias.line", match.incomingName, match.resultName)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text((try? AttributedString(markdown: line)) ?? AttributedString(line)).font(Theme.fontSM()).foregroundStyle(Theme.text)
                Text(Loc.format("migrate.alias.sub", match.scriptName, match.incomingName)).font(Theme.fontXS()).foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SheetButton(title: Loc.string(match.isSeparate ? "migrate.alias.merge" : "migrate.alias.separate"), kind: .normal) {
                model.setSeparate(match.id, !match.isSeparate)
            }
        }
        .padding(.vertical, 8).padding(.leading, 14).padding(.trailing, 8).frame(minHeight: 48)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.fieldset))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft, lineWidth: 1))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: Theme.radiusLg, bottomLeadingRadius: Theme.radiusLg).fill(match.isSeparate ? Theme.faint : Theme.live).frame(width: 2)
        }
    }

    private func fieldLabel(_ conflict: BibleConflict) -> String {
        Loc.string("bible.field." + conflict.field)
    }

    private func conflictRow(_ conflict: BibleConflict) -> some View {
        let decision = model.decisions[conflict.id]
        let left = model.plan.effectiveLeft(of: conflict, decisions: model.decisions)
        let isImage = !conflict.allowsBoth
        let binding = Binding<BibleMergeDecision?>(get: { decision }, set: { if let v = $0 { model.decide(conflict.id, v) } })
        var items: [Segmented<BibleMergeDecision?>.Item] = [
            .init(value: .keepLeft, title: Loc.string("migrate.keepLeft")),
            .init(value: .keepRight, title: Loc.string("migrate.keepRight")),
        ]
        if conflict.allowsBoth { items.append(.init(value: .keepBoth, title: Loc.string("migrate.keepBoth"))) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(conflict.sheetName).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Tag(text: fieldLabel(conflict))
                if decision != nil { Tag(text: Loc.string("migrate.decided"), style: .live) }
                Spacer(minLength: 0)
                Segmented(items: items, selection: binding)
            }
            .frame(minHeight: 32).padding(.top, -2)
            HStack(spacing: 10) {
                quote(
                    script: conflict.leftScript ?? Loc.string("migrate.fromProject"), isProject: conflict.leftScript == nil,
                    value: isImage ? Loc.string("migrate.image.left") : left, on: decision == .keepLeft || decision == .keepBoth)
                quote(
                    script: conflict.rightScript, isProject: false,
                    value: isImage ? Loc.format("migrate.image.right", conflict.rightScript) : conflict.right, on: decision == .keepRight || decision == .keepBoth)
            }
            if decision == .keepBoth, !isImage {
                let result = model.plan.preview(of: conflict, .keepBoth, decisions: model.decisions)
                resultBox(result, left: left)
            }
        }
        .padding(.top, 10).padding(.horizontal, 14).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.fieldset))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft, lineWidth: 1))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: Theme.radiusLg, bottomLeadingRadius: Theme.radiusLg).fill(decision == nil ? Theme.warn : Theme.lineSoft).frame(width: 2)
        }
    }

    private func quote(script: String, isProject: Bool, value: String, on: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Capsule().fill(isProject ? Theme.accent : model.scriptColour(named: script)).frame(width: 3, height: 10)
                Text(script).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Text("“" + value + "”").font(Theme.fontSM()).foregroundStyle(Theme.text).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 6).padding(.horizontal, 12).padding(.bottom, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(on ? Theme.accentTint : Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(on ? Theme.accentLine : Theme.lineSoft, lineWidth: 1))
    }

    /// The Result line of keep both: the left text, then what was added (the text the file will hold).
    private func resultBox(_ result: String, left: String) -> some View {
        let added = result.hasPrefix(left) ? String(result.dropFirst(left.count)).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return VStack(alignment: .leading, spacing: 2) {
            Text(Loc.string("migrate.resultLabel").uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.66).foregroundStyle(Theme.accent)
            Text(left).font(Theme.fontSM()).foregroundStyle(Theme.text).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            if !added.isEmpty { Text(added).font(Theme.fontXS()).foregroundStyle(Theme.muted).padding(.top, 2).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.top, 6).padding(.horizontal, 12).padding(.bottom, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.accentLine, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    // MARK: Footer

    private var footer: some View {
        let total = model.plan.conflicts.count
        return HStack(spacing: Theme.s2) {
            if total > 0 {
                Tag(
                    text: model.undecided > 0
                        ? Loc.format(model.undecided == 1 ? "migrate.footer.left.one" : "migrate.footer.left", model.undecided, total)
                        : Loc.string("migrate.footer.decided"),
                    style: model.undecided > 0 ? .warn : .live)
            }
            Tag(text: model.resultSheets == 1
                ? Loc.format("migrate.footer.result.one", model.scriptCount) : Loc.format("migrate.footer.result", model.resultSheets, model.scriptCount))
            Spacer(minLength: 0)
            if let failure = model.failure {
                Text(failure).font(Theme.fontXS()).foregroundStyle(Theme.warn).lineLimit(2)
            } else if let blocker = model.blocker {
                Text(blocker).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
            }
            SheetButton(title: Loc.string("migrate.cancel"), kind: .ghost) { model.onCancel() }
            SheetButton(title: Loc.string(model.mode == .create ? "migrate.create" : "migrate.merge"), kind: .primary, disabled: !model.canRun) { model.run() }
        }
        .padding(.horizontal, Theme.s4).frame(height: 64)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

extension MigrationModel {
    /// Collection names in the folder's order (scripts at the root have none).
    var collectionNames: [String] {
        var seen: [String] = []
        for script in discovery.scripts { if let c = script.collection, !seen.contains(c) { seen.append(c) } }
        return seen
    }

    struct CollectionGroup {
        var name: String?
        var index: Int
        var scripts: [FoundScript]
    }

    /// Scripts grouped by collection, in the order the collections first appear; scripts at the root last.
    var collectionGroups: [CollectionGroup] {
        let names = collectionNames
        var groups = names.enumerated().map { i, name in
            CollectionGroup(name: name, index: i, scripts: discovery.scripts.filter { $0.collection == name })
        }
        let root = discovery.scripts.filter { $0.collection == nil }
        if !root.isEmpty { groups.append(CollectionGroup(name: nil, index: names.count, scripts: root)) }
        return groups
    }

    /// The colour of the collection the script of that display name lies in.
    func scriptColour(named name: String) -> Color {
        guard let script = discovery.scripts.first(where: { $0.name == name }) else { return Theme.collectionColour(0) }
        let names = collectionNames
        let index = script.collection.flatMap { names.firstIndex(of: $0) } ?? names.count
        return Theme.collectionColour(index)
    }
}

extension Theme {
    /// The colour of the n-th collection of a project: the mockup's `--col-main` and `--col-spin`, then the rest of the avatar palette.
    static func collectionColour(_ index: Int) -> Color {
        let palette: [UInt32] = [0xa78bfa, 0x2dd4bf, 0xfbbf24, 0xf472b6, 0x5eb8ff, 0x4ade80]
        return Color(hex: palette[index % palette.count])
    }
}
