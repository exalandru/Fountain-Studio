import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import FountainEditor
import FountainPDF

@main
enum AppMain {
    static func main() {
        if let file = CommandLine.arguments.lazy.compactMap({ $0.hasPrefix("--loopback-probe=") ? String($0.dropFirst(17)) : nil }).first {
            LoopbackProbe.run(reportingTo: file)
        }
        MainActor.assumeIsolated {
            FontRegistry.registerBundledFonts()
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}

/// `--loopback-probe=<file>`: proves that the signed bundle may listen on 127.0.0.1 for the sign-in callback. No
/// window, no browser, nothing sent anywhere else: the app calls its own listener once, writes the result and exits.
enum LoopbackProbe {
    static func run(reportingTo file: String) -> Never {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            var result = "failed"
            if let listener = try? LoopbackListener() {
                let pages = CallbackPages(received: "ok", declined: "ok", refused: "no")
                async let answer = listener.callback(state: "probe", pages: pages, timeout: .seconds(10))
                let plan = RequestPlan(method: .get, url: listener.redirectURI + "?state=probe&code=probe", headers: [:])
                let status = (try? await URLSessionTransport().send(plan, command: "chatgpt.probe"))?.status
                if status == 200, (try? await answer)?["code"] == "probe" { result = "ok \(listener.redirectURI)" }
            }
            try? result.write(toFile: file, atomically: true, encoding: .utf8)
            done.signal()
        }
        done.wait()
        exit(0)
    }
}

/// App lifecycle: documents come from `NSDocumentController`; with none open the Welcome window shows.
/// `--editor-demo` / `--editor-bench` keep the Step 3 debug paths; `--open <file> [--shell-state k=v,…]`
/// opens a document and reports its window for the capture scripts.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var welcome: WelcomeWindowController?
    private var demo: EditorDemo?
    private var observers: [NSObjectProtocol] = []

