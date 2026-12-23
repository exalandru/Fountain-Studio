import AppKit
import FountainAppModel
import FountainEditor
import FountainStore
import Observation
import SwiftUI

enum SettingsPane: String, CaseIterable {
    case general, editor, ai

    /// `--open-settings=`: `assistant` is the earlier name of the AI pane.
    init?(argument: String) { self.init(rawValue: argument == "assistant" ? "ai" : argument) }

    var height: CGFloat { self == .ai ? 776 : 620 }
    var titleKey: String { "settings." + rawValue }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .editor: return "textformat"
        case .ai: return "sparkles"
        }
    }
}

/// State of the Settings window: the selected pane and the AI pane's model (created when it is first shown).
@MainActor
@Observable
final class SettingsState {
    var pane: SettingsPane
    private(set) var assistant: AssistantSettingsModel?
    private(set) var speech: SpeechSettingsModel?
    let prefs: Preferences
    /// The language the app was launched with: a different choice only applies at the next launch.
    let launchLanguage: AppLanguage
    /// The window follows the pane's height.
    @ObservationIgnored var paneChanged: (SettingsPane) -> Void = { _ in }

    init(pane: SettingsPane = .general, prefs: Preferences = .shared) {
        self.pane = pane
        self.prefs = prefs
        launchLanguage = prefs.language
    }

    func select(_ new: SettingsPane) {
        if pane == .ai, new != .ai { assistant?.commit(); assistant?.cancel(); speech?.commit(); speech?.cancel() }
        pane = new
        if new == .ai, assistant == nil { assistant = AssistantSettingsModel() }
        if new == .ai, speech == nil { speech = SpeechSettingsModel() }
        paneChanged(new)
    }

    func close() {
        // A sign-in waiting for the browser ends with the window: its listener closes.
        assistant?.cancelSignIn()
        assistant?.commit()
        assistant?.cancel()
        assistant = nil
        speech?.commit()
        speech?.cancel()
        speech = nil
    }
}

/// The native ⌘, window (mockup states `general`, `editor`, `raset*`): 760 wide, 776 high for the AI pane and 620 for
/// the others, panes in a segmented control, no Save / Cancel — every control stores at once.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()
    let state = SettingsState()

    private final class Window: NSWindow {
        override func cancelOperation(_ sender: Any?) { performClose(sender) }
    }

    init() {
        let window = Window(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = Loc.string("settings.title")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0x0d / 255, green: 0x11 / 255, blue: 0x17 / 255, alpha: 1)
        window.setFrameAutosaveName("")
        super.init(window: window)
        window.delegate = self
        let hosting = NSHostingView(rootView: SettingsRoot(state: state))
        hosting.sizingOptions = []
        window.contentView = hosting
        window.center()
        positionTrafficLights()
        state.paneChanged = { [weak self] in self?.fit($0) }
    }

    /// The pane's height, the top edge staying where it is.
    private func fit(_ pane: SettingsPane) {
        guard let window, window.frame.height != pane.height else { return }
        var frame = window.frame
        frame.origin.y += frame.height - pane.height
        frame.size.height = pane.height
        window.setFrame(window.screen.map { window.constrainFrameRect(frame, to: $0) } ?? frame, display: true)
        positionTrafficLights()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ pane: SettingsPane = .general) {
        state.select(pane)
        positionTrafficLights()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        // No field starts focused: the pane opens to be read, not with the address selected.
        DispatchQueue.main.async { [weak window] in window?.makeFirstResponder(nil) }
    }

    func windowWillClose(_ notification: Notification) { state.close() }
    func windowDidResize(_ notification: Notification) { positionTrafficLights() }

    /// Centred in the 52 pt header, like the document windows.
    private func positionTrafficLights() {
        guard let window, let close = window.standardWindowButton(.closeButton), let bar = close.superview else { return }
        let wanted = (Theme.toolbarH - close.frame.height) / 2
        var x: CGFloat = 20
        for k in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let b = window.standardWindowButton(k) else { continue }
            b.setFrameOrigin(NSPoint(x: x, y: bar.frame.height - wanted - b.frame.height))
            x += b.frame.width + 8
        }
    }
}

// MARK: Views

