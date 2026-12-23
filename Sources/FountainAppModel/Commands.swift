import Foundation

/// The four views of the toolbar's switcher.
public enum ShellView: String, Sendable, CaseIterable {
    case script, board, timeline, bible, ideas

    public var titleKey: String { "view.\(rawValue)" }
    /// SF Symbol (UI-DIRECTION icon table).
    public var symbol: String {
        switch self {
        case .script: return "doc.text"
        case .board: return "square.grid.2x2"
        case .timeline: return "timeline.selection"
        case .bible: return "book.closed"
        case .ideas: return "lightbulb"
        }
    }
    /// Shown in the empty state of the views that arrive later.
    public var arrivesKey: String? {
        switch self {
        case .script, .ideas: return nil
        case .board: return "view.board.arrives"
        case .timeline: return "view.timeline.arrives"
        case .bible: return "view.bible.arrives"
        }
    }
}

public enum NavigatorTab: String, Sendable, CaseIterable {
    case scenes, characters, locations
    public var titleKey: String { "navigator.\(rawValue)" }
    public var filterKey: String { "navigator.filter.\(rawValue)" }
}

public enum InspectorTab: String, Sendable, CaseIterable {
    /// Scene · Context · Assistant · Stats (plan P7).
    case scene, context, assistant, stats
    public var titleKey: String { "inspector.\(rawValue)" }
}

/// Fountain elements the line bar offers, in the bar's order.
public enum LineElementCommand: Int, Sendable, CaseIterable {
    case scene = 1, action, character, dialogue, parenthetical, transition
    public var titleKey: String {
        switch self {
        case .scene: return "element.scene"
        case .action: return "element.action"
        case .character: return "element.character"
        case .dialogue: return "element.dialogue"
        case .parenthetical: return "element.parenthetical"
        case .transition: return "element.transition"
        }
    }
}

/// A command of the palette and the menu bar. The menu bar binds the key equivalents, the palette
/// shows `shortcut` (display form) and runs the same action.
public enum AppCommand: Hashable, Sendable {
    case newDocument, openDocument, save, saveAs, revert
    case exportPDF
    case createProjectHere
    case showVersions, lockProduction, issueRevision, unlockProduction
    case find, replace
    case showView(ShellView)
    case toggleNavigator, toggleInspector
    case focusMode, typewriterMode
    case toggleNotes, toggleBoneyard, toggleSynopses, toggleSections, toggleSceneNumbers, toggleFormatted
    case setElement(LineElementCommand)
    case commandPalette
    case formatBold, formatItalic, formatUnderline
    case paperNight, paperWhite
    case toggleSectionsAndSynopses
    case zoomOut, zoomIn, actualSize
    /// The assistant: its inspector tab, the selection tools, its settings.
    case showAssistant, assistantSettings, runSynonyms, runRewrite, runAsk
    /// Reading aloud: play / pause / resume, from the scene, the selection, moving about, stop, the voices.
    case readAloud, readScene, readSelection, readPrevious, readNext, readStop, readingVoices

