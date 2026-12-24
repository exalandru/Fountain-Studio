import AppKit
import FountainCore
@testable import FountainEditor
import Testing

/// Styling is incremental: one character in an ordinary action line restyles a bounded number of
/// lines and leaves every other line's attributes untouched.
@MainActor @Suite struct StylingIncrementalityTests {
    @Test func singleCharacterEditInGeneratedScriptRestylesFewLines() throws {
        let text = try EditorFixtures.text("generated-120pages")
        let c = makeEditor(text)
        let lines = c.lex.lines
        #expect(lines.count > 3000)
        // An ordinary action line in the middle of the script.
        var target = lines.count / 2
        while !(lines[target].kind == .action && lines[target].to - lines[target].from > 20) { target += 1 }

        // Snapshot the attributes of every paragraph.
        func snapshot() -> [NSAttributedString] {
            c.lex.lines.indices.map { j in
                let from = c.lex.lines[j].from
                let end = j + 1 < c.lex.lines.count ? c.lex.lines[j + 1].from : c.lex.utf16Count
                return c.textStorage.attributedSubstring(from: NSRange(location: from, length: end - from))
            }
        }
        let before = snapshot()
        c.resetCounters()
        c.setSelection(NSRange(location: lines[target].to, length: 0))
        c.type("x")

        let restyled = c.counters.lastRestyled
        #expect(restyled.count <= 4, "restyled \(restyled.count) lines")
        #expect(restyled.contains(target))
        #expect(c.counters.relexes == 1)
        #expect(c.counters.lastLinesClassified <= 4, "relexed \(c.counters.lastLinesClassified) lines")
        #expect(c.counters.restyledLines == restyled.count)

        let after = snapshot()
        #expect(after.count == before.count)
        var changedOutside = 0
        for j in before.indices where !restyled.contains(j) {
            // Same text, same attributes: compare as attributed strings.
            if !before[j].isEqual(to: after[j]) { changedOutside += 1 }
        }
        #expect(changedOutside == 0, "\(changedOutside) lines outside the restyled range changed")
        print("INCREMENTAL restyled=\(restyled) classified=\(c.counters.lastLinesClassified) of \(lines.count) lines")
    }

    @Test func plansAreAppliedWithoutRestylingTheDocument() throws {
        let c = makeEditor(try EditorFixtures.text("generated-120pages"))
        c.resetCounters()
        c.computePlanNow()
        // One restyled line per page break (spacing on the line before it), never the whole script.
        #expect(c.counters.restyledLines <= 3 * c.plan.pageCount + 2, "restyled \(c.counters.restyledLines)")
        #expect(c.counters.restyledLines > 0)
    }
}

@MainActor @Suite struct UndoTests {
    @Test func oneUndoStepPerCycleAndTypingRestoresExactly() throws {
        let original = "INT. ROOM - DAY\n\nSome action here.\n\nJULIE\nHello there.\n"
        let c = makeEditor(original)
        // Caret at the end of the dialogue line.
        let dialogue = (original as NSString).range(of: "Hello there.")
        c.setSelection(NSRange(location: NSMaxRange(dialogue), length: 0))
        #expect(c.currentElement == .dialogue)

        let t0 = c.text
        #expect(c.cycleElement())  // Dialogue -> Parenthetical
        let t1 = c.text
        #expect(t1 != t0)
        #expect(c.currentElement == .parenthetical)
        #expect(c.cycleElement())  // Parenthetical -> Transition
        let t2 = c.text
        c.type(" more")
        let t3 = c.text
        // One undo undoes the typing only, the next the second cycle, the next the first.
        c.undoManager.undo()
        #expect(c.text == t2)
        c.undoManager.undo()
        #expect(c.text == t1)
        c.undoManager.undo()
        #expect(c.text == t0)
        #expect(!c.undoManager.canUndo)
        #expect(t3 != t2)
        c.undoManager.redo()
        c.undoManager.redo()
        c.undoManager.redo()
        #expect(c.text == t3)
        undoAll(c)
        // Redo is also one step per action.
        c.undoManager.redo()
        #expect(c.text == t1)
    }

    @Test func eachCycleActionIsExactlyOneUndoStep() throws {
        let original = "A line of action.\n"
        let c = makeEditor(original)
        c.setSelection(NSRange(location: 17, length: 0))
        var states = [c.text]
        // Final Draft table: Action -> Character -> Transition -> Scene. Each press changes the
        // line and is exactly one undo step.
        var elements: [BarElement?] = []
        for _ in 0..<3 {
            #expect(c.cycleElement())
            states.append(c.text)
            elements.append(c.currentElement)
        }
        #expect(elements == [.character, .transition, .scene])
        #expect(Set(states).count == states.count, "every cycle must change the line: \(states)")
        for i in stride(from: states.count - 2, through: 0, by: -1) {
            c.undoManager.undo()
            #expect(c.text == states[i], "undo step \(i)")
        }
        #expect(!c.undoManager.canUndo)
    }

    @Test func returnOpensTheNextElementInOneStep() throws {
        let original = "JULIE\nHello.\n"
        let c = makeEditor(original)
        c.setSelection(NSRange(location: 5, length: 0))  // end of the cue
        #expect(c.openNextElement())
        #expect(c.text == "JULIE\n\nHello.\n")
        c.undoManager.undo()
        #expect(c.text == original)
    }
}

@MainActor @Suite struct HiddenTextTests {
    @Test func caretNeverRestsInsideHiddenTextAndTextIsUntouched() throws {
        let original = "First line.\n\n[[a hidden note]]\n\nLast line with [[inline note]] inside.\n"
        let c = makeEditor(original) { $0.showNotes = false }
        let ns = original as NSString
        let note = ns.range(of: "[[a hidden note]]")
        // Click into the middle of the hidden line.
        c.setSelection(NSRange(location: note.location + 5, length: 0))
        let a = c.textView.selectedRange().location
        #expect(a < note.location || a >= NSMaxRange(note) + 1, "caret inside the hidden line: \(a)")
        // Into an inline hidden note.
        let inline = ns.range(of: "[[inline note]]")
        c.setSelection(NSRange(location: inline.location + 4, length: 0))
        let b = c.textView.selectedRange().location
        #expect(b <= inline.location || b >= NSMaxRange(inline), "caret inside the inline note: \(b)")
        // A selection that spans the hidden stretch keeps it (copy is faithful) and its edges are visible.
        c.setSelection(NSRange(location: 3, length: NSMaxRange(note) - 3))
        #expect(c.textView.selectedRange().length >= NSMaxRange(note) - 3)
        #expect(c.text == original)
        // Notes are never laid out in the page (D13): the Notes option shows markers and cards, the text stays hidden
        // and the caret still never rests inside it.
        c.options.showNotes = true
        #expect(c.text == original)
        c.setSelection(NSRange(location: note.location + 5, length: 0))
        let again = c.textView.selectedRange().location
        #expect(again < note.location || again >= NSMaxRange(note) + 1, "caret inside a note with Notes on: \(again)")
    }

    @Test func typingNextToHiddenTextEditsOnlyVisibleCharacters() throws {
        let original = "Before [[note]] after\n"
        let c = makeEditor(original) { $0.showNotes = false }
        c.setSelection(NSRange(location: 7, length: 0))
        c.type("X")
        #expect(c.text == "Before X[[note]] after\n")
        undoAll(c)
        #expect(c.text == original)
    }
}