struct SettingsRoot: View {
    let state: SettingsState

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(Loc.string(state.pane.titleKey)).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 96)
                Segmented(
                    items: SettingsPane.allCases.map { .init(value: $0, title: Loc.string($0.titleKey), symbol: $0.symbol) },
                    selection: Binding(get: { state.pane }, set: { state.select($0) }),
                    height: Theme.hL)
            }
            .frame(height: Theme.toolbarH)
            .background(Theme.panel)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
            switch state.pane {
            case .general: GeneralPane(state: state)
            case .editor: EditorPane(prefs: state.prefs)
            case .ai:
                if let model = state.assistant, let speech = state.speech { AssistantSettingsPane(model: model, speech: speech) } else { Color.clear }
            }
        }
        .frame(width: 760)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.bg)
        .overlay {
            // Over the whole window, header included (mockup `.ra-plan`).
            if state.pane == .ai, let model = state.assistant { ChatGPTOverlays(model: model) }
        }
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
    }
}

/// Form grammar of UI-DIRECTION: a group is a card with an uppercase heading, a row is a label (+ one-line hint) on
/// the left and its control on the right, 48 high at least.
struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SmallCaps(text: title).padding(.bottom, 6)
            content
        }
        .padding(.horizontal, Theme.s3).padding(.vertical, Theme.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    var hint: String?
    var note: String?
    @ViewBuilder let control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Theme.s2) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Theme.fontSM(.medium)).foregroundStyle(Theme.text)
                    if let hint { Text(hint).font(Theme.fontXS()).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: Theme.s2)
                control
            }
            if let note { Text(note).font(Theme.fontXS()).foregroundStyle(Theme.warn) }
        }
        .frame(minHeight: 48)
    }
}

/// A pop-up of the form grammar (lists longer than four): the current title and a chevron.
struct PickerMenu: View {
    struct Item: Identifiable { let id: String; let title: String }
    let items: [Item]
    let selection: String
    var width: CGFloat = 170
    let select: (String) -> Void

    var body: some View {
        Menu {
            ForEach(items) { item in Button(item.title) { select(item.id) } }
        } label: {
            HStack(spacing: 6) {
                Text(items.first { $0.id == selection }?.title ?? selection).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Theme.faint)
            }
            .font(Theme.fontSM()).padding(.horizontal, 12).frame(width: width, height: Theme.hL)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
        }
        .menuStyle(.button).buttonStyle(.hand).menuIndicator(.hidden).fixedSize()
    }
}

/// `− value +`: a stepper in a bordered field.
struct StepperControl: View {
    let value: String
    var disabled = false
    var help = ""
    var minusDisabled = false
    var plusDisabled = false
    let minus: () -> Void
    let plus: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            IconButton(symbol: "minus", bare: true, disabled: disabled || minusDisabled, action: minus).frame(width: Theme.hL)
            Text(value).font(Theme.mono(Theme.fontSMSize)).foregroundStyle(Theme.text).frame(minWidth: 52)
            IconButton(symbol: "plus", bare: true, disabled: disabled || plusDisabled, action: plus).frame(width: Theme.hL)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
        .opacity(disabled ? 0.4 : 1)
        .help(help)
        .fixedSize()
    }
}

struct GeneralPane: View {
    let state: SettingsState
    private var prefs: Preferences { state.prefs }

    private var languageItems: [PickerMenu.Item] {
        AppLanguage.allCases.map { .init(id: $0.rawValue, title: Loc.string("settings.language." + $0.rawValue)) }
    }

