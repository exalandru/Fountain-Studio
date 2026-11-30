import AppKit
import FountainCore
@testable import FountainEditor
import Testing

/// D13: notes `[[…]]` are never laid out in the page; a marker sits in the right margin, a card on the desk (inspector
/// hidden) or a popover (inspector open) shows the text.
@MainActor @Suite struct MarginNotesTests {
    static func positions(_ c: FountainEditorController) -> [Int: Double] {
        c.computePlanNow()
        c.layoutManager.ensureLayout(for: c.contentStorage.documentRange)
        var ys: [Int: Double] = [:]
        let start = c.contentStorage.documentRange.location
        c.layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { f in
            ys[c.contentStorage.offset(from: start, to: f.rangeInElement.location)] = Double(f.layoutFragmentFrame.minY)
            return true
        }
        return ys
    }

    /// The Notes option does not change the page: same plan, same fragment positions, same text.
    @Test(arguments: EditorFixtures.names + ["notes-script"])
    func theNotesOptionNeverMovesAnything(_ name: String) throws {
        let text = try namedScript(name)
        let on = makeEditor(text) { $0.showNotes = true }
        let off = makeEditor(text) { $0.showNotes = false }
        #expect(Self.positions(on) == Self.positions(off), "\(name): notes changed the layout")
        #expect(on.plan.pageCount == off.plan.pageCount && on.plan.lineSpacing == off.plan.lineSpacing)
        #expect(on.encodedBytes() == Array(text.utf8))
    }

    @Test func noteListMatchesTheText() {
        let text = "Action [[first note]] goes on.\n\n[[ standalone,\ntwo lines ]]\n\nUnterminated [[not a note\n"
        let c = makeEditor(text)
        let notes = c.marginNotes
        #expect(notes.map(\.text) == ["first note", "standalone,\ntwo lines"])
        let ns = text as NSString
        #expect(ns.substring(with: notes[0].range) == "[[first note]]")
        #expect(ns.substring(with: notes[1].core) == "standalone,\ntwo lines")
    }

    @Test func editingACardChangesOnlyTheNoteTextAndIsOneUndoStep() {
        let original = "Before [[ keep my spaces ]] after.\n\nNext.\n"
        let c = makeEditor(original)
        c.computePlanNow()
        let pages = c.plan.pageCount
        #expect(c.setNoteText(index: 0, to: "changed ]] text\n\n\nmore"))
        #expect(c.text == "Before [[ changed ] ] text\nmore ]] after.\n\nNext.\n")
        #expect(c.lex.annotations.filter { $0.kind == .note }.count == 1)
        c.computePlanNow()
        #expect(c.plan.pageCount == pages)
        c.undoManager.undo()
        #expect(c.text == original)
    }

    @Test func placingTheCaretOnANoteNeverRestsInsideIt() {
        let original = "Before [[the note]] after.\n\n[[alone]]\n\nEnd.\n"
        let c = makeEditor(original)
        c.placeCaret(onNote: 0)
        #expect(c.textView.selectedRange() == NSRange(location: 7, length: 0))
        c.placeCaret(onNote: 1)
        let at = c.textView.selectedRange().location
        let alone = (original as NSString).range(of: "[[alone]]")
        #expect(at <= alone.location || at >= NSMaxRange(alone), "caret inside the hidden note line: \(at)")
        #expect(c.text == original)
    }

    private func window(_ c: FountainEditorController, width: CGFloat = 1300) -> NSWindow {
        let w = EditorWindow.make(controller: c, size: NSSize(width: width, height: 900), title: "notes")
        w.makeKeyAndOrderFront(nil)
        return w
    }

    /// Scrolls so that the first note with a row on a sheet (not the title page) is in the middle, and lays out.
    private func showFirstNotes(_ c: FountainEditorController, in w: NSWindow) {
        let first = c.marginNotes.first { $0.range.location > 400 }!
        let loc = c.contentStorage.location(c.contentStorage.documentRange.location, offsetBy: first.range.location)!
        let y = c.layoutManager.textLayoutFragment(for: loc)!.layoutFragmentFrame.minY + c.textView.textContainerOrigin.y
        let clip = c.scrollView.contentView
        clip.setBoundsOrigin(NSPoint(x: 0, y: max(0, y - 300)))
        c.scrollView.reflectScrolledClipView(clip)
        c.layoutManager.textViewportLayoutController.layoutViewport()
        w.displayIfNeeded()
    }