@MainActor @Suite struct PlanTests {
    @Test func planMatchesPaginationOnTheGeneratedScript() throws {
        let c = makeEditor(try EditorFixtures.text("generated-120pages")) { $0.showNotes = false }
        c.computePlanNow()
        let sp = parseScreenplay(c.lex)
        let pg = paginateScreenplay(sp, options: PaginationOptions(format: .letter, cellWidth: CellWidthProvider.shared.function))
        let title = sp.titlePage.fields.isEmpty ? 0 : 1
        #expect(c.plan.pageCount == pg.pages.count + title)
        #expect(c.plan.pageLabels.count == c.plan.pageCount)
        #expect(c.plan.pageLabels[title + 1] == pg.pages[1].number + ".")
        #expect(c.plan.sceneNumbers.count == sp.scenes.count)
        #expect(c.plan.sceneNumbers == sp.scenes.map(\.number))
        print("PLAN pages=\(pg.pages.count) spacing lines=\(c.plan.lineSpacing.count)")
    }

    /// Displayed page starts equal pagination's: the first element of each page sits on the first
    /// text line of its sheet (notes and boneyard hidden). Every fixture converges 100%.
    @Test(arguments: EditorFixtures.names + ["typesetter-script", "realistic-script", "notes-script", "french-script"])
    func displayedBreaksConvergeToPagination(_ name: String) throws {
        let text = try namedScript(name)
        let c = makeEditor(text)  // Notes on (the default): margin notes take no rows, D13
        c.computePlanNow()
        c.layoutManager.ensureLayout(for: c.contentStorage.documentRange)
        let em = c.metrics.em
        var ys: [Int: Double] = [:]
        let start = c.contentStorage.documentRange.location
        c.layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { f in
            let off = c.contentStorage.offset(from: start, to: f.rangeInElement.location)
            ys[off] = Double((f.layoutFragmentFrame.minY + (f.textLineFragments.first?.typographicBounds.minY ?? 0) + ((f as? PagedFragment)?.lineShifts().first ?? 0)) / em)
            return true
        }
        let sp = parseScreenplay(c.lex)
        let pg = paginateScreenplay(sp, options: PaginationOptions(format: .letter, cellWidth: CellWidthProvider.shared.function))
        let stride = Double(c.metrics.stride / em)
        let offset = sp.titlePage.fields.isEmpty ? 0 : 1
        var checked = 0
        var misplaced = 0
        for (k, p) in pg.pages.enumerated() where k > 0 {
            guard let item = p.items.first(where: { $0.kind != .continued }), let e = item.elementIndex,
                !pg.pages[k - 1].items.contains(where: { $0.elementIndex == e }),
                let y = ys[c.lex.lines[sp.elements[e].line].from]
            else { continue }
            checked += 1
            // A sheet that opens with the `NAME (CONT'D)` cue of a speech carried over has that row first.
            let contdRow = p.items.first?.kind == .continued ? 1.0 : 0.0
            if abs(y - stride * Double(k + offset) - contdRow) > 0.6 { misplaced += 1; print("DETAIL \(name) page \(k) el \(sp.elements[e].kind) line \(sp.elements[e].line) rel \(y - stride * Double(k + offset)) prev \(pg.pages[k-1].items.suffix(2).map { "\($0.kind):\($0.lines.count)" }) used \(pg.pages[k-1].usedLines)") }
        }
        if name == "typesetter-script" { #expect(checked >= 20, "the script must exercise many page breaks") }
        print("CONVERGENCE \(name): pages \(pg.pages.count) element-start breaks checked \(checked) misplaced \(misplaced)")
        // No exceptions: the paginator wraps action-like elements at 60 (Q-width60), like the column.
        #expect(misplaced == 0, "\(name): \(misplaced) breaks off their sheet")
    }

    /// D18, element by element: the lines the paginator counts for an element equal the lines TextKit
    /// lays out for its source lines (elements whose printed text equals their source: no emphasis marks).
    @Test(arguments: EditorFixtures.names + ["typesetter-script", "realistic-script", "french-script"])
    func paginatorWrapsLikeTheTypesetter(_ name: String) throws {
        let text = try namedScript(name)
        let c = makeEditor(text) { $0.showNotes = false }
        c.computePlanNow()
        c.layoutManager.ensureLayout(for: c.contentStorage.documentRange)
        let start = c.contentStorage.documentRange.location
        var visual: [Int: Int] = [:]
        c.layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { f in
            let off = c.contentStorage.offset(from: start, to: f.rangeInElement.location)
            visual[c.lineIndex(containing: off)] = f.textLineFragments.count
            return true
        }
        var compared = 0
        var different: [String] = []
        let screenplay = parseScreenplay(c.lex)
        // Lines that the parser leaves to the title block (invalid keys) are styled as title page text.
        let titleEnd = screenplay.titlePage.fields.isEmpty ? 0 : (c.lex.lines.firstIndex { $0.kind == .empty } ?? 0)
        for e in screenplay.elements where e.line >= titleEnd {
            guard [.action, .dialogue, .parenthetical, .character, .sceneHeading, .transition, .centered].contains(e.kind),
                e.inline.isEmpty || e.inline.map(\.text).joined() == e.text, e.lineCount >= 1,
                // The last paragraph carries the extra line fragment of the final line break.
                e.line + e.lineCount < c.lex.lines.count - 1
            else { continue }
            let rows = (e.line..<(e.line + e.lineCount)).compactMap { visual[$0] }
            guard rows.count == e.lineCount else { continue }
            let counted = wrapElement(e, cellWidth: CellWidthProvider.shared.function).count
            compared += 1
            if counted != rows.reduce(0, +) { different.append("line \(e.line) \(e.kind): paginator \(counted), displayed \(rows.reduce(0, +)): \(e.text.prefix(30))") }
        }
        for d in different.prefix(10) { print("WRAPMISMATCH \(name) \(d)") }
        print("WRAPCHECK \(name): \(compared) elements compared, \(different.count) different")
        #expect(different.isEmpty, "\(name): \(different.count) elements wrap differently from TextKit")
    }

    @Test func planConvergesAfterEditsAndMatchesAFreshOne() async throws {
        let text = try EditorFixtures.text("generated-120pages")
        let c = makeEditor(text)
        c.planDelay = .milliseconds(20)
        await c.waitForPlan()
        let lines = c.lex.lines
        var target = lines.count / 3
        while !(lines[target].kind == .action) { target += 1 }
        c.setSelection(NSRange(location: lines[target].to, length: 0))
        for s in ["a", "b", "\n\nNEW ACTION LINE.", "c"] { c.type(s) }
        #expect(!c.isPlanCurrent)
        await c.waitForPlan()
        #expect(c.isPlanCurrent)
        let fresh = makeEditor(c.text)
        fresh.computePlanNow()
        #expect(c.plan == fresh.plan, "the displayed plan did not converge to a fresh computation")
    }

    @Test func geometryFollowsTheMockup() {
        let m = EditorMetrics(format: .letter)
        #expect(m.em == 14.5)
        #expect(m.pageWidthEm == 51 && m.pageHeightEm == 66)
        #expect(m.leftMarginEm == 9 && m.topMarginEm == 6 && m.columnWidthEm == 36)
        #expect(m.linesPerPage == 54)
        #expect(m.pageWidth == 739.5)
        #expect(EditorMetrics(format: .a4).linesPerPage == 58)
        #expect(abs(EditorMetrics(format: .a4).pageHeightEm - 70.157) < 0.001)
        // 6 lines per inch: 1 em is 1/6 in at print size, the 36 em column is 6 in.
        #expect(m.columnWidthEm / 6 == 6)
    }
}

@MainActor @Suite struct ViewModeTests {
    @Test func focusDimsEverythingButTheCurrentBlock() throws {
        let original = "INT. ROOM - DAY\n\nFirst action.\n\nJULIE\nHello there.\n\nLast action.\n"
        let c = makeEditor(original) { $0.focus = true }
        let ns = original as NSString
        func alpha(of s: String) -> CGFloat {
            let r = ns.range(of: s)
            let color = c.textStorage.attribute(.foregroundColor, at: r.location, effectiveRange: nil) as? NSColor
            return color?.alphaComponent ?? -1
        }
        c.setSelection(NSRange(location: ns.range(of: "Hello").location + 2, length: 0))
        #expect(alpha(of: "Hello there.") == 1)
        #expect(alpha(of: "JULIE") == 1)
        #expect(alpha(of: "First action.") < 0.5)
        #expect(alpha(of: "INT. ROOM") < 0.5)
        c.setSelection(NSRange(location: ns.range(of: "Last").location + 2, length: 0))
        #expect(alpha(of: "Last action.") == 1)
        #expect(alpha(of: "Hello there.") < 0.5)
        c.options.focus = false
        #expect(alpha(of: "Hello there.") == 1 && alpha(of: "First action.") == 1)
        #expect(c.text == original)
    }

