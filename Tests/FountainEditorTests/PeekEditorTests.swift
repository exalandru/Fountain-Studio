import AppKit
import FountainCore
@testable import FountainEditor
import Testing

/// Plan step 5 in the editor: the ⌘-click gesture (`PeekGesture`, owner decision: consumed only on a sheet name, AppKit's
/// own otherwise), the routing of `mouseDown` through it, and the card on the desk or in a popover, dismissed by Esc and by
/// typing. Mouse events are never fed into AppKit's tracking loop: a consumed ⌘-click returns before it, and the
/// pass-through cases are checked on the routing function.
@MainActor @Suite(.serialized) struct PeekEditorTests {
    // MARK: The decision (pure)

    @Test func onlyAPlainCommandClickOnANameIsAPeek() {
        var asked = 0
        func name() -> String? { asked += 1; return "mara" }
        #expect(PeekGesture.decide(modifiers: .command, clickCount: 1, mention: name()) == .peek("mara"))
        #expect(PeekGesture.decide(modifiers: [.command, .capsLock], clickCount: 1, mention: name()) == .peek("mara"), "caps lock is not a modifier")
        #expect(PeekGesture.decide(modifiers: .command, clickCount: 1, mention: nil) == .passThrough, "⌘-click elsewhere: discontiguous selection")
        let before = asked
        #expect(PeekGesture.decide(modifiers: [], clickCount: 1, mention: name()) == .passThrough)
        #expect(PeekGesture.decide(modifiers: [.command, .shift], clickCount: 1, mention: name()) == .passThrough)
        #expect(PeekGesture.decide(modifiers: [.command, .option], clickCount: 1, mention: name()) == .passThrough)
        #expect(PeekGesture.decide(modifiers: [.command, .control], clickCount: 1, mention: name()) == .passThrough)
        #expect(PeekGesture.decide(modifiers: .command, clickCount: 2, mention: name()) == .passThrough, "a ⌘-double-click")
        #expect(asked == before, "the mention is resolved only for a plain ⌘-click: a click costs nothing")
    }

    // MARK: In a window

    static let text = """
        INT. RADIO REPAIR SHOP - DAY

        A bell over the door. Mara sets a battered recorder on the bench.

        MARA
        I need you to listen to something.

        JONAS
        I fix radios, Mara. Not ghosts.

        """

    final class Recorder {
        var peeks: [(String, NSRange)] = []
    }

    /// An editor in a window, laid out, whose resolver names MARA (every "MARA"/"Mara" whole word).
    static func editor(width: CGFloat, desk: Bool) async -> (FountainEditorController, NSWindow, Recorder) {
        let c = makeEditor(text)
        c.planDelay = .milliseconds(10)
        let w = EditorWindow.make(controller: c, size: NSSize(width: width, height: 900), title: "peek")
        w.makeKeyAndOrderFront(nil)
        c.notesBesideThePage = desk
        await c.layOutWholeDocument()
        c.layoutManager.textViewportLayoutController.layoutViewport()
        w.displayIfNeeded()
        let ns = text as NSString
        var names: [NSRange] = []
        var from = 0
        while true {
            let r = ns.range(of: "mara", options: .caseInsensitive, range: NSRange(location: from, length: ns.length - from))
            if r.location == NSNotFound { break }
            names.append(r)
            from = NSMaxRange(r)
        }
        c.peekResolver = { offset in
            names.first { $0.location <= offset && offset <= NSMaxRange($0) }.map { ("mara", $0) }
        }
        let rec = Recorder()
        c.onPeek = { id, range in rec.peeks.append((id, range)) }
        return (c, w, rec)
    }