    private static func value(after flag: String) -> String? {
        if let inline = inlineValue(of: flag) { return inline }
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// `--flag=value`, the form to use. AppKit reads the command line as `-key value` pairs and opens a word left
    /// over as a document (a modal "could not be opened" alert then blocks the launch): with a separate value,
    /// whether that happens depends on how many words come before it.
    private static func inlineValue(of flag: String) -> String? {
        CommandLine.arguments.lazy.compactMap { $0.hasPrefix(flag + "=") ? String($0.dropFirst(flag.count + 1)) : nil }.first
    }

    private var isDebugEditor: Bool { Self.value(after: "--editor-demo") != nil || Self.value(after: "--editor-bench") != nil }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Mockup captures only: the assistant answers from memory (see AiRuntime). Never set in normal use.
        if CommandLine.arguments.contains("--ai-stub") {
            AiRuntime.installStub(
                withKey: !CommandLine.arguments.contains("--ai-stub-nokey"),
                provider: Self.inlineValue(of: "--ai-stub-provider").flatMap(ProviderKind.init(rawValue:)) ?? .anthropic,
                chatGPT: Self.inlineValue(of: "--ai-chatgpt"))
        }
        // Captures only (with `--ai-stub`): the speech provider to show, the loudness of the output (0: the real engine
        // runs and nothing is heard) and a log of the units played.
        if AiRuntime.isStub {
            var settings = AiRuntime.speech.store.load()
            if let p = Self.inlineValue(of: "--speech-provider").flatMap(SpeechProvider.init(rawValue:)) { settings.provider = p }
            if CommandLine.arguments.contains("--speech-answered") { settings.firstUseAnswered = true }
            AiRuntime.speech.store.save(settings)
            if let volume = Self.inlineValue(of: "--capture-reading-volume").flatMap({ Float($0) }) {
                AiRuntime.speech.makeOutput = { EngineSpeechOutput(volume: volume) }
            }
            AiRuntime.speech.log = Self.inlineValue(of: "--capture-reading-log").map { URL(fileURLWithPath: $0) }
        }
        _ = FountainDocumentController()
        NSApp.mainMenu = MainMenu.build()
        Preferences.shared.applyAutosave()
        observers.append(NotificationCenter.default.addObserver(forName: .preferencesChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Preferences.shared.applyAutosave() }
        })
    }

    /// File > New Project… : works with or without a document window.
    @objc func newProject(_ sender: Any?) { ProjectCreation.newProject() }

    /// ⌘, : the Settings window.
    @objc func showSettings(_ sender: Any?) { SettingsWindowController.shared.show() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if isDebugEditor { runEditorDebug(); return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] n in
            let closing = n.object as? NSWindow
            MainActor.assumeIsolated { self?.windowClosed(closing) }
        })
        // Mockup captures: `--open-settings=general|editor|ai` shows that pane of the Settings window.
        if let pane = Self.inlineValue(of: "--open-settings").flatMap(SettingsPane.init(argument:)) {
            SettingsWindowController.shared.show(pane)
            if AiRuntime.isStub, Self.inlineValue(of: "--ai-advanced") != nil { SettingsWindowController.shared.state.assistant?.advanced = true }
            if AiRuntime.isStub, Self.inlineValue(of: "--ai-provider-list") != nil { SettingsWindowController.shared.state.assistant?.providerListOpen = true }
            if AiRuntime.isStub, Self.inlineValue(of: "--ai-speech-list") != nil {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    SettingsWindowController.shared.state.speech?.menu = "settings"
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                if let w = SettingsWindowController.shared.window { self.report(w) }
            }
            return
        }
        if let file = Self.value(after: "--open") {
            let state = Self.parse(Self.value(after: "--shell-state"))
            openForCapture(URL(fileURLWithPath: file), state: state)
            return
        }
        DispatchQueue.main.async { [weak self] in self?.showWelcomeIfNoDocument() }
    }

    /// Quit writes every project's pending changes first (the project is not part of any document's save). A project
    /// that cannot be written is shown: the author chooses between staying (nothing is lost) and quitting anyway.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let failures = ProjectSession.flushAll()
        guard !failures.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = Loc.string("project.quit.title")
        alert.informativeText = failures
            .map { Loc.format("project.write.failed", "\($0.session.name) – \(ProjectSession.describe($0.error))") }
            .joined(separator: "\n")
        alert.addButton(withTitle: Loc.string("project.quit.cancel"))
        alert.addButton(withTitle: Loc.string("project.quit.anyway"))
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWelcomeIfNoDocument(); return false }
        return true
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        NSDocumentController.shared.newDocument(nil)
        return true
    }

    private func windowClosed(_ window: NSWindow?) {
        if window === welcome?.window { return }
        DispatchQueue.main.async { [weak self] in self?.showWelcomeIfNoDocument() }
    }

    private func showWelcomeIfNoDocument() {
        let docs = NSDocumentController.shared.documents
        guard docs.isEmpty else { welcome?.close(); return }
        if welcome == nil { welcome = WelcomeWindowController() }
        welcome?.present()
    }

    // MARK: Capture hook

    private static func parse(_ s: String?) -> [String: String] {
        var out: [String: String] = [:]
        for pair in (s ?? "").split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            out[kv[0]] = kv.count > 1 ? kv[1] : "1"
        }
        return out
    }

    private func openForCapture(_ url: URL, state: [String: String]) {
        NSApp.activate(ignoringOtherApps: true)
        if state["new"] != nil {
            // The File > New path: an untitled document in its own window.
            NSDocumentController.shared.newDocument(nil)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                // `new=1,versions=1`: the Versions sheet of an unsaved document (mockup state `vempty`).
                if state["versions"] != nil, let doc = NSDocumentController.shared.documents.first as? FountainDocument {
                    doc.shellWindowController?.openVersions()
                    try? await Task.sleep(for: .milliseconds(300))
                }
                if let w = NSDocumentController.shared.documents.first?.windowControllers.first?.window { self.report(w) }
            }
            return
        }
        if state["welcome"] != nil {
            // `recents=<file>`: the recent scripts come from that file (one path per line), never from the owner's list.
            // The outcome goes to `<ready-file>.timing`: milliseconds until the window was laid out and drawn (the list
            // is empty or loose at that point), until the locator answered, until every project was listed.
            // The clock starts before the window controller is made, as it does for the unchanged window it is compared with.
            let start = DispatchTime.now().uptimeNanoseconds
            if welcome == nil { welcome = WelcomeWindowController() }
            if let list = state["recents"] {
                let urls = ((try? String(contentsOfFile: list, encoding: .utf8)) ?? "").split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
                welcome?.model.source = { urls }
            }
            showWelcomeIfNoDocument()
            welcome?.window?.contentView?.layoutSubtreeIfNeeded()
            welcome?.window?.displayIfNeeded()
            let paint = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            Task { @MainActor in
                for _ in 0..<100 where self.welcome?.model.resolved != true { try? await Task.sleep(for: .milliseconds(50)) }
                try? await Task.sleep(for: .milliseconds(300))
                let m = self.welcome?.model
                let line = "firstPaintMs=\(paint) locatedMs=\(m?.locatedMilliseconds ?? -1) loadedMs=\(m?.loadedMilliseconds ?? -1) projects=\(m?.projects.count ?? -1) loose=\(m?.looseEntries.count ?? -1)\n"
                if let file = Self.value(after: "--ready-file") { try? Data(line.utf8).write(to: URL(fileURLWithPath: file + ".timing")) }
                if let w = self.welcome?.window { self.report(w) }
            }
            return
        }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { [weak self] doc, _, error in
            MainActor.assumeIsolated {
                guard let self, let doc = doc as? FountainDocument else {
                    FileHandle.standardError.write(Data("open failed: \(String(describing: error))\n".utf8)); return
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(900))
                    guard let wc = doc.shellWindowController else {
                        FileHandle.standardError.write(Data("no window controller: wcs=\(doc.windowControllers) windows=\(NSApp.windows.map { $0.title }) docs=\(NSDocumentController.shared.documents.count)\n".utf8)); return
                    }
                    if state["navigator"] == "0" { doc.session.showNavigator = false }
                    // The captures show it unless told otherwise.
                    doc.session.showInspector = state["inspector"] != "0"
                    doc.session.showSheetInspector = state["inspector"] != "0"
                    if let n = state["notes"] { doc.controller.options.showNotes = n != "0"; wc.displayChanged() }
                    if let t = state["tab"], let tab = InspectorTab(rawValue: t) { doc.session.inspectorTab = tab }
                    if let n = state["scene"].flatMap({ Int($0) }), let sc = doc.session.analysis.scenes.first(where: { $0.number == String(n) }) { wc.goTo(offset: sc.offset) }
                    if let pg = state["page"].flatMap({ Int($0) }) {
                        let m = doc.controller.metrics
                        let clip = doc.controller.scrollView.contentView
                        clip.setBoundsOrigin(NSPoint(x: 0, y: max(0, m.pageTop(pg) - m.deskTop)))
                        doc.controller.scrollView.reflectScrolledClipView(clip)
                    }
                    // Board / Timeline states (`board`, `timeline`, or `view=board`), set after the caret moved
                    // (goTo returns to the script). `group=act|location|character`, `lanes=colour|characters|locations`,
                    // `colour=intExt|timeOfDay|none`, `filter=text`.
                    if let v = state["view"] ?? (state["board"] != nil ? "board" : state["timeline"] != nil ? "timeline" : nil),
                        let view = ShellView(rawValue: v) { doc.session.view = view }
                    if let g = state["group"].flatMap(BoardGrouping.init(rawValue:)) { doc.session.boardGrouping = g }
                    if let l = state["lanes"].flatMap(TimelineLanes.init(rawValue:)) { doc.session.timelineLanes = l }
                    if let c = state["colour"].flatMap(SceneColourMode.init(rawValue:)) { doc.session.colourMode = c }
                    if let f = state["filter"] { doc.session.boardFilter = f }
                    // Bible: `bibletab=characters|locations|notes`, `search=text`, `entry=NAME` (selects that sheet).
                    if let t = state["bibletab"].flatMap(BibleTab.init(rawValue:)) { doc.session.bibleTab = t }
                    if let q = state["search"] { doc.session.bibleSearch = q }
                    if let n = state["entry"], let e = doc.session.bible.entries.first(where: { $0.name == n }) { doc.session.bibleSelection = e.id }
                    // Brief / World: `bibletab=brief|world|canon`, `sees=0` closes the assistant panel, `seesopen=brief+sheets` shows those
                    // parts' texts, `seesfull=1` the whole text, `event=TITLE` selects that event of the chronology.
                    if state["sees"] == "0" { doc.session.assistantSeesOpen = false }
                    if let parts = state["seesopen"] { doc.session.seesExpanded = Set(parts.split(separator: "+").compactMap { ContextPartKey(rawValue: String($0)) }) }
                    if state["seesfull"] != nil { doc.session.seesShowFull = true }
                    if let t = state["event"], let e = doc.session.world.events.first(where: { $0.title == t }) { doc.session.worldSelection = e.id }
                    if state["display"] != nil { doc.session.displayOptionsOpen = true }
                    // `legacyscrollers=1`: every scroll view of the window gets the legacy (always visible) scroller, to check
                    // layouts against a width that flips with the scroller (see ARCHITECTURE, layout pitfalls).
                    if state["legacyscrollers"] != nil, let root = wc.window?.contentView {
                        try? await Task.sleep(for: .milliseconds(300))
                        @MainActor func apply(_ v: NSView) {
                            if let sv = v as? NSScrollView { sv.scrollerStyle = .legacy; sv.autohidesScrollers = false; sv.hasVerticalScroller = true }
                            v.subviews.forEach(apply)
                        }
                        apply(root)
                    }
                    // Export PDF sheet: `export=1`, `exportformat=a4`, `exportmode=script|sides|titlePage`, `exportscenes=1+3`,
                    // `exportwm=TEXT`, `exportnotes=1`, `exportpage=N` (preview page, 1-based), `exportto=/path.pdf` (writes the file).
                    if state["export"] != nil {
                        wc.openExport()
                        if let m = wc.exportModel {
                            if state["exportformat"] == "a4" { m.options.format = .a4 }
                            if let mode = state["exportmode"] {
                                m.options.content = mode == "sides" ? .sides : (mode == "titlePage" ? .titlePageOnly : .script)
                            }
                            if let ids = state["exportscenes"] { m.options.sceneSelection = Set(ids.split(separator: "+").map(String.init)) }
                            if let w = state["exportwm"] { m.options.watermark = w }
                            if state["exportnotes"] != nil { m.options.includeNotes = true }
                            // Revision group (the script must be locked): `exportcolour=pink`, `exportrevmode=header|page|both`,
                            // `exportrevmarks=0`, `exportrevlocked=0`, `exportrevonly=1`.
                            if let c = state["exportcolour"].flatMap(RevisionColour.init(rawValue:)) { m.revisionColour = c }
                            if let r = state["exportrevmode"].flatMap(PDFRevision.ColourMode.init(rawValue:)) { m.revisionColourMode = r }
                            if state["exportrevmarks"] == "0" { m.revisionMarks = false }
                            if state["exportrevlocked"] == "0" { m.revisionLockedPages = false }
                            if state["exportrevonly"] != nil { m.revisionOnlyRevised = true }
                            if state["exportscroll"] != nil { try? await Task.sleep(for: .milliseconds(300)); m.scrollToRevision += 1 }
                            if let n = state["exportpagesfrom"].flatMap({ Int($0) }) { m.pagesOnly = true; m.pageFrom = n; m.pageTo = state["exportpagesto"].flatMap { Int($0) } ?? n }
                            try? await Task.sleep(for: .milliseconds(200))
                            await m.waitUntilRendered()
                            if let n = state["exportpage"].flatMap({ Int($0) }) { m.go(to: n - 1) }
                            if let out = state["exportto"] { try? m.data.write(to: URL(fileURLWithPath: out)) }
                        }
                    }
                    // Versions sheet: `versions=1`, `versionsel=<n>` (select the n-th version, 1-based), `versionscene=<n>` (the n-th row
                    // of the scene list), `versiontake=NAME` (takes a version of the text as it is), `versionsrestore=version|scene`.
                    if state["versions"] != nil {
                        if let name = state["versiontake"] { doc.takeVersion(named: name) }
                        wc.openVersions()
                        if let m = wc.versionsModel {
                            if let n = state["versionsel"].flatMap({ Int($0) }), m.rows.indices.contains(n - 1) { m.selectedID = m.rows[n - 1].id }
                            try? await Task.sleep(for: .milliseconds(600))
                            if let n = state["versionscene"].flatMap({ Int($0) }) { m.selectedRow = n - 1 }
                            try? await Task.sleep(for: .milliseconds(200))
                        }
                    }
                    // Production revision: `lock=1` locks the script, `issue=1` issues a revision, `type=TEXT` (below) then changes the text after
                    // the lock, which marks the changed lines.
                    if state["lock"] != nil { doc.lockForProduction() }
                    if state["issue"] != nil { doc.issueRevision() }
                    if let len = state["select"].flatMap({ Int($0) }) {
                        // The first words of the scene's first action line.
                        let ns = doc.controller.text as NSString
                        let from = doc.controller.textView.selectedRange().location
                        let r = ns.range(of: "An action paragraph", range: NSRange(location: from, length: ns.length - from))
                        if r.location != NSNotFound { doc.controller.setSelection(NSRange(location: r.location + 3, length: len)) }
                    }
                    if let t = state["type"] { doc.controller.type(t) }
                    // Assistant: `selecttext=TEXT` selects that text; `assistant=synonyms|rewrite|ask|review|settings`
                    // (needs `--ai-stub`: the answers come from memory). `review` runs the coherence analysis and
                    // opens the tab on its first finding; `voice=1` / `repetitions=1` also run those sections.
                    if let t = state["selecttext"] {
                        let ns = doc.controller.text as NSString
                        let r = ns.range(of: t)
                        if r.location != NSNotFound { doc.controller.setSelection(r); wc.selectionChanged() }
                    }
                    if let what = state["assistant"], AiRuntime.isStub {
                        let a = wc.assistant
                        switch what {
                        case "synonyms", "rewrite", "ask":
                            a.openTool(ToolSession.Kind(rawValue: what) ?? .synonyms)
                            if what == "ask", let q = state["question"] { a.tool?.question = q.replacingOccurrences(of: "_", with: " "); a.tool?.run() }
                            await Self.settle { a.tool?.busy == false && (what == "ask" ? state["question"] == nil || a.tool?.preview.isEmpty == false : true) }
                        case "review":
                            doc.session.showInspector = true
                            doc.session.inspectorTab = .assistant
                            a.start(.coherence)
                            await Self.settle { !a.isRunning(.coherence) }
                            if state["voice"] != nil { a.expanded.insert(.voice); a.start(.voice); await Self.settle { !a.isRunning(.voice) } }
                            if state["repetitions"] != nil { a.start(.repetitions); await Self.settle { !a.isRunning(.repetitions) } }
                            if state["names"] != nil { a.expanded.insert(.names); a.start(.names); await Self.settle { !a.isRunning(.names) } }
                            else { a.expanded = [.coherence] }
                            if let first = doc.session.assistant.inconsistencies.items.first, let ref = first.references.first { a.reveal(ref, findingID: first.id) }
                        case "settings":
                            wc.openAssistantSettings()
                            if state["test"] != nil, let model = SettingsWindowController.shared.state.assistant {
                                model.testConnection()
                                await Self.settle { model.test != .testing }
                            }
                        default: break
                        }
                    }
                    if let prefix = state["autocomplete"] {
                        try? await Task.sleep(for: .milliseconds(700))  // the panels have settled
                        // The popup as an author meets it: the caret on a new line after a blank one, a prefix typed.
                        let c = doc.controller
                        c.computePlanNow()
                        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
                        let gap = c.text.hasSuffix("\n\n") ? "" : (c.text.hasSuffix("\n") ? "\n" : "\n\n")
                        if !gap.isEmpty { c.type(gap) }
                        c.type(prefix)
                        c.textView.window?.makeFirstResponder(c.textView)
                        c.scrollCaretToTypewriterPosition()
                    }
                    if state["popover"] != nil {
                        // The first note of the page shown: its marker's popover (the inspector is open).
                        try? await Task.sleep(for: .milliseconds(500))
                        if let first = doc.controller.notesLayerFirstMarker { doc.controller.showNotePopover(index: first) }
                    }
                    // Context tab (plan step 5, `tab=context`): the project index is complete before the tab is drawn.
                    if state["tab"] == "context", let project = doc.projectSession {
                        await project.reindexNow()
                        try? await Task.sleep(for: .milliseconds(300))
                    }
                    // Ask the universe (plan step 7, needs `--ai-stub`: the answer is a RECORDED reply of the stub, never a provider's):
                    // `ask=QUESTION_WITH_UNDERSCORES` runs the ask the way the Ask field's ↩ does and waits for the card;
                    // `askpalette=QUERY_WITH_UNDERSCORES` opens ⌘K with that query (the fallback row), nothing is chosen.
                    if let q = state["ask"], AiRuntime.isStub, let project = doc.projectSession {
                        await project.reindexNow()
                        doc.session.showInspector = true
                        doc.session.inspectorTab = .context
                        wc.ask.start(q.replacingOccurrences(of: "_", with: " "))
                        await Self.settle { !wc.ask.running && wc.ask.current != nil }
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                    // Canon (plan step 8, needs `--ai-stub`: the answer is a RECORDED reply of the stub): `canon=1` accepts two recorded facts about
                    // JONAS first (the second is the one the proposal conflicts with), reads the scope (`canonscope=script|collection|project`),
                    // and selects the conflicting proposal. The Run is the one the Run button makes. `canonshow=1` only accepts.
                    if state["canon"] != nil, AiRuntime.isStub, let project = doc.projectSession {
                        await project.reindexNow()
                        if let jonas = project.bible.entries.first(where: { $0.name == "JONAS" }) {
                            let tls = SourceRef(script: "The Last Signal.fountain", scene: "EXT. CITY STREET - NIGHT", quote: "Mara stops under one.")
                            let ep1 = SourceRef(script: "Spin-off/Static — Ep. 1.fountain", scene: "INT. RADIO REPAIR SHOP - DAY", quote: "Never heard one hum unplugged.")
                            project.editCanon("canon.undo.accept") { canon in
                                canon.facts.append(CanonFact(id: "fact-capture-1", sheet: jonas.id, field: "background", text: "They meet for the first time at the crossing.", sources: [tls], acceptedAt: 1))
                                canon.facts.append(CanonFact(id: "fact-capture-2", sheet: jonas.id, field: "role", text: "Never sells a radio he has repaired.", sources: [ep1], acceptedAt: 2))
                                return true
                            }
                        }
                        if state["canonshow"] != nil {
                            doc.session.bibleTab = .characters
                            if let jonas = doc.session.bible.entries.first(where: { $0.name == "JONAS" }) { doc.session.bibleSelection = jonas.id }
                        } else {
                            doc.session.view = .bible
                            doc.session.bibleTab = .canon
                            wc.canonReview.scope = ["script": .script, "project": .project][state["canonscope"] ?? ""] ?? .collection
                            wc.canonReview.start()
                            await Self.settle { !wc.canonReview.running && wc.canonReview.report != nil }
                            if let conflict = wc.canonReview.rows.first(where: \.isConflict) { wc.canonReview.select(conflict) }
                        }
                        await wc.canonReview.refreshSources()
                        try? await Task.sleep(for: .milliseconds(400))
                        // `canonscroll=1`: the inspector's scroll view is scrolled to its end (the Canon section is the last block).
                        if state["canonscroll"] != nil, let root = wc.window?.contentView {
                            @MainActor func scroll(_ v: NSView) {
                                if let sv = v as? NSScrollView, let doc = sv.documentView, sv.convert(sv.bounds, to: nil).minX > (wc.window?.frame.width ?? 0) * 0.7 {
                                    sv.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc.frame.height - sv.contentView.bounds.height)))
                                    sv.reflectScrolledClipView(sv.contentView)
                                }
                                v.subviews.forEach(scroll)
                            }
                            scroll(root)
                            try? await Task.sleep(for: .milliseconds(300))
                        }
                    }
                    // Ideas (plan step 9, needs `--ai-stub`): `ideas=TEXT` selects the card whose text starts with TEXT (`_` = space) and `sparring=1`
                    // makes the three runs of its sparring partner, each the one its Run button makes (the answers are RECORDED replies of the
                    // stub), then looks the cited sources up. `ideaskind=idea|whatIf|question` and `ideascollection=NAME` set the header's filters.
                    if state["ideas"] != nil || state["sparring"] != nil, AiRuntime.isStub, let project = doc.projectSession {
                        await project.reindexNow()
                        if let kind = state["ideaskind"].flatMap(IdeaKindFilter.init(rawValue:)) { doc.session.ideasKindFilter = kind }
                        if let name = state["ideascollection"] { doc.session.ideasCollection = name.replacingOccurrences(of: "_", with: " ") }
                        if let prefix = state["ideas"]?.replacingOccurrences(of: "_", with: " "),
                            let card = doc.session.ideas.cards.first(where: { $0.text.hasPrefix(prefix) }) { doc.session.ideasSelection = card.id }
                        if state["sparring"] != nil, let id = doc.session.ideasSelection {
                            for kind in SparringKind.allCases {
                                wc.ideasBoard.start(kind, card: id)
                                await Self.settle { !wc.ideasBoard.isRunning(.init(card: id, kind: kind)) }
                            }
                            await wc.ideasBoard.refreshSources()
                        }
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                    if let q = state["askpalette"], AiRuntime.isStub {
                        doc.session.paletteOpen = true
                        doc.session.paletteQuery = q.replacingOccurrences(of: "_", with: " ")
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                    // Peek (plan step 5): `peek=NAME` peeks the first cue of NAME at or after the caret, through the resolver and the
                    // card a ⌘-click there uses, 20 times (the last one stays shown); what each cost, from the resolution to the card's
                    // model, goes to `<ready-file>.peek`.
                    if let name = state["peek"], let project = doc.projectSession {
                        await project.reindexNow()
                        try? await Task.sleep(for: .milliseconds(400))
                        let ns = doc.controller.text as NSString
                        let from = doc.controller.textView.selectedRange().location
                        let cue = ns.range(of: "\n" + name + "\n", range: NSRange(location: from, length: ns.length - from))
                        var costs: [Double] = []
                        if cue.location != NSNotFound {
                            for _ in 0..<20 {
                                guard wc.peek(at: cue.location + 1), let cost = wc.lastPeekModelTime else { break }
                                costs.append(Double(cost.components.attoseconds) / 1e15 + Double(cost.components.seconds) * 1000)
                            }
                        }
                        let sorted = costs.sorted()
                        let line = "PEEK shown=\(doc.controller.peekIsShown) desk=\(doc.controller.peekIsOnDesk) n=\(costs.count) "
                            + "medianMs=\(sorted.isEmpty ? -1 : sorted[sorted.count / 2]) maxMs=\(sorted.last ?? -1) firstMs=\(costs.first ?? -1)\n"
                        if let file = Self.value(after: "--ready-file") { try? Data(line.utf8).write(to: URL(fileURLWithPath: file + ".peek")) }
                    }
                    // Bible "Appears in" across scripts: `openscene=<path below the project>@<scene number>` clicks that scene
                    // (it opens the script like any other); the outcome goes to `<ready-file>.openscene`.
                    if let spec = state["openscene"], let at = spec.lastIndex(of: "@"), let project = doc.projectSession {
                        let path = String(spec[..<at]), number = String(spec[spec.index(after: at)...])
                        await project.reindexNow()
                        if let scene = project.index.script(at: path)?.analysis.scenes.first(where: { $0.number == number }) {
                            wc.openScene(inScript: path, offset: scene.offset)
                            try? await Task.sleep(for: .milliseconds(1500))
                            let other = NSDocumentController.shared.documents.compactMap { $0 as? FountainDocument }.first { $0.projectPath == path }
                            let group = wc.window?.tabGroup
                            let line = "OPENSCENE opened=\(other != nil) caret=\(other?.controller.textView.selectedRange().location ?? -1) "
                                + "offset=\(scene.offset) sameWindowTab=\(other?.shellWindowController?.window?.tabGroup === group && (group?.windows.count ?? 0) == 2) "
                                + "documents=\(NSDocumentController.shared.documents.count)\n"
                            if let file = Self.value(after: "--ready-file") { try? Data(line.utf8).write(to: URL(fileURLWithPath: file + ".openscene")) }
                        }
                    }
                    // Project navigation (plan step 4): `projectpopover=1` opens the project block's popover; `newscript=Collection/Name`
                    // (or `Name` for the root) runs "New script in …" without the prompt; `newcollection=Name` runs "New
                    // collection…" without the prompts. The outcome of the first two goes to `<ready-file>.newscript`.
                    if let spec = state["newscript"], let project = doc.projectSession {
                        let parts = spec.split(separator: "/", maxSplits: 1).map(String.init)
                        let (collection, name) = parts.count == 2 ? (parts[0], parts[1]) : (nil, spec)
                        let before = NSDocumentController.shared.documents.count
                        let result = wc.createScript(named: name, in: collection)
                        try? await Task.sleep(for: .milliseconds(1500))
                        var line = "NEWSCRIPT result=\(result) "
                        if case .success(let url) = result {
                            let created = NSDocumentController.shared.documents.compactMap { $0 as? FountainDocument }.first { $0.fileURL == url }
                            let group = wc.window?.tabGroup
                            line += "file=\(FileManager.default.fileExists(atPath: url.path)) parent=\(url.deletingLastPathComponent().lastPathComponent) "
                                + "opened=\(created != nil) sameSession=\(created?.projectSession === project) projectPath=\(created?.projectPath ?? "nil") "
                                + "sameWindowTab=\(created?.shellWindowController?.window?.tabGroup === group && (group?.windows.count ?? 0) == before + 1) "
                                + "tabs=\(group?.windows.count ?? 0) documents=\(NSDocumentController.shared.documents.count) "
                                + "inIndex=\(project.index.scripts.contains { $0.path == created?.projectPath })"
                        }
                        if let file = Self.value(after: "--ready-file") { try? Data((line + "\n").utf8).write(to: URL(fileURLWithPath: file + ".newscript")) }
                    }
                    if let name = state["newcollection"] { wc.createCollection(named: name) }
                    if state["projectpopover"] != nil, let project = doc.projectSession {
                        await project.reindexNow()
                        try? await Task.sleep(for: .milliseconds(300))
                        wc.openProjectPopover()
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                    // Project creation / bible merge sheet: `migrate=create` (the script's folder), `migrate=/abs/folder` (that folder),
                    // `migrate=merge` (this member's companion bible into its project); `migratename=NAME`; `decide=1:l+2:b+3:r`
                    // decides the n-th conflict (l = keep left, r = keep right, b = keep both); `separate=1` keeps the first alias
                    // match separate.
                    if let what = state["migrate"] {
                        if what == "merge" { wc.mergeCompanionBible() } else if what == "create" { wc.createProjectHere() } else {
                            wc.openMigration(MigrationModel(createIn: URL(fileURLWithPath: what)))
                        }
                        if let model = wc.migrationModel {
                            model.loadNow()
                            if let n = state["migratename"] { model.name = n.replacingOccurrences(of: "_", with: " ") }
                            if state["separate"] != nil, let first = model.plan.aliasMatches.first { model.setSeparate(first.id, true) }
                            for pair in (state["decide"] ?? "").split(separator: "+") {
                                let parts = pair.split(separator: ":").map(String.init)
                                guard parts.count == 2, let n = Int(parts[0]), model.plan.conflicts.indices.contains(n - 1) else { continue }
                                let choice: BibleMergeDecision = parts[1] == "r" ? .keepRight : (parts[1] == "b" ? .keepBoth : .keepLeft)
                                model.decide(model.plan.conflicts[n - 1].id, choice)
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                    // Read aloud (needs `--ai-stub`): `read=TEXT` puts the caret before TEXT (`_` = space; `read=1` leaves it) and
                    // presses Play; `readoptions=1` opens the options, `voices=NAME` the voices sheet with that role; `readwait=1`
                    // reports the window only once the reading has ended (the log of `--capture-reading-log=` has the units).
                    if let from = state["read"], AiRuntime.isStub {
                        if from != "1" {
                            let r = (doc.controller.text as NSString).range(of: from.replacingOccurrences(of: "_", with: " "))
                            if r.location != NSNotFound { doc.controller.setSelection(NSRange(location: r.location, length: 0)) }
                        }
                        wc.window?.makeKeyAndOrderFront(nil)
                        wc.readAloud.toggle()
                        try? await Task.sleep(for: .milliseconds(1500))
                        if state["readoptions"] != nil { wc.readAloud.optionsOpen = true }
                        if state["readwait"] != nil {
                            for _ in 0..<150 { if !wc.readAloud.isActive || wc.readAloud.failure != nil { break }; try? await Task.sleep(for: .milliseconds(100)) }
                            let line = "after: active=\(wc.readAloud.isActive) highlight=\(doc.controller.readingMark == nil ? "none" : "still") edited=\(doc.isDocumentEdited) canUndo=\(doc.controller.undoManager.canUndo)\n"
                            if let log = AiRuntime.speech.log, let handle = try? FileHandle(forWritingTo: log) {
                                _ = try? handle.seekToEnd()
                                try? handle.write(contentsOf: Data(line.utf8))
                                try? handle.close()
                            }
                        }
                    }
                    if let role = state["voices"], AiRuntime.isStub {
                        wc.readAloud.openVoices(for: role)
                        try? await Task.sleep(for: .milliseconds(600))
                    }
                    if state["focus"] != nil { wc.setFocus(true) }
                    if state["bench"] != nil {
                        let n = Int(state["bench"] ?? "") ?? 240
                        let report = await ShellBench.run(document: doc, window: wc.window!, keys: n)
                        print(report); fflush(stdout)
                        if let file = Self.value(after: "--ready-file") { try? Data(report.utf8).write(to: URL(fileURLWithPath: file)) }
                        NSApp.terminate(nil)
                        return
                    }
                    if let n = state["openviews"].flatMap({ Int($0) }) {
                        let report = await ShellBench.openViews(document: doc, window: wc.window!, reps: n)
                        print(report); fflush(stdout)
                        if let file = Self.value(after: "--ready-file") { try? Data(report.utf8).write(to: URL(fileURLWithPath: file)) }
                        NSApp.terminate(nil)
                        return
                    }
                    if let q = state["palette"] {
                        doc.session.paletteOpen = true
                        if q != "1" {
                            try? await Task.sleep(for: .milliseconds(400))
                            doc.session.paletteQuery = q
                            // Typed text, not a selected placeholder: put the caret after it.
                            if let field = wc.window?.firstResponder as? NSTextView { field.setSelectedRange(NSRange(location: field.string.utf16.count, length: 0)) }
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(900))
                    if let n = state["tabs"].flatMap({ Int($0) }), n > 1 {
                        for _ in 1..<n {
                            NSDocumentController.shared.newDocument(nil)
                            try? await Task.sleep(for: .milliseconds(900))
                        }
                        // The first document's tab shows the script (select it again).
                        wc.window?.tabGroup?.selectedWindow = wc.window
                    }
                    wc.window?.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .milliseconds(300))
                    if let w = wc.window { self.report(w) }
                }
            }
        }
    }

    /// Waits (at most 15 s) until `done`, then lets the interface settle: the capture states of the assistant.
    @MainActor private static func settle(_ done: @MainActor () -> Bool) async {
        for _ in 0..<150 { if done() { break }; try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(400))
    }

    private func report(_ window: NSWindow) {
        // `frame`: the window on screen, origin at the top left (for a capture that must include child windows: screencapture -R).
        let top = NSScreen.screens.first?.frame.height ?? window.frame.maxY
        let f = window.frame
        let line = "SHELL_READY pid=\(ProcessInfo.processInfo.processIdentifier) window=\(window.windowNumber) frame=\(Int(f.minX)),\(Int(top - f.maxY)),\(Int(f.width)),\(Int(f.height))"
        print(line)
        fflush(stdout)
        if let file = Self.value(after: "--ready-file") { try? Data((line + "\n").utf8).write(to: URL(fileURLWithPath: file)) }
    }

    // MARK: Step 3 debug paths

    private func runEditorDebug() {
        let benchFile = Self.value(after: "--editor-bench")
        guard let file = Self.value(after: "--editor-demo") ?? benchFile else { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let state = Self.parse(Self.value(after: "--demo-state"))
        if let benchFile {
            let count = Self.value(after: "--bench-count").flatMap { Int($0) } ?? 240
            Task { @MainActor in
                let report = await EditorBench.run(file: URL(fileURLWithPath: benchFile), keystrokes: count)
                print(report)
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return
        }
        do {
            let demo = try EditorDemo(file: URL(fileURLWithPath: file), state: state)
            self.demo = demo
            Task { @MainActor in
                await demo.show(state: state)
                let r = demo.screenRect
                print("DEMO_READY pid=\(ProcessInfo.processInfo.processIdentifier) rect=\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))")
                fflush(stdout)
            }
        } catch {
            FileHandle.standardError.write(Data("editor demo: cannot read \(file): \(error)\n".utf8))
            NSApp.terminate(nil)
        }
    }
}