    @Test func paperSwitchesColoursOnly() throws {
        let original = "Some action.\n"
        let c = makeEditor(original)
        func ink() -> NSColor? { c.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor }
        let night = ink()?.usingColorSpace(.sRGB)
        c.options.paper = .white
        let white = ink()?.usingColorSpace(.sRGB)
        #expect(night != white)
        #expect(abs((white?.redComponent ?? 0) - CGFloat(0x1b) / 255) < 0.003)
        #expect(abs((night?.redComponent ?? 0) - CGFloat(0xdf) / 255) < 0.003)
        #expect(c.text == original)
    }

    @Test func typewriterKeepsTheCaretLineAtAFixedHeight() throws {
        let text = try EditorFixtures.text("generated-120pages")
        let c = makeEditor(text) { $0.typewriter = true }
        c.scrollView.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        c.computePlanNow()
        let half = c.scrollView.contentView.bounds.height / 2
        var seen: [CGFloat] = []
        let lines = c.lex.lines
        for j in stride(from: 400, to: 3000, by: 377) {
            c.setSelection(NSRange(location: lines[j].to, length: 0))
            c.layoutManager.textViewportLayoutController.layoutViewport()
            if let y = c.caretYInWindowContent { seen.append(y) }
        }
        #expect(seen.count >= 6)
        for y in seen { #expect(abs(y - half) < c.metrics.em * 1.5, "caret at \(y), expected \(half)") }
        // Typing keeps it there.
        c.type("hello")
        if let y = c.caretYInWindowContent { #expect(abs(y - half) < c.metrics.em * 1.5) }
        print("TYPEWRITER caret y values \(seen.map { Int($0) }) target \(Int(half))")
    }
}

/// Waits for tests that need the first plan computation to stay in flight.
final class PlanGate: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var released = false
    private var onMain: [Bool] = []

    var callCount: Int { lock.withLock { calls } }
    var ranOnMain: [Bool] { lock.withLock { onMain } }

    func release() { lock.withLock { released = true } }

    private func enter() -> Int {
        lock.withLock {
            calls += 1
            onMain.append(pthread_main_np() != 0)
            return calls
        }
    }

    private var isReleased: Bool { lock.withLock { released } }

    /// The first call blocks until `release()`, then answers with a marker plan; later calls compute.
    func compute(_ doc: LexDocument, _ hidden: [Bool], _ options: PlanOptions) async -> PagePlan {
        let n = enter()
        if n == 1 {
            while !isReleased { try? await Task.sleep(for: .milliseconds(5)) }
            var marker = PagePlan()
            marker.pageCount = 99
            return marker
        }
        return makePagePlan(document: doc, hidden: hidden, options: options)
    }
}

@MainActor @Suite struct BackgroundPlanTests {
    @Test func staleResultIsDiscardedAndTheNewestIsApplied() async throws {
        let c = makeEditor(try EditorFixtures.text("complet"))
        c.planDelay = .milliseconds(1)
        await c.waitForPlan()
        let gate = PlanGate()
        c.planComputer = { doc, hidden, options in await gate.compute(doc, hidden, options) }
        c.resetCounters()

        c.setSelection(NSRange(location: 3, length: 0))
        c.type("a")  // schedules plan #1: its computation blocks in the gate
        let enterDeadline = ContinuousClock.now + .seconds(600)
        while gate.callCount < 1 && ContinuousClock.now < enterDeadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(gate.callCount == 1)

        c.type("b")  // supersedes #1 while it is in flight
        gate.release()
        await c.waitForPlan()
        // The superseded task counts itself once the gate lets it finish: wait for that event (safety bound only).
        let discardDeadline = ContinuousClock.now + .seconds(600)
        while c.counters.stalePlansDiscarded < 1 && ContinuousClock.now < discardDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(c.counters.stalePlansDiscarded == 1, "the superseded result must be discarded")
        #expect(c.plan.pageCount != 99, "the stale marker plan must never be displayed")
        #expect(c.isPlanCurrent)
        #expect(gate.ranOnMain.allSatisfy { !$0 }, "computation must not run on the main thread")
        let fresh = makeEditor(c.text)
        fresh.computePlanNow()
        #expect(c.plan == fresh.plan)
    }

    @Test func defaultComputationRunsOffTheMainThread() async throws {
        PlanDiagnostics.reset()
        let c = makeEditor(try EditorFixtures.text("generated-120pages"))
        await c.waitForPlan()
        let runs = PlanDiagnostics.computations
        #expect(!runs.isEmpty)
        #expect(runs.allSatisfy { !$0 }, "plan computed on the main thread: \(runs)")
        #expect(c.plan.pageCount > 100)
    }

