import AppKit
import FountainAppModel
import FountainCore
import FountainEditor

/// I5 in the full shell (`--shell-bench`): keystroke cost inside the real document window (toolbar,
/// navigator, inspector, status bar and line bar around the editor), release build. Same loop as
/// `EditorBench` (insertText + viewport layout + display), once tight and once with a run loop turn per
/// key, which lets SwiftUI process what the caret and the text change invalidated.
@MainActor
enum ShellBench {
    nonisolated static func turn() { RunLoop.current.run(mode: .default, before: Date()) }

    static func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }

    static func summary(_ values: [Double]) -> String {
        let s = values.sorted()
        func q(_ p: Double) -> Double { s[min(s.count - 1, Int(Double(s.count - 1) * p + 0.5))] }
        return String(format: "median %.2f ms  p95 %.2f ms  max %.2f ms  (n=%d)", q(0.5), q(0.95), s.last ?? 0, s.count)
    }

    static func run(document doc: FountainDocument, window: NSWindow, keys: Int) async -> String {
        var out: [String] = []
        let c = doc.controller
        let clock = ContinuousClock()
        await c.waitForPlan()
        try? await Task.sleep(for: .seconds(2))  // the catch-up finishes the layout of the whole document
        let lines = c.lex.lines
        func actionLine(from start: Int, step: Int) -> Int {
            var t = start
            while t >= 0, t < lines.count, !(lines[t].kind == .action && lines[t].to - lines[t].from > 20) { t += step }
            return t
        }
        let positions = [("top", actionLine(from: 12, step: 1)), ("middle", actionLine(from: lines.count / 2, step: 1)), ("end", actionLine(from: lines.count - 12, step: -1))]
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz ")
        for turns in [false, true] {
            for (name, line) in positions {
                c.setSelection(NSRange(location: c.lex.lines[line].to, length: 0))
                c.scrollCaretToTypewriterPosition()
                window.displayIfNeeded()
                await c.waitForPlan()
                try? await Task.sleep(for: .seconds(1.5))
                var t: [Double] = []
                c.resetCounters()
                var slow: [String] = []
                for i in 0..<keys {
                    let planBefore = c.counters.planApplications, tailBefore = c.counters.tailInvalidations, repBefore = c.counters.viewportRepasses, extBefore = c.counters.layoutExtensions
                    let a = clock.now
                    c.type(String(alphabet[i % alphabet.count]))
                    c.layoutManager.textViewportLayoutController.layoutViewport()
                    if turns { Self.turn() }
                    window.displayIfNeeded()
                    t.append(ms(clock.now - a))
                    if ms(clock.now - a) > 60 {
                        slow.append("key \(i): \(String(format: "%.0f", ms(clock.now - a))) ms planApplied=\(c.counters.planApplications - planBefore) tailInval=\(c.counters.tailInvalidations - tailBefore) viewportRepasses=\(c.counters.viewportRepasses - repBefore) layoutExt=\(c.counters.layoutExtensions - extBefore)")
                    }
                }
                if !slow.isEmpty { out.append("SHELLPERF   slow keys [\(name)]: " + slow.joined(separator: "; ")) }
                out.append("SHELLPERF [\(name), \(turns ? "with a run loop turn per key" : "tight")]: " + summary(t))
            }
        }
        let scenes = doc.session.analysis.scenes.count
        out.append("SHELLPERF analysis after the keys: \(scenes) scenes, \(doc.session.analysis.stats.pages) pages")
        return out.joined(separator: "\n")
    }

    /// Step 6: time from `session.view = .board / .timeline` to the first drawn frame in the real window
    /// (SwiftUI body, layout and display), from the script view and with the editor underneath.
    static func openViews(document doc: FountainDocument, window: NSWindow, reps: Int) async -> String {
        var out: [String] = []
        let clock = ContinuousClock()
        try? await Task.sleep(for: .seconds(2))
        for kind in [ShellView.bible, .board, .timeline] {  // bible = the empty view: the floor of a view switch
            var t: [Double] = []
            for _ in 0..<reps {
                doc.session.view = .script
                turn(); turn(); window.displayIfNeeded()
                try? await Task.sleep(for: .milliseconds(150))
                let a = clock.now
                doc.session.view = kind
                turn(); turn()
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                t.append(ms(clock.now - a))
            }
            out.append("SHELLPERF open \(kind.rawValue) (\(doc.session.analysis.scenes.count) scenes, \(doc.session.analysis.stats.pages) pages): " + summary(t) + "  first: " + String(format: "%.1f ms", t[0]))
        }
        return out.joined(separator: "\n")
    }
}
