import AppKit
import FountainCore
import Foundation

/// Debug entry: opens the editor on a `.fountain` file in a bare window (`--editor-demo <file>`).
/// The file is never written except by the explicit "Save Copy" command, which writes to a
/// different path (printed) and refuses to overwrite the input.
@MainActor
public final class EditorDemo: NSObject {
    public let controller: FountainEditorController
    public let window: NSWindow
    public let inputURL: URL
    var saveDirectory: URL

    public init(file: URL, state: [String: String] = [:]) throws {
        let bytes = try Data(contentsOf: file)
        let text = decodeFountainText(bytes)
        var options = EditorOptions()
        EditorDemo.apply(state: state, to: &options)
        let size = EditorDemo.size(from: state["size"]) ?? NSSize(width: 1100, height: 900)
        controller = FountainEditorController(text: text, options: options, frame: NSRect(origin: .zero, size: size))
        window = EditorWindow.make(controller: controller, size: size, title: "Editor demo — \(file.lastPathComponent)")
        inputURL = file
        saveDirectory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("fountain-editor-demo", isDirectory: true)
        super.init()
        installMenu()
    }

    static func size(from s: String?) -> NSSize? {
        guard let s else { return nil }
        let p = s.split(separator: "x").compactMap { Double($0) }
        return p.count == 2 ? NSSize(width: p[0], height: p[1]) : nil
    }

    static func apply(state: [String: String], to o: inout EditorOptions) {
        for (k, v) in state {
            let on = ["on", "show", "true", "1", "yes"].contains(v)
            switch k {
            case "paper": o.paper = v == "white" ? .white : .night
            case "format": o.format = v == "a4" ? .a4 : .letter
            case "notes": o.showNotes = on
            case "boneyard": o.showBoneyard = on
            case "synopses": o.showSynopses = on
            case "sections": o.showSections = on
            case "scenenumbers": o.showSceneNumbers = on
            case "formatted": o.formatted = on
            case "focus": o.focus = on
            case "typewriter": o.typewriter = on
            case "cycling": o.elementCycling = on
            case "carried": break
            default: break
            }
        }
    }

    /// Shows the window, waits for the page plan, then applies caret / scroll requests.
    public func show(state: [String: String]) async {
        await controller.layOutWholeDocument(onNeedsIndicator: { [window] in window.makeKeyAndOrderFront(nil) })
        window.makeKeyAndOrderFront(nil)
        controller.textView.layoutSubtreeIfNeeded()
        if let k = state["carried"] {
            // `carried=caret:N` / `carried=sel:N`: the N-th carried line (from 0), caret or the line selected.
            let parts = k.split(separator: ":")
            let n = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            let lines = controller.carriedLines()
            if n < lines.count {
                let c = lines[n]
                if parts.first == "sel" { controller.setSelection(c.range) } else {
                    controller.setSelection(NSRange(location: c.range.location + min(8, c.range.length), length: 0))
                }
                let clip = controller.scrollView.contentView
                let y = max(0, c.drawnTop + controller.textView.textContainerOrigin.y - clip.bounds.height * 0.5 + 40)
                clip.setBoundsOrigin(NSPoint(x: 0, y: y))
                controller.scrollView.reflectScrolledClipView(clip)
                print("DEMO_CARRIED \(n) of \(lines.count) range=\(c.range) drawnTop=\(c.drawnTop)"); fflush(stdout)
            }
        } else if let needle = state["find"] {
            let ns = controller.text as NSString
            let r = ns.range(of: needle)
            if r.location != NSNotFound {
                controller.setSelection(NSRange(location: NSMaxRange(r), length: 0))
                centerCaret()
            }
        } else if let page = state["page"].flatMap({ Int($0) }) {
            scrollToPage(page)
        }
        window.makeFirstResponder(controller.textView)
        window.displayIfNeeded()
        if ProcessInfo.processInfo.environment["DEMO_DEBUG_ROWS"] != nil { debugRows() }
    }