    public var titleKey: String {
        switch self {
        case .newDocument: return "menu.file.new"
        case .openDocument: return "menu.file.open"
        case .save: return "menu.file.save"
        case .saveAs: return "menu.file.saveAs"
        case .revert: return "menu.file.revert"
        case .exportPDF: return "menu.file.exportPdf"
        case .createProjectHere: return "menu.file.createProjectHere"
        case .showVersions: return "menu.file.versions"
        case .lockProduction: return "menu.edit.lockProduction"
        case .issueRevision: return "menu.edit.issueRevision"
        case .unlockProduction: return "menu.edit.unlockProduction"
        case .find: return "menu.edit.find"
        case .replace: return "menu.edit.replace"
        case .showView(let v): return "cmd.show." + v.rawValue
        case .toggleNavigator: return "menu.view.navigator"
        case .toggleInspector: return "menu.view.inspector"
        case .focusMode: return "menu.view.focus"
        case .typewriterMode: return "menu.view.typewriter"
        case .toggleNotes: return "menu.view.notes"
        case .toggleBoneyard: return "menu.view.boneyard"
        case .toggleSynopses: return "menu.view.synopses"
        case .toggleSections: return "menu.view.sections"
        case .toggleSceneNumbers: return "menu.view.sceneNumbers"
        case .toggleFormatted: return "menu.view.formatted"
        case .setElement(let e): return "cmd.line." + String(e.titleKey.dropFirst("element.".count))
        case .commandPalette: return "menu.view.palette"
        case .formatBold: return "menu.format.bold"
        case .formatItalic: return "menu.format.italic"
        case .formatUnderline: return "menu.format.underline"
        case .paperNight: return "menu.view.paperNight"
        case .paperWhite: return "menu.view.paperWhite"
        case .toggleSectionsAndSynopses: return "menu.view.sectionsSynopses"
        case .zoomOut: return "menu.view.zoomOut"
        case .zoomIn: return "menu.view.zoomIn"
        case .actualSize: return "menu.view.actualSize"
        case .showAssistant: return "menu.assistant.show"
        case .assistantSettings: return "menu.assistant.settings"
        case .runSynonyms: return "menu.assistant.synonyms"
        case .runRewrite: return "menu.assistant.rewrite"
        case .runAsk: return "menu.assistant.ask"
        case .readAloud: return "menu.playback.read"
        case .readScene: return "menu.playback.readScene"
        case .readSelection: return "menu.playback.readSelection"
        case .readPrevious: return "menu.playback.previous"
        case .readNext: return "menu.playback.next"
        case .readStop: return "menu.playback.stop"
        case .readingVoices: return "menu.playback.voices"
        }
    }

    /// Key equivalent (character, modifiers), shared by the menu bar and the palette hints. Electron
    /// shortcuts where the Electron build had one (src/main/menu.ts); the mockup's for the rest.
    public var key: (character: String, command: Bool, shift: Bool, option: Bool, control: Bool)? {
        switch self {
        case .newDocument: return ("n", true, false, false, false)
        case .openDocument: return ("o", true, false, false, false)
        case .save: return ("s", true, false, false, false)
        case .saveAs: return ("s", true, true, false, false)
        case .revert: return nil
        // The shortcut of the File menu item since Step 5 (the Electron menu has none).
        case .exportPDF: return ("e", true, true, false, false)
        case .showVersions, .lockProduction, .issueRevision, .unlockProduction, .createProjectHere: return nil
        case .find: return ("f", true, false, false, false)
        case .replace: return ("f", true, false, true, false)
        case .showView(let v):
            let n = ShellView.allCases.firstIndex(of: v)! + 1
            return (String(n), true, false, false, false)
        case .toggleNavigator: return ("s", true, false, false, true)  // ⌃⌘S, the system sidebar key (⌘0 is Actual Size)
        case .toggleInspector: return ("0", true, false, true, false)
        case .focusMode: return ("f", true, true, false, false)
        case .typewriterMode: return ("t", true, false, true, false)  // ⌥⌘T, as the Display options popover of the mockup
        case .toggleNotes, .toggleBoneyard, .toggleSynopses, .toggleSections, .toggleSceneNumbers, .toggleFormatted: return nil
        case .setElement(let e): return (String(e.rawValue), true, false, true, false)
        case .commandPalette: return ("k", true, false, false, false)
        case .formatBold: return ("b", true, false, false, false)
        case .formatItalic: return ("i", true, false, false, false)
        case .formatUnderline: return ("u", true, false, false, false)
        case .zoomOut: return ("-", true, false, false, false)
        case .zoomIn: return ("+", true, false, false, false)
        case .actualSize: return ("0", true, false, false, false)
        case .paperNight, .paperWhite, .toggleSectionsAndSynopses: return nil
        case .showAssistant: return ("a", true, false, true, false)  // ⌥⌘A
        case .assistantSettings: return nil  // ⌘, is the app's Settings window
        case .runSynonyms, .runRewrite, .runAsk: return nil
        case .readAloud: return ("r", true, false, true, false)  // ⌥⌘R
        case .readPrevious: return ("\u{F702}", true, false, true, false)  // ⌥⌘←
        case .readNext: return ("\u{F703}", true, false, true, false)  // ⌥⌘→
        case .readScene, .readSelection, .readStop, .readingVoices: return nil  // Esc stops, outside the menu
        }
    }