    @Test func keystrokesDoNotWaitForThePlan() async throws {
        let c = makeEditor(try EditorFixtures.text("generated-120pages"))
        await c.waitForPlan()
        c.planDelay = .milliseconds(50)
        c.setSelection(NSRange(location: 200, length: 0))
        c.type("x")
        #expect(!c.isPlanCurrent, "right after a keystroke the plan is stale: it is recomputed in the background")
        await c.waitForPlan()
        #expect(c.isPlanCurrent)
    }
}

@MainActor @Suite struct PagedFragmentTests {
    /// Paragraphs the paginator splits across two sheets continue on the next one: their later
    /// lines are drawn below the gap, and caret / selection geometry follows them.
    @Test func linesOfASplitParagraphFollowTheGapAndTheCaretFollowsThem() throws {
        let c = makeEditor(CarriedScript.text()) { $0.showNotes = false }
        c.computePlanNow()
        c.layoutManager.ensureLayout(for: c.contentStorage.documentRange)
        let em = c.metrics.em
        let origin = c.textView.textContainerOrigin.y
        let start = c.contentStorage.documentRange.location
        var checked = 0
        var straddlers = 0
        c.layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { f in
            guard let pf = f as? PagedFragment, f.textLineFragments.count > 1 else { return true }
            let shifts = pf.lineShifts()
            guard shifts.contains(where: { $0 > 0 }), shifts.first == 0 else { return true }
            straddlers += 1
            let off = c.contentStorage.offset(from: start, to: f.rangeInElement.location)
            for (i, line) in f.textLineFragments.enumerated() {
                c.setSelection(NSRange(location: off + line.characterRange.location, length: 0))
                guard let rect = c.caretRect() else { continue }
                let expected = f.layoutFragmentFrame.minY + line.typographicBounds.minY + shifts[i] + origin
                #expect(abs(rect.minY - expected) < 0.5, "line \(i): caret \(rect.minY) expected \(expected)")
                checked += 1
            }
            // The next sheet's lines start exactly at a sheet's text top.
            let drawnTop = f.layoutFragmentFrame.minY + f.textLineFragments[shifts.firstIndex { $0 > 0 }!].typographicBounds.minY + shifts.first { $0 > 0 }!
            let sheet = Int((drawnTop / c.metrics.stride).rounded())
            // A sheet that opens with a NAME (CONT'D) line has its text one row lower.
            let continued = sheet < c.plan.startsWithContinued.count && c.plan.startsWithContinued[sheet]
            let expected = CGFloat(sheet) * c.metrics.stride + (continued ? em : 0)
            #expect(abs(drawnTop - expected) < 0.5, "carried line not at a sheet top: \(drawnTop / em) em")
            return true
        }
        #expect(straddlers > 0, "the carried script must contain a split paragraph")
        #expect(checked >= 2 * straddlers)
    }
}

/// `PagedLayoutManager.enumerateTextSegments` once looped forever (it asked the layout manager for
/// a fragment by point from inside the enumeration). Every call must return after a bounded number
/// of callbacks, for every caret position of a script with paragraphs split across sheets, and for
/// ranges that span several fragments.
@MainActor @Suite struct TextSegmentEnumerationTests {
    @Test func enumeratingSegmentsTerminatesAtEveryLocation() throws {
        let c = makeEditor(try EditorFixtures.text("pagination-edge")) { $0.showNotes = false }
        c.computePlanNow()
        c.layoutManager.ensureLayout(for: c.contentStorage.documentRange)
        let doc = c.contentStorage.documentRange
        let start = doc.location
        let length = c.textStorage.length
        var calls = 0
        for offset in stride(from: 0, through: length, by: 1) {
            guard let loc = c.contentStorage.location(start, offsetBy: offset) else { continue }
            var n = 0
            c.layoutManager.enumerateTextSegments(in: NSTextRange(location: loc), type: .standard, options: []) { _, _, _, _ in
                n += 1
                return n < 1000
            }
            #expect(n < 1000, "offset \(offset): enumeration did not stop")
            calls += 1
        }
        // A range over the whole document, both segment types and `.rangeNotRequired`.
        for type in [NSTextLayoutManager.SegmentType.standard, .selection, .highlight] {
            for options in [NSTextLayoutManager.SegmentOptions([]), .rangeNotRequired] {
                var n = 0
                c.layoutManager.enumerateTextSegments(in: doc, type: type, options: options) { _, _, _, _ in
                    n += 1
                    return n < 100_000
                }
                #expect(n > 0 && n < 100_000)
            }
        }
        #expect(calls > 0)
    }
}

/// A script whose long action paragraphs and speeches (single source lines that wrap to several
/// lines) are split across sheets by the paginator. (`generated-120pages` has none: its elements all
/// fit whole.) Also written to disk for the editor capture (see the note in the step 3 report).
enum CarriedScript {
    static func text() -> String {
        let action = "The corridor is long and narrow and the lamps hum, and she walks on past every closed door, counting them under her breath, until the last one stands open and the smell of rain comes in with the draught from the street below."
        let speech = "I told you before and I will tell you again, nobody leaves this house tonight, not the maid, not the cook, not you, and certainly not me, until we have found out which of us took the letter from the desk."
        var out = "Title: Carried\n\n"
        for s in 1...14 {
            out += "INT. HOUSE \(s) - NIGHT\n\n"
            for k in 1...3 {
                out += "\(action) \(s).\(k)\n\nMARC\n(quietly)\n\(speech)\n\n"
            }
        }
        return out
    }
}

/// A script shaped like a real one (own invented text): `#` sections and `=` synopses (hidden by default, so
/// hundreds of collapsed lines), blank lines typed twice, `>centered<` lines in a row, `**bold**` and `*italic*`
/// marks, accents and « » quotes, (V.O.) / (CONT'D) cues, parentheticals, long action paragraphs and long
/// speeches that the paginator splits across sheets, transitions, notes. `generated-120pages` has none of these
/// together: the owner's script drew the first rows of some sheets on top of each other, no fixture did.
enum RealisticScript {
    static func text() -> String {
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(n))
        }
        let words = ["lumière", "couloir", "silence", "valise", "fenêtre", "pluie", "escalier", "regard", "ombre", "voiture",
            "téléphone", "porte", "lampe", "souvenir", "gare", "café", "fumée", "carte", "rideau", "horloge"]
        func sentence(_ n: Int) -> String {
            var w = (0..<n).map { _ in words[next(words.count)] }
            if n > 4 { w[2] = "**\(w[2])**" }
            if n > 6 { w[5] = "*\(w[5])*" }
            return w.joined(separator: " ").prefix(1).uppercased() + w.joined(separator: " ").dropFirst() + "."
        }
        func paragraph() -> String { (0..<(1 + next(5))).map { _ in sentence(6 + next(14)) }.joined(separator: " ") }
        var out = "Title: Ombres\nCredit: écrit par\nAuthor: Ana Test\n\n"
        var scene = 0
        for act in 1...5 {
            out += "# Acte \(act)\n\n= Le résumé de l'acte \(act), invisible dans la page.\n\n"
            for _ in 0..<7 {
                scene += 1
                if next(3) == 0 { out += "## Séquence \(scene)\n\n= Une phrase de synopsis pour la séquence \(scene).\n\n" }
                out += "\(["INT.", "EXT."][next(2)]) \(words[next(words.count)].uppercased()) - \(["JOUR", "NUIT", "SOIR"][next(3)])\n\n"
                if next(2) == 0 { out += "= Synopsis de la scène \(scene).\n\n" }
                for _ in 0..<(2 + next(4)) {
                    switch next(7) {
                    case 0: out += paragraph() + "\n\n\n"  // two blank lines typed
                    case 1: out += "> \(words[next(words.count)].uppercased()) <\n> \(words[next(words.count)].uppercased()) <\n\n"  // centered, no blank between
                    case 2: out += "ANA (V.O.)\n« \(sentence(10 + next(30))) »\n\n"
                    case 3: out += "MARC\n(à voix basse)\n\(sentence(8 + next(40)))\n\nMARC (CONT'D)\n\(sentence(5 + next(12)))\n\n"
                    case 4: out += "\(paragraph())\n\n[[à vérifier : \(sentence(5))]]\n\n"
                    case 5: out += "LÉA\n\(sentence(30 + next(60)))\n\n\n"
                    default: out += paragraph() + "\n\n"
                    }
                }
                if next(3) == 0 { out += "FONDU AU NOIR.\n\n" }
            }
        }
        return out
    }
}

/// `RealisticScript` with notes everywhere (own invented text): at the end of action lines, standalone between
/// elements, inside a speech, two in a row, and one that runs over two lines. Notes are never laid out in the page
/// (D13), so the pages must come out exactly as the same script without them.
enum NotesScript {
    static func text() -> String {
        var out: [String] = []
        for (k, line) in RealisticScript.text().components(separatedBy: "\n").enumerated() {
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            switch k % 13 {
            case 3 where !blank && !line.hasPrefix("#") && !line.hasPrefix("=") && k > 8: out.append(line + " [[note \(k) à la fin de la ligne]]")
            case 5 where blank && k > 8: out.append("[[note \(k) seule entre deux éléments]]")
            case 8 where blank && k > 8: out.append("[[note \(k) première]] [[note \(k) seconde]]")
            case 10 where blank && k > 8: out.append("[[note \(k) sur"); out.append("deux lignes]]")
            default: out.append(line)
            }
        }
        return out.joined(separator: "\n")
    }
}