    /// A mouse-down at the middle of `range`'s first rectangle (window coordinates).
    static func click(_ c: FountainEditorController, on range: NSRange, modifiers: NSEvent.ModifierFlags, count: Int = 1, dx: CGFloat = 0) throws -> NSEvent {
        let rect = try #require(c.segmentRects(range).first)
        let p = c.textView.convert(NSPoint(x: rect.midX + dx, y: rect.midY), to: nil)
        return try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: p, modifierFlags: modifiers, timestamp: 0, windowNumber: c.textView.window!.windowNumber,
            context: nil, eventNumber: 0, clickCount: count, pressure: 1))
    }

    @Test func aCommandClickOnANameIsConsumedByMouseDownAndTheSelectionStays() async throws {
        let (c, w, rec) = await Self.editor(width: 1300, desk: true)
        defer { w.close() }
        c.setSelection(NSRange(location: 3, length: 0))
        let cue = (Self.text as NSString).range(of: "MARA")
        // Through the view's own mouseDown: consumed, so AppKit's tracking loop is never entered.
        c.textView.mouseDown(with: try Self.click(c, on: cue, modifiers: .command))
        #expect(rec.peeks.count == 1 && rec.peeks.first?.0 == "mara" && rec.peeks.first?.1 == cue)
        #expect(c.textView.selectedRanges == [NSValue(range: NSRange(location: 3, length: 0))], "the selection neither moved nor extended")
        #expect(c.peekStartedAt != nil)
        // A name in an action line, at a word's end.
        let word = (Self.text as NSString).range(of: "Mara sets")
        #expect(c.routePeek(try Self.click(c, on: NSRange(location: word.location, length: 4), modifiers: .command)))
        #expect(rec.peeks.count == 2)
    }

    @Test func everythingElsePassesThroughToAppKit() async throws {
        let (c, w, rec) = await Self.editor(width: 1300, desk: true)
        defer { w.close() }
        let ns = Self.text as NSString
        let cue = ns.range(of: "MARA")
        #expect(!c.routePeek(try Self.click(c, on: cue, modifiers: [])), "a plain click")
        #expect(!c.routePeek(try Self.click(c, on: cue, modifiers: [.command, .shift])), "⌘⇧-click")
        #expect(!c.routePeek(try Self.click(c, on: cue, modifiers: .command, count: 2)), "⌘-double-click")
        #expect(!c.routePeek(try Self.click(c, on: ns.range(of: "battered"), modifiers: .command)), "⌘-click on a word that names nothing")
        // ⌘-click in the empty part of the cue's row (right of the name): names nothing, even though the nearest
        // character is the name's end.
        #expect(!c.routePeek(try Self.click(c, on: cue, modifiers: .command, dx: 200)))
        // A loose script (no resolver): never a peek.
        c.peekResolver = nil
        #expect(!c.routePeek(try Self.click(c, on: cue, modifiers: .command)))
        #expect(rec.peeks.isEmpty)
    }

    static func card() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 352, height: 300))
        return v
    }

    @Test func onTheDeskTheCardSitsBesideItsLineAndThePageMakesRoom() async throws {
        let (c, w, _) = await Self.editor(width: 1300, desk: true)
        defer { w.close() }
        let width = c.textView.bounds.width
        let centred = c.pageLeft(width: width)
        let cue = (Self.text as NSString).range(of: "MARA")
        c.showPeek(Self.card(), size: NSSize(width: 352, height: 300), range: cue)
        #expect(c.peekIsShown && c.peekIsOnDesk && c.peekPopover == nil)
        let pageLeft = c.pageLeft(width: width)
        #expect(abs(pageLeft - max(0, (width - c.metrics.pageWidth - PeekMetrics.reserve) / 2)) < 0.5, "the mockup's 340 at the right")
        #expect(pageLeft <= centred)
        let frame = try #require(c.peekCardFrame)
        let row = try #require(c.segmentRects(cue).first)
        #expect(abs(frame.minX - (pageLeft + c.metrics.pageWidth + 30)) < 0.5, "30 from the sheet")
        #expect(abs(frame.minY - (row.minY - 30)) < 0.5, "its top 30 above the row")
        #expect(frame.maxX <= width, "on the desk")
        // Esc (the text view's cancelOperation) takes it away and the page comes back.
        c.textView.cancelOperation(nil)
        #expect(!c.peekIsShown && c.peekCardFrame == nil)
        #expect(abs(c.pageLeft(width: width) - centred) < 0.5)
        #expect(c.encodedBytes() == Array(Self.text.utf8), "the text is untouched")
    }

    @Test func withTheInspectorOpenTheCardIsAPopoverOnTheName() async throws {
        let (c, w, _) = await Self.editor(width: 1300, desk: false)
        defer { w.close() }
        let width = c.textView.bounds.width
        let centred = c.pageLeft(width: width)
        c.showPeek(Self.card(), size: NSSize(width: 352, height: 300), range: (Self.text as NSString).range(of: "MARA"))
        #expect(c.peekIsShown && !c.peekIsOnDesk)
        #expect(c.peekPopover?.isShown == true)
        #expect(abs(c.pageLeft(width: width) - centred) < 0.5, "the page does not move")
        #expect(c.dismissPeek())
        #expect(!c.peekIsShown && c.peekPopover == nil)
        #expect(!c.dismissPeek(), "nothing left to dismiss")
    }

    @Test func aDeskTooNarrowFallsBackToThePopover() async throws {
        let (c, w, _) = await Self.editor(width: 1100, desk: true)
        defer { w.close() }
        #expect(!c.peekFitsOnDeskNow)
        c.showPeek(Self.card(), size: NSSize(width: 352, height: 300), range: (Self.text as NSString).range(of: "MARA"))
        #expect(c.peekIsShown && !c.peekIsOnDesk)
        c.dismissPeek()
    }

    @Test func typingClosesThePeekAndAShortcutDoesNot() async throws {
        let (c, w, _) = await Self.editor(width: 1300, desk: true)
        defer { w.close() }
        c.setSelection(NSRange(location: (Self.text as NSString).length, length: 0))
        func key(_ s: String, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: w.windowNumber, context: nil,
                characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: 0)!
        }
        c.showPeek(Self.card(), size: NSSize(width: 352, height: 300), range: (Self.text as NSString).range(of: "MARA"))
        c.textView.keyDown(with: key("c", .command))
        #expect(c.peekIsShown, "⌘C keeps it")
        c.undoManager.beginUndoGrouping()
        c.textView.keyDown(with: key("a"))
        c.undoManager.endUndoGrouping()
        #expect(!c.peekIsShown, "typing closes it")
        #expect(c.text.hasSuffix("a"), "and the key is typed")
    }
}