    /// SF Symbol drawn in the palette row (UI-DIRECTION icon table where it names one).
    public var symbol: String {
        switch self {
        case .newDocument: return "doc.badge.plus"
        case .openDocument: return "folder"
        case .save, .saveAs, .revert: return "square.and.arrow.down"
        case .exportPDF: return "square.and.arrow.up"
        case .createProjectHere: return "folder.badge.plus"
        case .showVersions: return "clock.arrow.circlepath"
        case .lockProduction: return "lock"
        case .issueRevision: return "lock.rotation"
        case .unlockProduction: return "lock.open"
        case .find, .replace: return "magnifyingglass"
        case .showView(let v): return v.symbol
        case .toggleNavigator: return "sidebar.left"
        case .toggleInspector: return "sidebar.right"
        case .focusMode: return "viewfinder"
        case .typewriterMode: return "text.word.spacing"
        case .toggleNotes: return "text.bubble"
        case .toggleBoneyard, .toggleSynopses, .toggleSections, .toggleSceneNumbers, .toggleFormatted: return "eye"
        case .setElement: return "doc.text"
        case .commandPalette: return "command"
        case .formatBold: return "bold"
        case .formatItalic: return "italic"
        case .formatUnderline: return "underline"
        case .paperNight: return "moon"
        case .paperWhite: return "sun.max"
        case .toggleSectionsAndSynopses: return "eye"
        case .zoomOut: return "minus.magnifyingglass"
        case .zoomIn: return "plus.magnifyingglass"
        case .actualSize: return "1.magnifyingglass"
        case .showAssistant, .runAsk: return "sparkles"
        case .assistantSettings: return "gearshape"
        case .runSynonyms: return "text.magnifyingglass"
        case .runRewrite: return "pencil.line"
        case .readAloud, .readScene, .readSelection: return "play.fill"
        case .readPrevious: return "backward.end.fill"
        case .readNext: return "forward.end.fill"
        case .readStop: return "xmark"
        case .readingVoices: return "person.2"
        }
    }

    /// "⇧⌘T" display form.
    public var shortcut: String? {
        guard let k = key else { return nil }
        return (k.control ? "⌃" : "") + (k.option ? "⌥" : "") + (k.shift ? "⇧" : "") + (k.command ? "⌘" : "")
            + (k.character == "\u{F702}" ? "←" : k.character == "\u{F703}" ? "→" : k.character.uppercased())
    }

    /// Commands the palette offers (menu-only items such as Save As stay in the menu).
    public static let palette: [AppCommand] =
        [.newDocument, .openDocument, .save, .exportPDF, .showVersions, .lockProduction, .issueRevision, .unlockProduction, .find]
        + ShellView.allCases.map { .showView($0) }
        + [.toggleNavigator, .toggleInspector, .focusMode, .typewriterMode,
           .toggleSceneNumbers, .toggleSectionsAndSynopses, .toggleNotes, .toggleBoneyard, .toggleFormatted,
           .paperNight, .paperWhite, .zoomIn, .zoomOut, .actualSize, .formatBold, .formatItalic, .formatUnderline,
           .showAssistant, .runSynonyms, .runRewrite, .runAsk, .assistantSettings,
           .readAloud, .readScene, .readSelection, .readStop, .readingVoices]
        + LineElementCommand.allCases.map { .setElement($0) }
}