    private var spellingItems: [PickerMenu.Item] {
        SpellingChoice.choices().map { .init(id: $0.id, title: $0.title) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.s3) {
                SettingsGroup(title: Loc.string("settings.group.application")) {
                    SettingsRow(
                        title: Loc.string("settings.language"), hint: Loc.string("settings.language.sub"),
                        note: prefs.language != state.launchLanguage ? Loc.string("settings.language.relaunch") : nil
                    ) {
                        PickerMenu(items: languageItems, selection: prefs.language.rawValue) { id in
                            AppLanguage(rawValue: id).map { prefs.setLanguage($0) }
                        }
                    }
                    SettingsRow(title: Loc.string("settings.spelling"), hint: Loc.string("settings.spelling.sub")) {
                        PickerMenu(items: spellingItems, selection: prefs.spelling, width: 230) { prefs.setSpelling($0) }
                    }
                }
                SettingsGroup(title: Loc.string("settings.group.saving")) {
                    SettingsRow(title: Loc.string("settings.autosave"), hint: Loc.string("settings.autosave.sub")) {
                        Segmented(
                            items: Preferences.autosaveChoices.map { .init(value: $0, title: Loc.string("settings.autosave." + ($0 == 0 ? "off" : String($0)))) },
                            selection: Binding(get: { prefs.autosaveSeconds }, set: { prefs.setAutosave($0) }))
                    }
                    SettingsRow(title: Loc.string("settings.backups"), hint: Loc.string("settings.backups.sub")) {
                        StepperControl(
                            value: String(prefs.backupCount), minusDisabled: prefs.backupCount <= 0, plusDisabled: prefs.backupCount >= BackupChain.maxCount,
                            minus: { prefs.setBackupCount(prefs.backupCount - 1) }, plus: { prefs.setBackupCount(prefs.backupCount + 1) })
                    }
                }
                SettingsGroup(title: Loc.string("settings.group.estimates")) {
                    SettingsRow(title: Loc.string("settings.minutesPerPage"), hint: Loc.string("settings.minutesPerPage.sub")) {
                        StepperControl(
                            value: String(format: "%.1f", locale: Locale(identifier: "en_US"), prefs.minutesPerPage),
                            minusDisabled: prefs.minutesPerPage <= 0.1, plusDisabled: prefs.minutesPerPage >= 10,
                            minus: { prefs.setMinutesPerPage(prefs.minutesPerPage - 0.1) }, plus: { prefs.setMinutesPerPage(prefs.minutesPerPage + 0.1) })
                    }
                }
            }
            .padding(Theme.s4)
        }
        .scrollIndicators(.never)
    }
}

struct EditorPane: View {
    let prefs: Preferences

    private func toggle(_ title: String, _ hint: String? = nil, on: Bool, _ change: @escaping (inout EditorOptions) -> Void) -> some View {
        SettingsRow(title: title, hint: hint) { Switch(on: on) { prefs.editOptions(change) } }
    }

    var body: some View {
        let o = prefs.options
        ScrollView {
            VStack(spacing: Theme.s3) {
                SettingsGroup(title: Loc.string("settings.group.page")) {
                    SettingsRow(title: Loc.string("display.paper")) {
                        Segmented(
                            items: [.init(value: false, title: Loc.string("display.night")), .init(value: true, title: Loc.string("display.white"))],
                            selection: Binding(get: { o.paper == .white }, set: { white in prefs.editOptions { $0.paper = white ? .white : .night } }))
                    }
                    SettingsRow(title: Loc.string("settings.zoom")) {
                        StepperControl(
                            value: ZoomSteps.label(o.zoom),
                            minusDisabled: o.zoom <= ZoomSteps.minimum + 0.0001, plusDisabled: o.zoom >= ZoomSteps.maximum - 0.0001,
                            minus: { prefs.editOptions { $0.zoom = ZoomSteps.smaller(than: $0.zoom) } },
                            plus: { prefs.editOptions { $0.zoom = ZoomSteps.larger(than: $0.zoom) } })
                    }
                    toggle(Loc.string("display.typewriter"), Loc.string("settings.typewriter.sub"), on: o.typewriter) { $0.typewriter.toggle() }
                    SettingsRow(title: Loc.string("settings.lineBar"), hint: Loc.string("settings.lineBar.sub")) {
                        Switch(on: prefs.lineBar) { prefs.setLineBar(!prefs.lineBar) }
                    }
                    toggle(Loc.string("settings.formatted"), Loc.string("settings.formatted.sub"), on: o.formatted) { $0.formatted.toggle() }
                }
                SettingsGroup(title: Loc.string("settings.group.show")) {
                    toggle(Loc.string("display.sceneNumbers"), on: o.showSceneNumbers) { $0.showSceneNumbers.toggle() }
                    toggle(Loc.string("display.notes"), Loc.string("settings.notes.sub"), on: o.showNotes) { $0.showNotes.toggle() }
                    toggle(Loc.string("display.sectionsSynopses"), Loc.string("settings.sections.sub"), on: o.showSections && o.showSynopses) {
                        let on = !($0.showSections && $0.showSynopses)
                        $0.showSections = on
                        $0.showSynopses = on
                    }
                    toggle(Loc.string("display.boneyard"), Loc.string("settings.boneyard.sub"), on: o.showBoneyard) { $0.showBoneyard.toggle() }
                }
            }
            .padding(Theme.s4)
        }
        .scrollIndicators(.never)
    }
}