/// Fixture file or generated script by name.
func namedScript(_ name: String) throws -> String {
    switch name {
    case "typesetter-script": return TypesetterScript.text()
    case "carried-script": return CarriedScript.text()
    case "realistic-script": return RealisticScript.text()
    case "notes-script": return NotesScript.text()
    case "french-script": return FrenchScript.text()
    default: return try EditorFixtures.text(name)
    }
}

/// The caret of a line that a paragraph carried across a sheet gap is reported where the line is
/// drawn: inside the text area of the sheet below the gap, never in the gap.
@MainActor @Suite struct CarriedLineCaretTests {
    @Test(arguments: ["carried-script"])
    func caretOfACarriedLineLiesInTheNextSheetsTextArea(_ name: String) throws {
        let text = name == "carried-script" ? CarriedScript.text() : try EditorFixtures.text(name)
        let c = makeEditor(text) { $0.showNotes = false }
        c.computePlanNow()
        let carried = c.carriedLines()
        #expect(!carried.isEmpty, "\(name) must contain paragraphs split across sheets")
        let m = c.metrics
        var checked = 0
        for line in carried {
            c.setSelection(NSRange(location: line.range.location, length: 0))
            let rect = try #require(c.caretRect())
            // The sheet whose text area holds the caret's vertical middle.
            let sheet = Int(((rect.midY - m.deskTop) / m.stride).rounded(.down))
            #expect(rect.minY >= m.contentTop(sheet) - 0.5, "\(name): caret above the text area of sheet \(sheet)")
            #expect(rect.maxY <= m.contentBottom(sheet) + 0.5, "\(name): caret below the text area of sheet \(sheet)")
            let expectedTop = line.drawnTop + c.textView.textContainerOrigin.y
            #expect(abs(rect.minY - expectedTop) < 0.5, "\(name): caret \(rect.minY) vs drawn line \(expectedTop)")
            // A selection of the carried line is reported there too.
            c.setSelection(line.range)
            var selTop: CGFloat?
            c.layoutManager.enumerateTextSegments(
                in: NSTextRange(
                    location: c.contentStorage.location(c.contentStorage.documentRange.location, offsetBy: line.range.location)!,
                    end: c.contentStorage.location(c.contentStorage.documentRange.location, offsetBy: NSMaxRange(line.range))!)!,
                type: .selection, options: []
            ) { _, f, _, _ in
                if selTop == nil { selTop = f.minY + c.textView.textContainerOrigin.y }
                return true
            }
            // AppKit draws the caret and the selection with `.rangeNotRequired`: same frame.
            let startLoc = c.contentStorage.location(c.contentStorage.documentRange.location, offsetBy: line.range.location)!
            for opts in [NSTextLayoutManager.SegmentOptions([]), .rangeNotRequired] {
                var top: CGFloat?
                c.layoutManager.enumerateTextSegments(in: NSTextRange(location: startLoc), type: .standard, options: opts) { _, f, _, _ in
                    top = f.minY + c.textView.textContainerOrigin.y
                    return false
                }
                #expect(top != nil && abs(top! - rect.minY) < 0.5, "\(name): options \(opts) give another frame than the caret rect")
            }
            if let selTop { #expect(selTop >= m.contentTop(sheet) - 0.5, "\(name): selection above the sheet's text area") }
            checked += 1
        }
        #expect(checked > 0)
        print("CARRIED \(name): \(carried.count) carried lines, all \(checked) inside a sheet text area")
    }
}

/// D18 (printed = displayed): action paragraphs that stress where TextKit and the paginator must
/// agree: a short word before a 70-character word, emoji and 𝄞 symbols, CJK text, combining accents,
/// and lines of exactly 60 cells (and 59 / 61), repeated so that page breaks fall after each of them.
enum TypesetterScript {
    static func text() -> String {
        func spaced(_ n: Int) -> String {  // n characters, a space after every 5th
            var s = ""
            for i in 1...n { s += i % 6 == 0 ? " " : "a" }
            return s
        }
        let paragraphs = [
            "a " + String(repeating: "x", count: 70),
            "I " + String(repeating: "y", count: 40) + " " + String(repeating: "z", count: 61),
            String(repeating: "😀", count: 30) + " " + String(repeating: "😀", count: 30) + " " + String(repeating: "𝄞", count: 30) + " tail",
            String(repeating: "日本語のテキストです。", count: 9),
            "Le café " + String(repeating: "chat ", count: 4) + "日本語のテキスト and some more words to fill the line well past sixty",
            String(repeating: "e\u{301}te\u{301} ", count: 14),
            spaced(59), spaced(60), spaced(61),
            "word word word word word word word word word word word word word word wordxyz",
            String(repeating: "mot ", count: 40),
        ]
        var out = "Title: Typesetter\n\n"
        for round in 0..<25 {
            out += "INT. ROOM \(round) - DAY\n\n"
            for (i, p) in paragraphs.enumerated() { out += p + (i % 3 == 2 ? "\n\nJULIE\n(softly)\nHello there, this is a speech line that is long enough to wrap onto two lines.\n\n" : "\n\n") }
        }
        return out
    }
}

/// No two lines that are drawn on a sheet overlap vertically (a bug once drew the lines after a
/// forced page break all on the row at the top of the sheet).
@MainActor @Suite struct NoOverprintTests {
    struct Row { var top: CGFloat; var bottom: CGFloat; var line: Int; var text: String }

    /// Drawn rows of every visible (non-blank, non-collapsed) line, in container space.
    static func drawnRows(_ c: FountainEditorController) -> [Row] {
        c.layoutManager.ensureLayout(for: c.contentStorage.documentRange)
        let start = c.contentStorage.documentRange.location
        var rows: [Row] = []
        c.layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { f in
            let off = c.contentStorage.offset(from: start, to: f.rangeInElement.location)
            let first = c.lineIndex(containing: off)
            let shifts = (f as? PagedFragment)?.lineShifts() ?? [CGFloat](repeating: 0, count: f.textLineFragments.count)
            let base = (f as? PagedFragment).map { $0.layoutFragmentFrame.minY } ?? f.layoutFragmentFrame.minY
            for (i, l) in f.textLineFragments.enumerated() {
                let text = (l.attributedString.string as NSString).substring(with: l.characterRange)
                guard l.typographicBounds.height > 1, !text.allSatisfy({ $0.isWhitespace || $0.isNewline }) else { continue }
                let top = base + l.typographicBounds.minY + shifts[i]
                rows.append(Row(top: top, bottom: top + l.typographicBounds.height, line: first, text: String(text.prefix(24))))
            }
            return true
        }
        return rows.sorted { $0.top < $1.top }
    }

    /// Elements whose row count in the display differs from the paginator's (a failing run prints which).
    static func wrapDiff(_ c: FountainEditorController) -> String {
        var visual: [Int: Int] = [:]
        let start = c.contentStorage.documentRange.location
        c.layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { f in
            visual[c.lineIndex(containing: c.contentStorage.offset(from: start, to: f.rangeInElement.location))] = f.textLineFragments.count
            return true
        }
        var different: [String] = []
        for e in parseScreenplay(c.lex).elements where [.action, .dialogue, .parenthetical, .character, .sceneHeading, .transition, .centered].contains(e.kind) && e.lineCount == 1 {
            guard let rows = visual[e.line] else { continue }
            let counted = wrapElement(e, cellWidth: CellWidthProvider.shared.function).count
            if counted != rows { different.append("line \(e.line) \(e.kind) paginator \(counted) display \(rows)") }
        }
        return "wrapDiff \(different.count): \(different.prefix(4))"
    }