    @Test func markersSitInTheRightMarginAndCardsBesideThePageAlignedWithTheirLines() async throws {
        let c = makeEditor(NotesScript.text())
        c.planDelay = .milliseconds(10)
        let w = window(c)
        defer { w.close() }
        c.notesBesideThePage = true
        await c.layOutWholeDocument()
        showFirstNotes(c, in: w)
        let markers = c.noteMarkerFrames
        let cards = c.noteCardFrames
        #expect(!markers.isEmpty, "no marker in the viewport")
        #expect(cards.count == markers.count)
        let pageLeft = c.pageLeft(width: c.textView.bounds.width)
        let pageRight = pageLeft + c.metrics.pageWidth
        for m in markers { #expect(m.maxX <= pageRight && m.minX > pageRight - 4 * c.metrics.em, "marker \(m) is not in the right margin") }
        for card in cards { #expect(card.minX >= pageRight + 20 && card.width == 230, "card \(card) is not beside the page") }
        for (a, b) in zip(cards, cards.dropFirst()) { #expect(b.minY >= a.maxY, "cards overlap: \(a) \(b)") }
        // A card starts 8 pt above its row (the mockup), or lower when the card above it is in the way.
        for (m, card) in zip(markers, cards) { #expect(card.minY >= m.midY - c.metrics.em / 2 - 8 - 0.5, "card \(card) above its marker \(m)") }
        // The page moved left to make room for the cards.
        #expect(pageLeft < (c.textView.bounds.width - c.metrics.pageWidth) / 2)
        // The text of the page is untouched.
        #expect(c.encodedBytes() == Array(NotesScript.text().utf8))
        // Focus hides markers and cards; so does Notes off.
        c.options.focus = true
        #expect(c.noteMarkerFrames.isEmpty && c.noteCardFrames.isEmpty)
        c.options.focus = false
        #expect(!c.noteMarkerFrames.isEmpty)
        c.options.showNotes = false
        #expect(c.noteMarkerFrames.isEmpty && c.noteCardFrames.isEmpty)
    }

    @Test func withTheInspectorOpenAMarkerOpensThePopoverInsteadOfACard() async throws {
        let c = makeEditor(NotesScript.text())
        c.planDelay = .milliseconds(10)
        let w = window(c, width: 900)
        defer { w.close() }
        c.notesBesideThePage = false
        await c.layOutWholeDocument()
        showFirstNotes(c, in: w)
        #expect(!c.noteMarkerFrames.isEmpty)
        #expect(c.noteCardFrames.isEmpty)
        // Centred page (no room reserved for cards).
        #expect(abs(c.pageLeft(width: c.textView.bounds.width) - (c.textView.bounds.width - c.metrics.pageWidth) / 2) < 0.5)
        let marker = try #require(c.notesLayer.firstMarkerIndex)
        c.markerClicked(marker)
        #expect(c.notesLayer.popoverIsShown)
        c.notesLayer.closePopover()
    }

    /// The whole point: with notes present the displayed breaks are the printed ones, and no row is drawn over another.
    @Test(arguments: ["notes-script", "realistic-script"])
    func noRowOfANoteIsLaidOutInThePage(_ name: String) throws {
        let c = makeEditor(try namedScript(name))
        c.layoutManager.ensureLayout(for: c.contentStorage.documentRange)
        c.computePlanNow()
        // The characters of every note are hidden with attributes (a 0.1 pt clear font), whatever the Notes option.
        let notes = c.marginNotes
        #expect(!notes.isEmpty)
        for note in notes {
            let font = c.textStorage.attribute(.font, at: note.range.location, effectiveRange: nil) as? NSFont
            let color = c.textStorage.attribute(.foregroundColor, at: note.range.location, effectiveRange: nil) as? NSColor
            #expect((font?.pointSize ?? 99) < 1 && color?.alphaComponent == 0, "note at \(note.range.location) is not hidden")
        }
        let rows = NoOverprintTests.drawnRows(c)
        let overlaps = zip(rows, rows.dropFirst()).filter { $1.top < $0.bottom - 0.5 }.count
        #expect(overlaps == 0)
    }
}