    /// Prints the drawn rows of the fragments of the viewport (diagnostics).
    func debugRows() {
        guard let vr = controller.layoutManager.textViewportLayoutController.viewportRange else { return }
        controller.layoutManager.enumerateTextLayoutFragments(from: vr.location, options: []) { f in
            let sh = (f as? PagedFragment)?.lineShifts() ?? []
            for (i, l) in f.textLineFragments.enumerated() {
                let t = (l.attributedString.string as NSString).substring(with: l.characterRange).replacingOccurrences(of: "\n", with: "|")
                print("ROW y=\(f.layoutFragmentFrame.minY + l.typographicBounds.minY + (i < sh.count ? sh[i] : 0)) raw=\(f.layoutFragmentFrame.minY) shift=\(i < sh.count ? sh[i] : -1) paged=\(f is PagedFragment) \(t.prefix(22))")
            }
            return true
        }
        let cl = controller.contentStorage.documentRange.location
        if let f = controller.layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: 135500)) {
            print("AT135500 line \(controller.lineIndex(containing: controller.contentStorage.offset(from: cl, to: f.rangeInElement.location))) frame \(f.layoutFragmentFrame)")
        }
        if let vr = controller.layoutManager.textViewportLayoutController.viewportRange {
            print("VIEWPORTRANGE lines \(controller.lineIndex(containing: controller.contentStorage.offset(from: cl, to: vr.location)))...\(controller.lineIndex(containing: controller.contentStorage.offset(from: cl, to: vr.endLocation)))")
        }
        print("GAPS \(controller.sheetGaps.gaps.prefix(1)) clip \(controller.scrollView.contentView.bounds) frameH \(controller.textView.frame.height) viewportBounds \(controller.layoutManager.textViewportLayoutController.viewportBounds)"); fflush(stdout)
    }

    func centerCaret() {
        if !controller.options.typewriter {
            controller.scrollCaretToTypewriterPosition()
        }
    }

    public func scrollToPage(_ page: Int) {
        let m = controller.metrics
        let clip = controller.scrollView.contentView
        let y = max(0, m.pageTop(page) - m.deskTop)
        clip.setBoundsOrigin(NSPoint(x: 0, y: y))
        controller.scrollView.reflectScrolledClipView(clip)
    }

    /// Window rectangle in screen coordinates with a top-left origin (for `screencapture -R`).
    public var screenRect: CGRect {
        let f = window.frame
        let h = NSScreen.screens.first?.frame.height ?? f.maxY
        return CGRect(x: f.minX, y: h - f.maxY, width: f.width, height: f.height)
    }

    // MARK: Menu

    func installMenu() {
        let menu = NSMenu(title: "Debug")
        func item(_ title: String, _ action: Selector, key: String = "") {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.target = self
            menu.addItem(i)
        }
        item("Toggle Paper (Night / White)", #selector(togglePaper), key: "p")
        item("Toggle Page (Letter / A4)", #selector(togglePage), key: "a")
        menu.addItem(.separator())
        item("Toggle Notes", #selector(toggleNotes), key: "n")
        item("Toggle Boneyard", #selector(toggleBoneyard), key: "b")
        item("Toggle Synopses", #selector(toggleSynopses))
        item("Toggle Sections", #selector(toggleSections))
        item("Toggle Scene Numbers", #selector(toggleSceneNumbers))
        item("Toggle Formatted Mode", #selector(toggleFormatted), key: "f")
        menu.addItem(.separator())
        item("Toggle Focus", #selector(toggleFocus), key: "d")
        item("Toggle Typewriter", #selector(toggleTypewriter), key: "t")
        item("Toggle ⇥ ↩ Cycling", #selector(toggleCycling))
        menu.addItem(.separator())
        item("Save Copy (debug)…", #selector(saveCopy), key: "s")
        let top = NSMenuItem(title: "Debug", action: nil, keyEquivalent: "")
        top.submenu = menu
        if NSApp.mainMenu == nil { NSApp.mainMenu = NSMenu() }
        NSApp.mainMenu?.addItem(top)
    }

    @objc func togglePaper() { controller.options.paper = controller.options.paper == .night ? .white : .night }
    @objc func togglePage() { controller.options.format = controller.options.format == .letter ? .a4 : .letter }
    @objc func toggleNotes() { controller.options.showNotes.toggle() }
    @objc func toggleBoneyard() { controller.options.showBoneyard.toggle() }
    @objc func toggleSynopses() { controller.options.showSynopses.toggle() }
    @objc func toggleSections() { controller.options.showSections.toggle() }
    @objc func toggleSceneNumbers() { controller.options.showSceneNumbers.toggle() }
    @objc func toggleFormatted() { controller.options.formatted.toggle() }
    @objc func toggleFocus() { controller.options.focus.toggle() }
    @objc func toggleTypewriter() { controller.options.typewriter.toggle() }
    @objc func toggleCycling() { controller.options.elementCycling.toggle() }

    /// Writes the current text next to nothing the user owns: a temp directory, never the input.
    @objc func saveCopy() {
        try? FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        let target = saveDirectory.appendingPathComponent(inputURL.lastPathComponent)
        guard target.standardizedFileURL != inputURL.standardizedFileURL else {
            FileHandle.standardError.write(Data("refusing to overwrite the input file\n".utf8))
            return
        }
        do {
            try controller.save(to: target)
            print("DEMO_SAVED \(target.path)")
        } catch {
            FileHandle.standardError.write(Data("save failed: \(error)\n".utf8))
        }
    }
}