    @Test(arguments: EditorFixtures.names + ["typesetter-script", "carried-script", "realistic-script", "notes-script"],
        [[false, false], [true, false], [false, true], [true, true]])
    func noTwoDrawnLinesOverlap(_ name: String, _ flags: [Bool]) throws {
        let text = try namedScript(name)
        let c = makeEditor(text) { $0.showNotes = flags[0]; $0.focus = flags[1] }
        // As in the app: the document is laid out first (the plan arrives 150 ms later, in the
        // background), then the plan is applied and the sheets move the lines.
        c.layoutManager.ensureLayout(for: c.contentStorage.documentRange)
        c.computePlanNow()
        c.setSelection(NSRange(location: 0, length: 0))
        let rows = Self.drawnRows(c)
        var bad: [String] = []
        for (a, b) in zip(rows, rows.dropFirst()) where b.top < a.bottom - 0.5 {
            bad.append("line \(a.line) '\(a.text)' [\(a.top)-\(a.bottom)] overlaps line \(b.line) '\(b.text)' [\(b.top)-\(b.bottom)]")
        }
        for d in bad.prefix(6) { print("OVERPRINT \(name) notes=\(flags[0]) focus=\(flags[1]): \(d)") }
        if !bad.isEmpty {
            let w = ["é", "è", "à", "ê", "«", "»", "É", "’"].map { CellWidthProvider.shared.cells(Character($0)) }
            print("OVERPRINT-STATE courierPrime=\(EditorFonts.isCourierPrimeAvailable) cells(é è à ê « » É ’)=\(w) pages=\(c.plan.pageCount) split=\(c.plan.splitLines.count) spacing=\(c.plan.lineSpacing.count) \(Self.wrapDiff(c))")
        }
        #expect(bad.isEmpty, "\(name) notes=\(flags[0]) focus=\(flags[1]): \(bad.count) overlapping line pairs")
    }

    /// Scrolls through the whole document viewport by viewport, as a reader would. Returns the overlapping
    /// line pairs found in any viewport, the drawn top (em) of the first line of every paragraph seen
    /// (by UTF-16 offset; the last value seen wins) and the number of viewports.
    static func scrollThrough(_ c: FountainEditorController) -> (overlaps: [String], ys: [Int: Double], viewports: Int) {
        let clip = c.scrollView.contentView
        let step = max(clip.bounds.height - 40, 100)
        let docStart = c.contentStorage.documentRange.location
        var overlaps: [String] = []
        var ys: [Int: Double] = [:]
        var viewports = 0
        var y: CGFloat = 0
        while y < c.textView.frame.height {
            clip.setBoundsOrigin(NSPoint(x: 0, y: y))
            c.scrollView.reflectScrolledClipView(clip)
            c.layoutManager.textViewportLayoutController.layoutViewport()
            viewports += 1
            var rows: [Row] = []
            if let range = c.layoutManager.textViewportLayoutController.viewportRange {
                let endOffset = c.contentStorage.offset(from: docStart, to: range.endLocation)
                c.layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
                    let off = c.contentStorage.offset(from: docStart, to: f.rangeInElement.location)
                    if off > endOffset { return false }
                    let pf = f as? PagedFragment
                    let shifts = pf?.lineShifts() ?? [CGFloat](repeating: 0, count: f.textLineFragments.count)
                    // Only what is visible counts (the overdraw around it is laid out but not shown).
                    let visibleTop = y - c.textView.textContainerOrigin.y
                    let visibleBottom = visibleTop + clip.bounds.height
                    let fragTop = f.layoutFragmentFrame.minY + shifts.first.map { _ in 0 }!
                    if f.layoutFragmentFrame.maxY + (shifts.last ?? 0) < visibleTop || fragTop > visibleBottom { return true }
                    if fragTop >= visibleTop { ys[off] = Double((f.layoutFragmentFrame.minY + (f.textLineFragments.first?.typographicBounds.minY ?? 0) + (shifts.first ?? 0)) / c.metrics.em) }
                    for (i, l) in f.textLineFragments.enumerated() {
                        let text = (l.attributedString.string as NSString).substring(with: l.characterRange)
                        guard l.typographicBounds.height > 1, !text.allSatisfy({ $0.isWhitespace || $0.isNewline }) else { continue }
                        let top = f.layoutFragmentFrame.minY + l.typographicBounds.minY + shifts[i]
                        rows.append(Row(top: top, bottom: top + l.typographicBounds.height, line: c.lineIndex(containing: off), text: String(text.prefix(24))))
                    }
                    return true
                }
            }
            rows.sort { $0.top < $1.top }
            for (a, b) in zip(rows, rows.dropFirst()) where b.top < a.bottom - 0.5 {
                overlaps.append("viewport at \(y): line \(a.line) '\(a.text)' [\(a.top)-\(a.bottom)] vs line \(b.line) '\(b.text)' [\(b.top)-\(b.bottom)]")
            }
            y += step
        }
        return (overlaps, ys, viewports)
    }

    /// Strict: after typing (at the start, in the middle, at the end) and the plan that follows, a scroll
    /// through the whole document shows no overlapping lines in any viewport, and the page starts it shows
    /// are where the paginator puts them.
    @Test(arguments: ["complet", "pagination-edge", "carried-script", "realistic-script", "notes-script", "generated-120pages"])
    func noTwoDrawnLinesOverlapAfterTyping(_ name: String) async throws {
        let text = try namedScript(name)
        let c = makeEditor(text)
        c.planDelay = .milliseconds(10)
        c.layoutManager.ensureLayout(for: c.contentStorage.documentRange)
        await c.waitForPlan()
        _ = Self.scrollThrough(c)
        for fraction in [0.0, 0.5, 1.0] {
            let at = Int(Double(c.textStorage.length) * fraction)
            c.setSelection(NSRange(location: at, length: 0))
            // (No blank lines before the first element: displayed rows the paginator does not count make
            // a full sheet overflow, a documented limit.)
            c.type((fraction == 0 ? "" : "\n\n") + "An inserted line of action that is long enough to need a second row on the page, yes.\n\n")
            await c.waitForPlan()
            let walk = Self.scrollThrough(c)
            for d in walk.overlaps.prefix(4) { print("OVERPRINT-EDIT \(name) @\(fraction): \(d)") }
            #expect(walk.overlaps.isEmpty, "\(name) after typing at \(fraction): \(walk.overlaps.count) overlapping line pairs in \(walk.viewports) viewports")
            let sp = parseScreenplay(c.lex)
            let pg = paginateScreenplay(sp, options: PaginationOptions(format: .letter, cellWidth: CellWidthProvider.shared.function))
            let stride = Double(c.metrics.stride / c.metrics.em)
            let offset = sp.titlePage.fields.isEmpty ? 0 : 1
            var checked = 0
            var misplaced = 0
            for (k, p) in pg.pages.enumerated() where k > 0 {
                guard let item = p.items.first(where: { $0.kind != .continued }), let e = item.elementIndex,
                    !pg.pages[k - 1].items.contains(where: { $0.elementIndex == e }),
                    let y = walk.ys[c.lex.lines[sp.elements[e].line].from]
                else { continue }
                checked += 1
                let contdRow = p.items.first?.kind == .continued ? 1.0 : 0.0
                if abs(y - stride * Double(k + offset) - contdRow) > 0.6 {
                    misplaced += 1
                    if misplaced <= 3 { print("DETAIL-EDIT \(name) @\(fraction) page \(k) line \(sp.elements[e].line) rel \(y - stride * Double(k + offset))") }
                }
            }
            print("CONVERGENCE-EDIT \(name) @\(fraction): \(checked) page starts seen in the walk, \(misplaced) misplaced")
            #expect(misplaced == 0, "\(name) after typing at \(fraction): \(misplaced) of \(checked) page starts off their sheet")
        }
    }

