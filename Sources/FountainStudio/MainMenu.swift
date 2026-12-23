import AppKit
import FountainAppModel

/// The menu bar, with the Electron build's shortcuts (src/main/menu.ts) where it had one.
@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenuItem(appMenu()))
        main.addItem(submenuItem(fileMenu()))
        main.addItem(submenuItem(editMenu()))
        main.addItem(submenuItem(formatMenu()))
        main.addItem(submenuItem(lineMenu()))
        main.addItem(submenuItem(viewMenu()))
        main.addItem(submenuItem(playbackMenu()))
        main.addItem(submenuItem(assistantMenu()))
        let window = windowMenu()
        main.addItem(submenuItem(window))
        NSApp.windowsMenu = window
        return main
    }

    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "Fountain Studio"
    }

    @discardableResult
    private static func add(
        _ menu: NSMenu, _ key: String, _ action: Selector?, _ equivalent: String = "",
        _ mods: NSEvent.ModifierFlags = [.command], tag: Int = 0, args: [CVarArg] = []
    ) -> NSMenuItem {
        let title = args.isEmpty ? Loc.string(key) : String(format: Loc.string(key), arguments: args)
        let item = NSMenuItem(title: title, action: action, keyEquivalent: equivalent)
        item.keyEquivalentModifierMask = equivalent.isEmpty ? [] : mods
        item.tag = tag
        menu.addItem(item)
        return item
    }

    /// An item bound to an `AppCommand`: runs on the key window's controller, shortcut from the command.
    private static func command(_ menu: NSMenu, _ c: AppCommand, title: String? = nil) {
        let item = NSMenuItem(title: title ?? Loc.string(c.titleKey), action: #selector(DocumentWindowController.performCommand(_:)), keyEquivalent: "")
        if let k = c.key {
            item.keyEquivalent = k.character
            var m: NSEvent.ModifierFlags = []
            if k.command { m.insert(.command) }
            if k.shift { m.insert(.shift) }
            if k.option { m.insert(.option) }
            if k.control { m.insert(.control) }
            item.keyEquivalentModifierMask = m
        }
        item.representedObject = CommandBox(c)
        menu.addItem(item)
    }

    private static func appMenu() -> NSMenu {
        let m = NSMenu(title: appName)
        add(m, "menu.app.about", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), args: [appName])
        m.addItem(.separator())
        add(m, "menu.app.settings", #selector(AppDelegate.showSettings(_:)), ",")
        m.addItem(.separator())
        let services = NSMenuItem(title: Loc.string("menu.app.services"), action: nil, keyEquivalent: "")
        let sm = NSMenu(title: services.title)
        services.submenu = sm
        NSApp.servicesMenu = sm
        m.addItem(services)
        m.addItem(.separator())
        add(m, "menu.app.hide", #selector(NSApplication.hide(_:)), "h", args: [appName])
        add(m, "menu.app.hideOthers", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(m, "menu.app.showAll", #selector(NSApplication.unhideAllApplications(_:)))
        m.addItem(.separator())
        add(m, "menu.app.quit", #selector(NSApplication.terminate(_:)), "q", args: [appName])
        return m
    }

    private static func fileMenu() -> NSMenu {
        let m = NSMenu(title: Loc.string("menu.file"))
        add(m, "menu.file.new", #selector(NSDocumentController.newDocument(_:)), "n")
        add(m, "menu.file.open", #selector(NSDocumentController.openDocument(_:)), "o")
        let recent = NSMenuItem(title: Loc.string("menu.file.openRecent"), action: nil, keyEquivalent: "")
        let rm = NSMenu(title: recent.title)
        // AppKit fills a menu that holds the standard "clear" item with the recent documents.
        let clear = NSMenuItem(title: Loc.string("menu.file.clearRecent"), action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
        rm.addItem(clear)
        recent.submenu = rm
        m.addItem(recent)
        m.addItem(.separator())
        add(m, "menu.file.close", #selector(NSWindow.performClose(_:)), "w")
        add(m, "menu.file.save", #selector(NSDocument.save(_:)), "s")
        add(m, "menu.file.saveAs", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift])
        add(m, "menu.file.revert", #selector(NSDocument.revertToSaved(_:)))
        m.addItem(.separator())
        add(m, "menu.file.newProject", #selector(AppDelegate.newProject(_:)))
        command(m, .createProjectHere)
        m.addItem(.separator())
        command(m, .exportPDF)
        m.addItem(.separator())
        command(m, .showVersions)
        m.addItem(.separator())
        command(m, .lockProduction)
        command(m, .issueRevision)
        command(m, .unlockProduction)
        return m
    }

    private static func editMenu() -> NSMenu {
        let m = NSMenu(title: Loc.string("menu.edit"))
        add(m, "menu.edit.undo", Selector(("undo:")), "z")
        add(m, "menu.edit.redo", Selector(("redo:")), "z", [.command, .shift])
        m.addItem(.separator())
        add(m, "menu.edit.cut", #selector(NSText.cut(_:)), "x")
        add(m, "menu.edit.copy", #selector(NSText.copy(_:)), "c")
        add(m, "menu.edit.paste", #selector(NSText.paste(_:)), "v")
        add(m, "menu.edit.selectAll", #selector(NSText.selectAll(_:)), "a")
        m.addItem(.separator())
        let find = NSMenuItem(title: Loc.string("menu.edit.findMenu"), action: nil, keyEquivalent: "")
        let fm = NSMenu(title: find.title)
        let finder = #selector(NSResponder.performTextFinderAction(_:))
        add(fm, "menu.edit.find", finder, "f", tag: 1)
        add(fm, "menu.edit.findNext", finder, "g", tag: 2)
        add(fm, "menu.edit.findPrevious", finder, "g", [.command, .shift], tag: 3)
        add(fm, "menu.edit.useSelection", finder, "e", tag: 7)
        add(fm, "menu.edit.replace", finder, "f", [.command, .option], tag: 12)
        find.submenu = fm
        m.addItem(find)
        return m
    }

    private static func formatMenu() -> NSMenu {
        let m = NSMenu(title: Loc.string("menu.format"))
        for c in [AppCommand.formatBold, .formatItalic, .formatUnderline] { command(m, c) }
        return m
    }

    private static func lineMenu() -> NSMenu {
        let m = NSMenu(title: Loc.string("menu.line"))
        for e in LineElementCommand.allCases { command(m, .setElement(e), title: Loc.string(e.titleKey)) }
        return m
    }

    private static func viewMenu() -> NSMenu {
        let m = NSMenu(title: Loc.string("menu.view"))
        for v in ShellView.allCases { command(m, .showView(v), title: Loc.string(v.titleKey)) }
        m.addItem(.separator())
        command(m, .toggleNavigator)
        command(m, .toggleInspector)
        let filter = add(m, "menu.view.filter", #selector(DocumentWindowController.focusNavigatorFilter(_:)), "o", [.command, .shift])
        filter.target = nil
        m.addItem(.separator())
        // Every row of the Display options popover, plus the rest of the Electron View menu.
        command(m, .focusMode)
        command(m, .typewriterMode)
        m.addItem(.separator())
        for c in [AppCommand.toggleSceneNumbers, .toggleSectionsAndSynopses, .toggleNotes, .toggleBoneyard, .toggleFormatted] { command(m, c) }
        m.addItem(.separator())
        command(m, .paperNight)
        command(m, .paperWhite)
        m.addItem(.separator())
        command(m, .zoomIn)
        command(m, .zoomOut)
        command(m, .actualSize)
        m.addItem(.separator())
        command(m, .commandPalette)
        m.addItem(.separator())
        add(m, "menu.view.fullScreen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        return m
    }

    /// Reading aloud. The space bar and the media keys are left alone.
    private static func playbackMenu() -> NSMenu {
        let m = NSMenu(title: Loc.string("menu.playback"))
        for c in [AppCommand.readAloud, .readScene, .readSelection] { command(m, c) }
        m.addItem(.separator())
        for c in [AppCommand.readPrevious, .readNext, .readStop] { command(m, c) }
        m.addItem(.separator())
        command(m, .readingVoices)
        return m
    }

    /// The assistant: the three selection tools, the inspector tab and the settings (⌘, as macOS has it).
    private static func assistantMenu() -> NSMenu {
        let m = NSMenu(title: Loc.string("menu.assistant"))
        command(m, .showAssistant)
        m.addItem(.separator())
        for c in [AppCommand.runSynonyms, .runRewrite, .runAsk] { command(m, c) }
        m.addItem(.separator())
        command(m, .assistantSettings)
        return m
    }

    private static func windowMenu() -> NSMenu {
        let m = NSMenu(title: Loc.string("menu.window"))
        add(m, "menu.window.minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(m, "menu.window.zoom", #selector(NSWindow.performZoom(_:)))
        m.addItem(.separator())
        add(m, "menu.window.front", #selector(NSApplication.arrangeInFront(_:)))
        return m
    }
}
