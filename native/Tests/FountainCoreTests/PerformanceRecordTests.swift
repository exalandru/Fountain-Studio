import Foundation
import Testing

import FountainCore

// Invariant I5: numbers are RECORDED, not asserted. Run in release for meaningful values:
//   swift test -c release --filter PerformanceRecordTests
// The lines are prefixed PERF so they can be grepped from the log.

@Suite struct PerformanceRecordTests {
    private func medianMilliseconds(runs: Int, _ body: () -> Void) -> (median: Double, min: Double) {
        var samples: [Double] = []
        for _ in 0..<runs {
            let t0 = ContinuousClock.now
            body()
            let d = ContinuousClock.now - t0
            samples.append(Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
        }
        samples.sort()
        return (samples[samples.count / 2], samples[0])
    }

    @Test func recordFullAndIncrementalTimings() throws {
        let text = try Resources.fixtureText("generated-120pages")
        let runs = 15
        var config = "release"
        #if DEBUG
            config = "debug"
        #endif

        let full = medianMilliseconds(runs: runs) { _ = LexDocument(text: text) }
        let analysis = medianMilliseconds(runs: runs) { _ = analyzeForEditor(text) }
        let parse = medianMilliseconds(runs: runs) { _ = parseScreenplay(text) }
        let doc = LexDocument(text: text)
        let parseOnly = medianMilliseconds(runs: runs) { _ = parseScreenplay(doc) }

        // Single-character insert in an action line, in the middle of the script.
        let needle = Array("and a second line for good measure.".utf16)
        let mid = indexOfUnits(doc.units, needle, from: doc.units.count / 2)
        var working = doc
        var toggle = false
        let incremental = medianMilliseconds(runs: 200) {
            let p = mid + 5
            if toggle {
                working.apply(TextEdit(range: p..<(p + 1), replacement: ""))
            } else {
                working.apply(TextEdit(range: p..<p, replacement: "x"))
            }
            toggle.toggle()
        }
        // Same, at the very top (everything after the edit shifts).
        var top = doc
        var topToggle = false
        let incrementalTop = medianMilliseconds(runs: 200) {
            let p = needle.count + 100
            if topToggle { top.apply(TextEdit(range: p..<(p + 1), replacement: "")) } else { top.apply(TextEdit(range: p..<p, replacement: "x")) }
            topToggle.toggle()
        }
        // Worst realistic case: opening a boneyard near the top masks everything below.
        var boneyard = doc
        var bToggle = false
        let incrementalBoneyard = medianMilliseconds(runs: 20) {
            if bToggle { boneyard.apply(TextEdit(range: 100..<102, replacement: "")) } else { boneyard.apply(TextEdit(range: 100..<100, replacement: "/*")) }
            bToggle.toggle()
        }

        func fmt(_ v: (median: Double, min: Double)) -> String {
            String(format: "median %.3f ms (min %.3f ms)", v.median, v.min)
        }
        print("PERF config=\(config) lines=\(doc.lines.count) utf16=\(doc.units.count)")
        print("PERF full lex (mask+lex)            \(fmt(full))")
        print("PERF analyzeForEditor (TS equiv.)   \(fmt(analysis))")
        print("PERF full lex + parse               \(fmt(parse))")
        print("PERF parse from a lexed document    \(fmt(parseOnly))")
        print("PERF incremental 1-char edit (mid)  \(fmt(incremental))")
        print("PERF incremental 1-char edit (top)  \(fmt(incrementalTop))")
        print("PERF incremental, open boneyard (top, re-lexes the rest) \(fmt(incrementalBoneyard))")
        #expect(parse.median > 0)  // recorded, not asserted against a budget
    }
}