    /// D20: random jumps (seeded) across the 120-page script after an edit at the top; every viewport
    /// shows exactly what a fresh layout of the same text shows.
    @Test func seededRandomJumpsAfterAnEditShowExactLayout() async throws {
        let c = makeEditor(try EditorFixtures.text("generated-120pages")) { $0.showNotes = false }
        c.planDelay = .milliseconds(10)
        c.layoutManager.ensureLayout(for: c.contentStorage.documentRange)
        await c.waitForPlan()
        c.setSelection(NSRange(location: 0, length: 0))
        c.type("An inserted line of action that is long enough to need a second row on the page, yes.\n\n")
        await c.waitForPlan()
        let fresh = makeEditor(c.text) { $0.showNotes = false }
        fresh.computePlanNow()
        fresh.layoutManager.ensureLayout(for: fresh.contentStorage.documentRange)
        var expected: [Int: Double] = [:]
        let fs = fresh.contentStorage.documentRange.location
        fresh.layoutManager.enumerateTextLayoutFragments(from: fs, options: [.ensuresLayout]) { f in
            expected[fresh.contentStorage.offset(from: fs, to: f.rangeInElement.location)] = Double(f.layoutFragmentFrame.minY / fresh.metrics.em)
            return true
        }
        var state: UInt64 = 0x9E3779B97F4A7C15
        func next() -> Double {  // splitmix64
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
        let clip = c.scrollView.contentView
        let docStart = c.contentStorage.documentRange.location
        let maxY = Double(c.textView.frame.height - clip.bounds.height)
        var worst: [String] = []
        for jump in 0..<30 {
            let y = CGFloat(next() * maxY)
            clip.setBoundsOrigin(NSPoint(x: 0, y: y))
            c.scrollView.reflectScrolledClipView(clip)
            c.layoutManager.textViewportLayoutController.layoutViewport()
            guard let range = c.layoutManager.textViewportLayoutController.viewportRange else { continue }
            let endOffset = c.contentStorage.offset(from: docStart, to: range.endLocation)
            var shown = 0
            var firstBottom: CGFloat?
            var covTop = CGFloat.greatestFiniteMagnitude, covBottom = -CGFloat.greatestFiniteMagnitude
            c.layoutManager.enumerateTextLayoutFragments(from: range.location, options: []) { f in
                let off = c.contentStorage.offset(from: docStart, to: f.rangeInElement.location)
                if off > endOffset { return false }
                shown += 1
                covTop = min(covTop, f.layoutFragmentFrame.minY); covBottom = max(covBottom, f.layoutFragmentFrame.maxY)
                if firstBottom == nil { firstBottom = f.layoutFragmentFrame.maxY }
                if let e = expected[off], abs(e - Double(f.layoutFragmentFrame.minY / c.metrics.em)) > 0.3, worst.count < 5 {
                    worst.append("jump \(jump) to y \(Int(y)): line \(c.lineIndex(containing: off)) at \(f.layoutFragmentFrame.minY / c.metrics.em) expected \(e)")
                }
                return true
            }
            // The fragments TextKit laid out must cover what is visible (an exact frame is no use off screen).
            // (TextKit may move the scroll position a little when it replaces estimated frames by real ones.)
            let visTop = clip.bounds.minY - c.textView.textContainerOrigin.y, visBottom = visTop + clip.bounds.height
            let atEnd = covBottom >= c.textView.frame.height - c.textView.textContainerOrigin.y - 200
            if !c.viewportCoversVisible(top: covTop, firstBottom: firstBottom ?? 0, bottom: covBottom, visTop: visTop, visBottom: visBottom, atEnd: atEnd) { worst.append("jump \(jump) to y \(Int(y)) gaps \(c.sheetGaps.gaps.filter { $0.bottom > visTop - 300 && $0.top < visBottom }.map { "\(Int($0.top))-\(Int($0.bottom))" }) laid out \(Int(covTop))...\(Int(covBottom)) does not cover visible \(Int(visTop))...\(Int(visBottom))") }
                        #expect(shown > 0)
        }
        for w in worst { print("JUMP-MISMATCH \(w)") }
        #expect(worst.isEmpty, "random jumps showed layout that differs from a fresh layout")
    }

    /// D21: with no further input the catch-up brings the valid layout to the end of the document after an
    /// edit at the top, and at open the whole document is laid out before anything is shown.
    @Test func catchUpReachesTheEndOfTheDocumentWithoutInput() async throws {
        let c = makeEditor(try EditorFixtures.text("generated-120pages")) { $0.showNotes = false }
        await c.layOutWholeDocument()
        #expect(c.layoutValidOffset == c.textStorage.length, "open: the whole document is laid out")
        c.planDelay = .milliseconds(10)
        c.setSelection(NSRange(location: 0, length: 0))
        c.type("An inserted line of action that is long enough to need a second row on the page, yes.\n\n")
        await c.waitForPlan()
        // The property is "eventually reaches the end": the loop waits for it, the bound is a safety net only
        // (this suite's tests share one main actor; the speed of the catch-up is measured by BENCH_D21).
        let clock = ContinuousClock()
        let began = clock.now
        while c.layoutValidOffset < c.textStorage.length && clock.now - began < .seconds(600) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(c.layoutValidOffset == c.textStorage.length, "the catch-up did not reach the end")
        #expect(c.counters.catchUpSlices > 1)
        print("CATCHUP-REACHED after \(clock.now - began), slices \(c.counters.catchUpSlices)")
    }

    @Test func theProgressIndicatorAppearsOnlyAboveTheThreshold() {
        let ms = Duration.milliseconds
        let open = LayoutProgressPolicy.openThreshold
        #expect(!LayoutProgressPolicy.shouldShowIndicator(elapsed: ms(5), fraction: 0.1, threshold: open), "too little elapsed to predict")
        #expect(!LayoutProgressPolicy.shouldShowIndicator(elapsed: ms(40), fraction: 0.5, threshold: open), "predicted 80 ms")
        #expect(!LayoutProgressPolicy.shouldShowIndicator(elapsed: ms(75), fraction: 0.5, threshold: open), "predicted exactly 150 ms")
        #expect(LayoutProgressPolicy.shouldShowIndicator(elapsed: ms(80), fraction: 0.5, threshold: open), "predicted 160 ms")
        #expect(!LayoutProgressPolicy.shouldShowIndicator(elapsed: ms(80), fraction: 1, threshold: open), "finished")
        #expect(!LayoutProgressPolicy.shouldShowIndicator(elapsed: ms(80), fraction: 0, threshold: open), "nothing done yet")
        let jump = LayoutProgressPolicy.jumpThreshold
        #expect(LayoutProgressPolicy.shouldShowIndicator(elapsed: ms(60), fraction: 0.5, threshold: jump), "predicted 120 ms > 100 ms")
        #expect(!LayoutProgressPolicy.shouldShowIndicator(elapsed: ms(40), fraction: 0.5, threshold: jump))
    }
}

@MainActor @Suite struct AnticipatedCueEditorTests {
    @Test func returnAfterACueIsOneUndoStepAndTheCueIsShownAsACharacterOnlyWhileTheCaretIsBelow() {
        let original = "Before.\n\nMARC"
        let c = makeEditor(original)
        c.setSelection(NSRange(location: original.utf16.count, length: 0))
        func column(_ line: Int) -> CGFloat {
            let at = c.lex.lines[line].from
            return (c.textStorage.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle)?.firstLineHeadIndent ?? -1
        }
        let actionColumn = column(2)
        #expect(c.openNextElement())
        #expect(c.text == original + "\n", "one break only")
        // The caret is on the empty line below the cue: the cue is drawn as a Character, the text is unchanged.
        #expect(c.lex.lines[2].kind == .action, "the lexer still says Action")
        #expect(column(2) > actionColumn, "drawn as a Character (indented)")
        #expect(c.text == original + "\n")
        // Leaving the line falls back to what the lexer says.
        c.setSelection(NSRange(location: 0, length: 0))
        #expect(column(2) == actionColumn)
        // Back on the empty line: shown again; typing the dialogue makes it a real Character.
        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
        #expect(column(2) > actionColumn)
        c.type("Hello.")
        #expect(c.lex.lines[2].kind == .character)
        // ↩ was one undo step.
        c.undoManager.undo()
        c.undoManager.undo()
        #expect(c.text == original)
    }

