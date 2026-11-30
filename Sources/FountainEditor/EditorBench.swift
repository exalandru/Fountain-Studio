import AppKit
import FountainCore
import Foundation

/// I5 witness: keystroke -> relex -> restyle -> layout of the visible area, measured on an
/// ON-SCREEN window with the keystrokes going through `NSTextView.insertText`. Numbers are
/// recorded, not asserted.
final class HotFlag: @unchecked Sendable { nonisolated(unsafe) var value = false }

@MainActor
public enum EditorBench {
    static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    nonisolated static func turn(for seconds: Double) { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: seconds)) }

    nonisolated static func turn() { RunLoop.current.run(mode: .default, before: Date()) }

    static func threadCPU() -> Int {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return ts.tv_sec * 1_000_000_000 + ts.tv_nsec
    }

    static func summary(_ values: [Double]) -> String {
        let s = values.sorted()
        func q(_ p: Double) -> Double { s[min(s.count - 1, Int(Double(s.count - 1) * p + 0.5))] }
        return String(format: "median %.3f ms  p95 %.3f ms  max %.3f ms  (n=%d)", q(0.5), q(0.95), s.last ?? 0, s.count)
    }

    public static func run(file: URL, keystrokes: Int) async -> String {
        var out: [String] = []
        func log(_ s: String) { out.append("PERF " + s) }
        let clock = ContinuousClock()
        guard let bytes = try? Data(contentsOf: file) else { return "PERF cannot read \(file.path)" }
        let text = decodeFountainText(bytes)
        log("file \(file.lastPathComponent) utf16=\(text.utf16.count) courierPrime=\(EditorFonts.isCourierPrimeAvailable)")

        // Open: controller creation (lex + style whole file) -> window on screen -> first display.
        let t0 = clock.now
        let controller = FountainEditorController(text: text, frame: NSRect(x: 0, y: 0, width: 1100, height: 900))
        let t1 = clock.now
        let window = EditorWindow.make(controller: controller, title: "bench")
        window.makeKeyAndOrderFront(nil)
        controller.textView.layoutSubtreeIfNeeded()
        controller.layoutManager.textViewportLayoutController.layoutViewport()
        window.displayIfNeeded()
        let t2 = clock.now
        log("open: model (lex + style all lines) \(String(format: "%.1f", ms(t1 - t0))) ms; window + first viewport layout + display \(String(format: "%.1f", ms(t2 - t1))) ms; total to first display \(String(format: "%.1f", ms(t2 - t0))) ms")
        await controller.waitForPlan()
        let t3 = clock.now
        window.displayIfNeeded()
        log("open: background page plan applied \(String(format: "%.1f", ms(t3 - t2))) ms after first display (pages \(controller.plan.pageCount), exclusion resets \(controller.counters.exclusionResets))")

        // Pagination recompute (parse from the lexed document + paginate), main-thread synchronous.
        var planTimes: [Double] = []
        for _ in 0..<7 {
            let a = clock.now
            _ = makePagePlan(
                document: controller.lex, hidden: controller.collapsed,
                options: PlanOptions(format: .letter, showNotes: true, showSections: false, showSynopses: false))
            planTimes.append(ms(clock.now - a))
        }
        log("pagination recompute (parse + paginate, whole doc): " + summary(planTimes))

        let alphabet = Array("abcdefghijklmnopqrstuvwxyz ")
        // Ordinary action lines near the top, in the middle and near the end of the script.
        let lines = controller.lex.lines
        func actionLine(from start: Int, step: Int) -> Int {
            var t = start
            while t >= 0, t < lines.count, !(lines[t].kind == .action && lines[t].to - lines[t].from > 20) { t += step }
            return t
        }
        let positions: [(String, Int)] = [
            ("top", actionLine(from: 12, step: 1)), ("middle", actionLine(from: lines.count / 2, step: 1)),
            ("end", actionLine(from: lines.count - 12, step: -1)),
        ]

        func measure(_ label: String, line: Int, gapsOn: Bool, idle: Bool, spin: Bool = false, planOff: Bool = false, hot: Bool = false, turns: Bool = false, turnOnce: Bool = false) async {
            let stop = HotFlag()
            if hot { for _ in 0..<2 { Thread.detachNewThread { while !stop.value {} } } }
            defer { stop.value = true }
            controller.planDelay = .milliseconds(150)
            controller.schedulePlan(immediately: true)
            var afterApply: [Double] = []
            var otherKeys: [Double] = []
            var lastApplied = controller.counters.planApplications
            controller.usesSheetGaps = gapsOn
            controller.applyGeometry()
            controller.setSelection(NSRange(location: controller.lex.lines[line].to, length: 0))
            controller.scrollCaretToTypewriterPosition()
            window.displayIfNeeded()
            await controller.waitForPlan()
            controller.planDelay = planOff ? .seconds(3600) : .milliseconds(150)
            controller.resetCounters()
            var total: [Double] = []
            var cpuT: [Double] = []
            var insertT: [Double] = []
            var layoutT: [Double] = []
            var displayT: [Double] = []
            var relex: [Double] = []
            var restyle: [Double] = []
            var frags: [Int] = []
            for i in 0..<keystrokes {
                let r0 = controller.counters.relexNanos
                let s0 = controller.counters.restyleNanos
                let f0 = controller.counters.fragmentsCreated
                let cpu0 = Self.threadCPU()
                let a = clock.now
                controller.type(String(alphabet[i % alphabet.count]))
                let b = clock.now
                controller.layoutManager.textViewportLayoutController.layoutViewport()
                let c = clock.now
                window.displayIfNeeded()
                let d = clock.now
                total.append(ms(d - a))
                cpuT.append(Double(Self.threadCPU() - cpu0) / 1e6)
                if controller.counters.planApplications != lastApplied { afterApply.append(ms(d - a)); lastApplied = controller.counters.planApplications } else { otherKeys.append(ms(d - a)) }
                insertT.append(ms(b - a))
                layoutT.append(ms(c - b))
                displayT.append(ms(d - c))
                relex.append(Double(controller.counters.relexNanos - r0) / 1e6)
                restyle.append(Double(controller.counters.restyleNanos - s0) / 1e6)
                frags.append(controller.counters.fragmentsCreated - f0)
                if turnOnce {
                    Self.turn()
                } else if turns {
                    let until = clock.now + .milliseconds(30)
                    while clock.now < until { Self.turn() }
                } else if spin {
                    // Same 30 ms pace, but the CPU stays busy and the run loop is not entered.
                    let until = clock.now + .milliseconds(30)
                    while clock.now < until {}
                } else if idle {
                    if i % 40 == 39 { try? await Task.sleep(for: .milliseconds(250)) } else { try? await Task.sleep(for: .milliseconds(30)) }
                }
            }
            log("keystroke [\(label)] total: " + summary(total))
            log("  main-thread CPU time (same keys): " + summary(cpuT))
            if !afterApply.isEmpty { log("  keys where a plan applied since the previous key: " + summary(afterApply) + "; all other keys: " + summary(otherKeys)) }
            log("  insertText: " + summary(insertT))
            log("  layoutViewport: " + summary(layoutT) + "; displayIfNeeded: " + summary(displayT))
            log("  relex: " + summary(relex) + "; restyle: " + summary(restyle))
            let fs = frags.sorted()
            log("  layout fragments created per keystroke: median \(fs[fs.count / 2]) p95 \(fs[Int(Double(fs.count - 1) * 0.95)]) max \(fs.last ?? 0) of \(controller.lex.lines.count); gap resets \(controller.counters.exclusionResets); plan applications \(controller.counters.planApplications) (\(String(format: "%.1f", Double(controller.counters.planApplyNanos) / 1e6)) ms)")
        }

        if ProcessInfo.processInfo.environment["BENCH_ONLY"] == nil {
        for (name, line) in positions { await measure("\(name), page gaps on, tight", line: line, gapsOn: true, idle: false) }
        await measure("middle, page gaps on, 30 ms between keys + 250 ms idle every 40th (plan applies)", line: positions[1].1, gapsOn: true, idle: true)
        }
        if ProcessInfo.processInfo.environment["BENCH_COMPLETION"] != nil {
            // Step 3c: what the autocomplete adds to a keystroke. Completion is switched on / off ALTERNATELY inside one
            // series (per key in (a), per cycle of 5 keys in (b)), so both arms share the document's layout state:
            //  (a) lower-case action text (the source answers "nothing" at every key),
            //  (b) a block started with the upper-case letters of a character name (J U L I E: the popup opens,
            //      narrows and closes; the run loop turns for 4 ms after each key so the popup window follows, as it
            //      does for a person typing; those turns are outside the timed region).
            controller.usesSheetGaps = true
            controller.applyGeometry()
            for (name, line) in positions {
                controller.planDelay = .milliseconds(150)
                controller.schedulePlan(immediately: true)
                await controller.waitForPlan()
                controller.planDelay = .seconds(3600)
                controller.setSelection(NSRange(location: controller.lex.lines[line].to, length: 0))
                controller.scrollCaretToTypewriterPosition()
                window.displayIfNeeded()
                var off: [Double] = []
                var on: [Double] = []
                var work: [Double] = []
                for i in 0..<keystrokes {
                    let enabled = i % 2 == 1
                    controller.options.autocomplete = enabled
                    let n0 = controller.completionStats.nanos
                    let a = clock.now
                    controller.type(String(alphabet[i % alphabet.count]))
                    controller.layoutManager.textViewportLayoutController.layoutViewport()
                    window.displayIfNeeded()
                    let t = ms(clock.now - a)
                    if enabled { on.append(t); work.append(Double(controller.completionStats.nanos - n0) / 1e6) } else { off.append(t) }
                }
                log("COMPLETION \(name) (a) action text, per-key alternation, insertText + layoutViewport + displayIfNeeded")
                log("  off: " + summary(off))
                log("  on : " + summary(on) + "  | completion work alone: " + summary(work))

                controller.setSelection(NSRange(location: controller.lex.lines[line].to, length: 0))
                controller.type("\n\n")
                let start = controller.textView.selectedRange().location
                var offCue: [Double] = []
                var onCue: [Double] = []
                var workCue: [Double] = []
                var shown = 0
                let stats0 = controller.completionStats
                for i in 0..<keystrokes {
                    let enabled = (i / 5) % 2 == 1
                    controller.options.autocomplete = enabled
                    let n0 = controller.completionStats.nanos
                    let a = clock.now
                    controller.type(String(Array("JULIE")[i % 5]))
                    controller.layoutManager.textViewportLayoutController.layoutViewport()
                    window.displayIfNeeded()
                    let t = ms(clock.now - a)
                    if enabled {
                        onCue.append(t)
                        workCue.append(Double(controller.completionStats.nanos - n0) / 1e6)
                        if controller.isCompletionVisible { shown += 1 }
                    } else { offCue.append(t) }
                    try? await Task.sleep(for: .milliseconds(4))
                    if i % 5 == 4 {
                        let caret = controller.textView.selectedRange().location
                        controller.setSelection(NSRange(location: start, length: caret - start))
                        controller.undoManager.beginUndoGrouping()
                        controller.textView.insertText("", replacementRange: NSRange(location: NSNotFound, length: 0))
                        controller.undoManager.endUndoGrouping()
                    }
                }
                let stats1 = controller.completionStats
                log("COMPLETION \(name) (b) cue prefix JULIE, per-cycle alternation (popup shown on \(shown) of \(onCue.count) keys)")
                log("  off: " + summary(offCue))
                log("  on : " + summary(onCue) + "  | completion work alone: " + summary(workCue))
                let passes = stats1.windowPasses - stats0.windowPasses
                log("  popup window passes between keys: \(passes), \(String(format: "%.3f", Double(stats1.windowNanos - stats0.windowNanos) / Double(max(passes, 1)) / 1e6)) ms each (not part of a keystroke)")
                controller.options.autocomplete = true
                controller.dismissCompletion()
            }
        }
        if ProcessInfo.processInfo.environment["BENCH_AFTER_APPLY"] != nil {
            // D19: keystroke cost right after a plan application that CHANGED the breaks (a paragraph is
            // inserted above the caret, every later break moves), and the cost of scrolling through
            // the whole document afterwards (contiguous layout down to each new viewport).
            for (name, line) in positions {
                controller.usesSheetGaps = true
                controller.applyGeometry()
                controller.setSelection(NSRange(location: controller.lex.lines[line].from, length: 0))
                controller.scrollCaretToTypewriterPosition()
                window.displayIfNeeded()
                await controller.waitForPlan()
                controller.resetCounters()
                controller.type("\n\nAn inserted paragraph that moves every later page break by two lines or so, yes.\n\n")
                controller.planDelay = .milliseconds(20)
                await controller.waitForPlan()
                controller.layoutManager.textViewportLayoutController.layoutViewport()
                window.displayIfNeeded()
                let applied = controller.counters
                var t: [Double] = []
                for i in 0..<240 {
                    let a = clock.now
                    controller.type(String(alphabet[i % alphabet.count]))
                    controller.layoutManager.textViewportLayoutController.layoutViewport()
                    window.displayIfNeeded()
                    t.append(ms(clock.now - a))
                }
                log("AFTER-APPLY \(name): contiguous layout at apply \(applied.layoutExtensions) chunks / \(applied.layoutExtensionLines) lines (apply \(String(format: "%.1f", Double(applied.planApplyNanos) / 1e6)) ms); first 6 keys " + t.prefix(6).map { String(format: "%.1f", $0) }.joined(separator: " ") + " | n=240: " + summary(t))
                await controller.waitForPlan()
            }
            // Scroll through the whole document after a change that moved all breaks.
            controller.setSelection(NSRange(location: 0, length: 0))
            controller.type("\n\nAnother inserted paragraph at the top.\n\n")
            await controller.waitForPlan()
            controller.resetCounters()
            let clip = controller.scrollView.contentView
            let step = max(clip.bounds.height - 40, 100)
            var walk: [Double] = []
            var yy: CGFloat = 0
            while yy < controller.textView.frame.height {
                let a = clock.now
                clip.setBoundsOrigin(NSPoint(x: 0, y: yy))
                controller.scrollView.reflectScrolledClipView(clip)
                controller.layoutManager.textViewportLayoutController.layoutViewport()
                window.displayIfNeeded()
                walk.append(ms(clock.now - a))
                yy += step
            }
            log("SCROLL-THROUGH after apply: \(walk.count) viewports, ms per viewport: " + summary(walk) + "; contiguous layout \(controller.counters.layoutExtensions) chunks / \(controller.counters.layoutExtensionLines) lines; total \(String(format: "%.0f", walk.reduce(0, +))) ms")
            var again: [Double] = []
            yy = 0
            controller.resetCounters()
            while yy < controller.textView.frame.height {
                let a = clock.now
                clip.setBoundsOrigin(NSPoint(x: 0, y: yy))
                controller.scrollView.reflectScrolledClipView(clip)
                controller.layoutManager.textViewportLayoutController.layoutViewport()
                window.displayIfNeeded()
                again.append(ms(clock.now - a))
                yy += step
            }
            log("SCROLL-THROUGH second time (nothing stale): ms per viewport: " + summary(again) + "; contiguous layout \(controller.counters.layoutExtensions) chunks")
        }
        if ProcessInfo.processInfo.environment["BENCH_D21"] != nil {
            // D21 (accepted costs): whole-document layout at open, time to fully laid out after an edit at
            // the top, keystrokes while the catch-up runs between them, and with the document laid out.
            let fresh = FountainEditorController(text: text, options: EditorOptions(), frame: NSRect(x: 0, y: 0, width: 1100, height: 900))
            let t0 = clock.now
            await fresh.layOutWholeDocument()
            log("D21 open: plan + whole-document layout before first display: \(String(format: "%.1f", ms(clock.now - t0))) ms (layout part \(String(format: "%.1f", Double(fresh.counters.openLayoutNanos) / 1e6)) ms), \(fresh.counters.catchUpSlices) slices")
            fresh.planDelay = .milliseconds(20)
            fresh.setSelection(NSRange(location: 0, length: 0))
            fresh.type("An inserted paragraph at the top that moves every later page break.\n\n")
            let t1 = clock.now
            await fresh.waitForPlan()
            let t2 = clock.now
            while fresh.layoutValidOffset < fresh.textStorage.length && clock.now - t1 < .seconds(20) { try? await Task.sleep(for: .milliseconds(1)) }
            log("D21 after an edit at the top: plan applied after \(String(format: "%.0f", ms(t2 - t1))) ms, fully laid out \(String(format: "%.0f", ms(clock.now - t2))) ms after that (\(String(format: "%.0f", ms(clock.now - t1))) ms from the edit)")
            for (name, line) in positions {
                for mode in ["whole document laid out, catch-up idle", "catch-up running (valid layout dropped, 5 ms between keys)"] {
                    controller.setSelection(NSRange(location: controller.lex.lines[line].from, length: 0))
                    controller.scrollCaretToTypewriterPosition()
                    window.displayIfNeeded()
                    await controller.waitForPlan()
                    controller.layoutValidOffset = 0
                    controller.layoutValidY = 0
                    controller.invalidateLayoutTail(from: 0)
                    if mode.hasPrefix("whole") {
                        controller.extendContiguousLayout(toY: .greatestFiniteMagnitude, orThroughOffset: nil)
                    } else {
                        controller.scheduleCatchUp()
                    }
                    var t: [Double] = []
                    let before = controller.counters.catchUpSlices
                    let tailBefore = controller.counters.tailInvalidations
                    let extBefore = controller.counters.layoutExtensions, repBefore = controller.counters.viewportRepasses
                    for i in 0..<240 {
                        let a = clock.now
                        controller.type(String(alphabet[i % alphabet.count]))
                        controller.layoutManager.textViewportLayoutController.layoutViewport()
                        window.displayIfNeeded()
                        t.append(ms(clock.now - a))
                        if !mode.hasPrefix("whole") { try? await Task.sleep(for: .milliseconds(5)) }
                    }
                    log("D21 keystroke [\(name), \(mode)]: " + summary(t) + "; catch-up slices during the keys: \(controller.counters.catchUpSlices - before), valid \(Int(100 * Double(controller.layoutValidOffset) / Double(max(controller.textStorage.length, 1)))) %; chunks laid out during the keys \(controller.counters.layoutExtensions - extBefore), extra viewport passes \(controller.counters.viewportRepasses - repBefore), tail invalidations \(controller.counters.tailInvalidations - tailBefore)")
                }
            }
        }
        if ProcessInfo.processInfo.environment["BENCH_SCROLL"] != nil {
            // Scrolling in small steps (a trackpad: one run loop turn per step) through the last three sheets down to the
            // bottom, past it (the elastic bounce) and back, and through three sheets in the middle for comparison.
            // Per step: bounds change + display + one run loop turn; counters are the deltas of the step.
            controller.planDelay = .milliseconds(10)
            controller.schedulePlan(immediately: true)
            await controller.waitForPlan()
            let settleBy = clock.now + .seconds(20)
            while controller.layoutValidOffset < controller.textStorage.length, clock.now < settleBy { Self.turn(for: 0.01) }
            let clip = controller.scrollView.contentView
            let docH = controller.textView.frame.height
            let maxY = max(0, docH - clip.bounds.height)
            let sheet = controller.metrics.pageTop(1) - controller.metrics.pageTop(0)
            func scrollStep(_ y: CGFloat) -> (Double, Int, Int, Int) {
                let c0 = controller.counters
                let a = clock.now
                clip.setBoundsOrigin(NSPoint(x: 0, y: y))
                controller.scrollView.reflectScrolledClipView(clip)
                window.displayIfNeeded()
                Self.turn()
                let t = ms(clock.now - a)
                let c1 = controller.counters
                return (t, c1.viewportRepasses - c0.viewportRepasses, c1.tailInvalidations - c0.tailInvalidations, c1.layoutExtensions - c0.layoutExtensions)
            }
            log("SCROLL document height \(Int(docH)), clip \(Int(clip.bounds.height)), max scroll \(Int(maxY)), sheet \(Int(sheet))")
            for (region, from, to) in [("end", maxY - 3 * sheet, maxY + 60), ("middle", maxY / 2, min(maxY, maxY / 2 + 3 * sheet))] {
                for stepSize in [CGFloat(2), 10, 40] {
                    // Down, then back up to where it began.
                    var ys: [CGFloat] = []
                    var y = from
                    while y < to { ys.append(y); y += stepSize }
                    ys.append(to)
                    let path = ys + ys.reversed()
                    _ = scrollStep(from)
                    let catchBy = clock.now + .seconds(20)
                    while controller.layoutValidOffset < controller.textStorage.length, clock.now < catchBy { Self.turn(for: 0.01) }
                    controller.resetCounters()
                    var times: [Double] = []
                    var repasses = 0, tails = 0, ext = 0, slow = 0
                    var slowAt: [String] = []
                    for (n, y) in path.enumerated() {
                        let r = scrollStep(y)
                        if (r.0 > 16 || r.2 > 0) && slowAt.count < 8 { slowAt.append("#\(n)@\(Int(y)):\(Int(r.0))ms/rep\(r.1)/tail\(r.2)/ext\(r.3)") }
                        times.append(r.0); repasses += r.1; tails += r.2; ext += r.3
                        if r.0 > 16 { slow += 1 }
                    }
                    log("SCROLL \(region) step \(Int(stepSize)) pt (\(path.count) steps): " + summary(times) + "; steps over 16 ms: \(slow); viewportRepasses \(repasses), tailInvalidations \(tails), layoutExtensions \(ext); discontinuities \(controller.counters.layoutDiscontinuities), nested \(controller.counters.nestedViewportPasses)" + (slowAt.isEmpty ? "" : "; first slow/invalidating steps: " + slowAt.joined(separator: " ")))
                }
            }
        }
        if ProcessInfo.processInfo.environment["BENCH_ONLY"] == "scroll" { window.close(); return out.joined(separator: "\n") }
        if ProcessInfo.processInfo.environment["BENCH_JUMPS"] != nil {
            // D20: what a far jump costs (contiguous layout down to the viewport), median / max of 7 each.
            let clip = controller.scrollView.contentView
            func jump(to y: CGFloat) -> Double {
                let a = clock.now
                clip.setBoundsOrigin(NSPoint(x: 0, y: y))
                controller.scrollView.reflectScrolledClipView(clip)
                controller.layoutManager.textViewportLayoutController.layoutViewport()
                window.displayIfNeeded()
                return ms(clock.now - a)
            }
            let m = controller.metrics
            let page70 = max(0, m.pageTop(70) - m.deskTop)
            let last = max(0, m.pageTop(controller.plan.pageCount - 1) - m.deskTop)
            var open70: [Double] = [], toLast: [Double] = [], afterEdit: [Double] = [], back: [Double] = []
            for _ in 0..<7 {
                _ = jump(to: 0)
                open70.append(jump(to: page70))
                _ = jump(to: 0)
                toLast.append(jump(to: last))
                back.append(jump(to: page70))
                _ = jump(to: 0)
                controller.setSelection(NSRange(location: 0, length: 0))
                controller.type("x\n\n")
                await controller.waitForPlan()
                afterEdit.append(jump(to: last))
            }
            log("JUMP top -> page 70: " + summary(open70))
            log("JUMP top -> last page: " + summary(toLast))
            log("JUMP last -> page 70 (backwards): " + summary(back))
            log("JUMP after an edit at the top + plan, top -> last page: " + summary(afterEdit))
        }
        if ProcessInfo.processInfo.environment["BENCH_STOCK"] != nil {
            // Platform floor: a stock TextKit 2 NSTextView (no custom fragment, no styling, no drawing) with the
            // same text, on screen, typed into at the middle of the document.
            let scroll = NSTextView.scrollableTextView()
            let tv = scroll.documentView as! NSTextView
            tv.font = NSFont.userFixedPitchFont(ofSize: 12)
            tv.string = text
            let w = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 700, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = scroll
            w.makeKeyAndOrderFront(nil)
            w.makeFirstResponder(tv)
            let mid = (tv.string as NSString).range(of: "\n", options: [], range: NSRange(location: tv.string.utf16.count / 2, length: 100)).location
            for paced in [false, true] {
                tv.setSelectedRange(NSRange(location: mid, length: 0))
                tv.scrollRangeToVisible(NSRange(location: mid, length: 0))
                w.displayIfNeeded()
                var t: [Double] = []
                for i in 0..<240 {
                    let a = clock.now
                    tv.insertText(String(alphabet[i % alphabet.count]), replacementRange: NSRange(location: NSNotFound, length: 0))
                    tv.textLayoutManager?.textViewportLayoutController.layoutViewport()
                    w.displayIfNeeded()
                    t.append(ms(clock.now - a))
                    if paced { try? await Task.sleep(for: .milliseconds(30)) }
                }
                log("STOCK NSTextView (TextKit 2, plain) \(paced ? "paced 30 ms sleep" : "tight"): " + summary(t))
            }
            w.close()
        }
        if ProcessInfo.processInfo.environment["BENCH_CONTROL"] != nil {
            // Control: a fixed arithmetic workload (no AppKit) timed after a sleep and after a busy wait.
            func work() -> Double {
                let a = clock.now
                var x: UInt64 = 1
                for i in 0..<2_000_000 { x = x &* 6364136223846793005 &+ UInt64(i) }
                if x == 42 { print("") }
                return ms(clock.now - a)
            }
            var afterSleep: [Double] = []
            var afterSpin: [Double] = []
            var back: [Double] = []
            for _ in 0..<150 { _ = work() }
            for _ in 0..<200 { back.append(work()) }
            for _ in 0..<200 { try? await Task.sleep(for: .milliseconds(30)); afterSleep.append(work()) }
            for _ in 0..<200 { let u = clock.now + .milliseconds(30); while clock.now < u {}; afterSpin.append(work()) }
            log("CONTROL fixed workload back-to-back: " + summary(back))
            log("CONTROL fixed workload right after a 30 ms sleep: " + summary(afterSleep))
            log("CONTROL fixed workload right after a 30 ms busy wait: " + summary(afterSpin))
        }
        if let k = ProcessInfo.processInfo.environment["BENCH_SOLO"], let n = Int(k) {
            // Long paced run (middle, plan disabled) for `sample`.
            print("SOLO_READY pid=\(getpid())"); fflush(stdout)
            for _ in 0..<n { await measure("SOLO", line: positions[1].1, gapsOn: true, idle: true, planOff: true) }
        }
        if ProcessInfo.processInfo.environment["BENCH_PACED"] != nil {
            for (name, line) in positions {
                await measure("PACED \(name), 30 ms sleep, plan applies 250 ms idle every 40th", line: line, gapsOn: true, idle: true)
                await measure("PACED \(name), 30 ms sleep, plan DISABLED", line: line, gapsOn: true, idle: true, planOff: true)
                await measure("PACED \(name), 30 ms sleep, plan DISABLED, two OTHER threads spinning (CPU kept clocked up)", line: line, gapsOn: true, idle: true, planOff: true, hot: true)
                await measure("PACED \(name), 30 ms sleep, plan DISABLED, page gaps OFF (no custom paging)", line: line, gapsOn: false, idle: true, planOff: true)
                await measure("PACED \(name), tight + ONE run-loop turn between keys, plan DISABLED", line: line, gapsOn: true, idle: true, planOff: true, turnOnce: true)
                await measure("PACED \(name), 30 ms of non-blocking run-loop turns (busy), plan DISABLED", line: line, gapsOn: true, idle: true, planOff: true, turns: true)
                await measure("PACED \(name), 30 ms busy-wait (no run loop), plan DISABLED", line: line, gapsOn: true, idle: true, spin: true, planOff: true)
            }
        }
        for (name, line) in positions { await measure("COMPARISON \(name), page gaps off, tight", line: line, gapsOn: false, idle: false) }

        // Whole-document layout cost, for reference.
        let docRange = controller.contentStorage.documentRange
        let fa = clock.now
        controller.layoutManager.ensureLayout(for: docRange)
        log("reference: ensureLayout of the WHOLE document " + String(format: "%.1f", ms(clock.now - fa)) + " ms, fragments created so far \(controller.counters.fragmentsCreated)")

        let final = controller.text.utf16.count
        log("end: utf16 \(final) (delta from open \(final - text.utf16.count))")
        window.close()
        return out.joined(separator: "\n")
    }
}