    @Test func returnOnTheEmptyLineBelowACueFallsBackToAction() {
        let original = "Before.\n\nMARC\n"
        let c = makeEditor(original)
        c.setSelection(NSRange(location: original.utf16.count, length: 0))
        // ↩ on the empty line is the plain break (not at the end of a non-empty line); the cue is Action again.
        #expect(!c.openNextElement())
        c.type("\n")
        #expect(c.lex.lines[2].kind == .action)
        #expect(c.anticipatedCueLine == nil)
    }
}

/// The title block is displayed as a title page (drawn by the view); its source lines show only while the caret is in them.
@MainActor @Suite struct TitlePageTests {
    static let script = "Title: _**Ombres**_\nCredit: écrit par\nAuthor: Ana Test\nDraft date: 1 mars\nContact: ana@example.org\n\nINT. PLACE - DAY\n\nHello.\n"

    @Test func theSourceLinesAreFoldedAndThePlanCarriesTheBlock() throws {
        let c = makeEditor(Self.script)
        c.computePlanNow()
        let lines = c.lex.lines
        let n = c.titleLineCount
        #expect(n == 5)
        #expect((0..<n).allSatisfy { c.collapsed[$0] }, "title lines are not laid out as source")
        let t = try #require(c.plan.title)
        #expect(t.title == ["Ombres"], "emphasis marks are not drawn")
        #expect(t.credit == ["écrit par"] && t.authors == ["Ana Test"] && t.footerLeft == ["ana@example.org"])
        #expect(t.details.map(\.key) == ["draft date"] && t.details.first?.value == ["1 mars"])
        // The body starts on the sheet after the title page and the paginator's breaks still converge.
        #expect(c.plan.pageCount == 2)
        #expect(lines.count > n)
    }

    @Test func bytesAreNeverTouched() throws {
        let c = makeEditor(Self.script)
        c.computePlanNow()
        #expect(c.encodedBytes() == Array(Self.script.utf8))
        c.editTitlePage()
        #expect(c.encodedBytes() == Array(Self.script.utf8))
        c.setSelection(NSRange(location: c.text.utf16.count, length: 0))
        #expect(c.encodedBytes() == Array(Self.script.utf8))
    }

    @Test func theCaretInTheBlockRevealsItAndLeavingFoldsItAgain() throws {
        let c = makeEditor(Self.script)
        c.computePlanNow()
        let body = (c.text as NSString).range(of: "Hello.").location
        c.setSelection(NSRange(location: body, length: 0))
        #expect(!c.titleRevealed)
        c.editTitlePage()
        #expect(c.titleRevealed)
        #expect((0..<c.titleLineCount).allSatisfy { !c.collapsed[$0] }, "source lines are shown while editing")
        #expect(c.textView.selectedRange().location == 0)
        // Typing in a key line edits the text, as in any other line.
        c.setSelection(NSRange(location: 7, length: 0))
        c.type("X")
        #expect(c.text.hasPrefix("Title: X_**Ombres**_"))
        c.setSelection(NSRange(location: (c.text as NSString).range(of: "Hello.").location, length: 0))
        #expect(!c.titleRevealed)
        #expect((0..<c.titleLineCount).allSatisfy { c.collapsed[$0] })
    }

    @Test func aScriptWithoutATitleBlockHasNoTitlePage() {
        let c = makeEditor("INT. PLACE - DAY\n\nHello.\n")
        c.computePlanNow()
        #expect(c.plan.title == nil && c.titleLineCount == 0 && c.plan.pageCount == 1)
    }

    @Test(arguments: ["complet", "title-only", "title-edge", "title-late"])
    func titleFixturesKeepTheirBytesAndOneTitleSheet(_ name: String) throws {
        let c = makeEditor(try EditorFixtures.text(name))
        c.computePlanNow()
        #expect(c.encodedBytes() == (try EditorFixtures.bytes(name)))
        let sp = parseScreenplay(c.lex)
        #expect((c.plan.title != nil) == !sp.titlePage.fields.isEmpty)
    }
}


/// Synthetic French script (print fix B): action lines of 44...64 characters and dialogue lines of 24...38 characters that
/// end in `?` `!` `:` `;` `»` or carry `«`, so each mark falls at, before and after the wrap column; plus dual-dialogue cues.
enum FrenchScript {
    static func text() -> String {
        func filler(_ n: Int) -> String {
            var s = String(("abcde " as String).prefix(6))
            while s.count < n { s += "abcde " }
            var out = String(s.prefix(n))
            if out.hasSuffix(" ") { out = String(out.dropLast()) + "x" }
            return out
        }
        let tails = [" fois ?", " fois !", " fois :", " fois ;", " « fin »", " fin »", " « fin", " fois ?!"]
        var out = ["INT. CINÉMA - NUIT", ""]
        for n in 44...64 {
            for tail in tails { out += [filler(n) + tail, ""] }
        }
        for (k, n) in (24...38).enumerated() {
            for (j, tail) in tails.enumerated() { out += ["JULIE" + ((k + j) % 3 == 0 ? " ^" : ""), filler(n) + tail, ""] }
        }
        out += ["JULIE", "Tu te souviens de la première fois ?", ""]
        out += ["MARC (V.O.) ^", "Comment oublier ; vraiment : « jamais » !", ""]
        return out.joined(separator: "\n") + "\n"
    }
}

/// Read aloud, the editor's part: the passage is drawn (the storage is untouched) and the page follows it.
@MainActor
struct ReadingMarkTests {
    @Test func theMarkIsDrawnUnderTheTextAndThePageFollowsIt() throws {
        var text = "INT. HALL - DAY\n\n"
        for i in 0..<200 { text += "Action line number \(i).\n\n" }
        text += "MARA\n(softly)\nHere I am.\n\nThe end.\n"
        let c = makeEditor(text)
        c.computePlanNow()
        let before = NSAttributedString(attributedString: c.textStorage)
        let r = (text as NSString).range(of: "Here I am.")
        c.readingMark = ReadingMark(range: r, speech: true)
        let lines = try #require(c.readingLines)
        #expect(c.lex.lines[lines.lowerBound].kind == .character && lines.count == 3)
        c.scrollToReadingMark(animated: false)
        let rect = try #require(c.readingMarkRects.first)
        let visible = c.scrollView.contentView.bounds
        #expect(visible.minY > 1_000 && visible.intersects(rect))
        // Drawn: pixels of the accent's edge strip are in the view's own drawing.
        let bitmap = try #require(c.textView.bitmapImageRepForCachingDisplay(in: rect))
        c.textView.cacheDisplay(in: rect, to: bitmap)
        let edge = try #require(bitmap.colorAt(x: 1, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        #expect(edge.blueComponent > 0.8 && edge.redComponent < 0.6)
        c.readingMark = nil
        #expect(c.readingMarkRects.isEmpty)
        #expect(NSAttributedString(attributedString: c.textStorage).isEqual(to: before) && !c.undoManager.canUndo)
    }
}
