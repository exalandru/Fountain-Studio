import Foundation
import Testing

import FountainCore

/// Invariant I1 for the Step 2a modules: the Swift derived models equal the frozen TypeScript,
/// field by field, on every fixture. Inputs that are not the fixture itself (scripted edits,
/// options) are read from the golden, so the tests do not re-implement the oracle's scripts.
@Suite struct DerivedParityTests {
    static let fixtures = Resources.fixtureNames

    private func same(_ label: String, _ expected: JValue?, _ actual: JValue) {
        guard let expected else {
            Issue.record("\(label): missing in the golden")
            return
        }
        if let difference = firstDifference(expected, actual) {
            Issue.record("\(label): first difference at \(difference)")
        }
    }

    // MARK: Intentional divergences from the frozen TypeScript (owner decisions)
    //
    // 1. Q-lyrics (2026-11-29): the TS gives dialogue, parentheticals AND lyrics no leading blank line
    //    (`['dialogue','parenthetical','lyrics'].includes(kind) ? 0 : 1`, pagination/index.ts:68 and
    //    :389). The owner fixed it: lyrics get the leading line of every other non-dialogue element.
    // 2. Q-width60 (D17, 2026-11-29): the TS wraps action, scene headings, centered text, sections and
    //    synopses at 61 characters; the owner fixed it to 60 (6 in at 10 characters per inch).
    // 3. Q-wrap-typesetter (D18, 2026-11-29): the paginator wraps the way the typesetter that draws and
    //    prints the text does (break at the last space that fits, a longer word is cut by grapheme,
    //    widths in cells per grapheme), not by the TS's 45 % rule over code points and UTF-16 units.
    //
    // The goldens (generated from the TS, never edited) therefore differ for exactly the cases listed
    // BY NAME below: fixture, module and reason. Never a blanket skip: on an excluded case every
    // element that the divergence cannot touch still has to match its golden estimate, a stale
    // exclusion fails (the case must still differ from the golden AND contain what the divergence
    // acts on), and `LyricsLeadingLineTests` / `PrintWidthTests` pin the corrected values.
    enum Divergence: String, Hashable {
        case lyrics = "Q-lyrics fixed by owner 2026-11-29"
        case width60 = "Q-width60 fixed by owner 2026-11-29"
        case wrap = "Q-wrap-typesetter fixed 2026-11-29"
    }

    struct Exclusion: Hashable {
        let fixture: String
        let module: String
        let divergence: Divergence
        var reason: String { divergence.rawValue }
    }

    static let exclusions: Set<Exclusion> = [
        .init(fixture: "complet", module: "pagination", divergence: .lyrics),
        .init(fixture: "pagination-edge", module: "pagination", divergence: .lyrics),
        .init(fixture: "quirks-body", module: "pagination", divergence: .lyrics),
        .init(fixture: "complet", module: "stats", divergence: .lyrics),
        .init(fixture: "quirks-body", module: "stats", divergence: .lyrics),
        .init(fixture: "pagination-edge", module: "pagination", divergence: .width60),
        .init(fixture: "pagination-edge", module: "stats", divergence: .width60),
        .init(fixture: "pagination-edge", module: "pagination", divergence: .wrap),
        .init(fixture: "pagination-edge", module: "stats", divergence: .wrap),
    ]

    /// The excluded divergences of a case (empty: compared in full).
    static func divergences(_ fixture: String, _ module: String) -> [Divergence] {
        exclusions.filter { $0.fixture == fixture && $0.module == module }.map(\.divergence)
    }

    /// An element a divergence can change the line count of (a line wider than 60 characters in a
    /// kind that now wraps at 60; any lyrics).
    static func affected(_ element: Element, by divergences: [Divergence]) -> Bool {
        if divergences.contains(.lyrics), element.kind == .lyrics { return true }
        // (.wrap changes the wrapped lines only, never an estimate: nothing to skip there.)
        if divergences.contains(.width60) {
            switch element.kind {
            case .action, .sceneHeading, .centered, .section, .synopsis:
                return element.text.split(separator: "\n", omittingEmptySubsequences: false).contains { $0.count > 60 }
            default: return false
            }
        }
        return false
    }

    /// An element that wraps onto several lines (what the typesetter rule acts on).
    static func hasLongLine(_ element: Element) -> Bool { wrapElement(element).count > 1 }

    final class Tally { var differences = 0 }

    /// `same`, except that on an excluded case differences are counted instead of recorded.
    private func sameQ(_ tally: Tally?, _ label: String, _ expected: JValue?, _ actual: JValue) {
        guard let tally else { return same(label, expected, actual) }
        if let expected, firstDifference(expected, actual) != nil { tally.differences += 1 }
    }

    private func finish(_ tally: Tally?, _ fixture: String, _ module: String, _ screenplay: Screenplay) {
        guard let tally else { return }
        for d in Self.divergences(fixture, module) {
            #expect(
                screenplay.elements.contains { d == .wrap ? Self.hasLongLine($0) : Self.affected($0, by: [d]) },
                "\(fixture)/\(module): excluded but contains nothing the divergence acts on (\(d.rawValue))")
        }
        #expect(tally.differences > 0, "\(fixture)/\(module): the exclusion is stale, the golden matches (\(Self.divergences(fixture, module).map(\.rawValue)))")
    }

    // MARK: pagination

    @Test(arguments: fixtures) func paginationMatchesGolden(_ fixture: String) throws {
        let screenplay = parseScreenplay(try Resources.fixtureText(fixture))
        let golden = try Resources.golden(fixture, "pagination")
        let label = "\(fixture).pagination"
        let excluded = Self.divergences(fixture, "pagination")
        let tally: Tally? = excluded.isEmpty ? nil : Tally()

        // Even where the case is excluded, every element the divergences cannot touch keeps its golden estimate.
        if tally != nil, let estimates = golden["estimates"]?.array {
            for (index, element) in screenplay.elements.enumerated() where !Self.affected(element, by: excluded) {
                same("\(label).estimates[\(index)]", estimates[index], num(estimateElementLines(element)))
            }
        }
        sameQ(tally, "\(label).estimates", golden["estimates"], .array(screenplay.elements.map { num(estimateElementLines($0)) }))
        let previews = try #require(golden["preview"]).array
        for (i, entry) in previews.enumerated() {
            let options = PreviewPaginationOptions(
                includeSections: entry["options"]?["includeSections"]?.bool ?? false,
                includeSynopses: entry["options"]?["includeSynopses"]?.bool ?? false)
            sameQ(tally, 
                "\(label).preview[\(i)]", entry["pages"],
                .array(paginatePreview(screenplay.elements, options: options).map(json)))
        }
        let variants = try #require(golden["variants"]).array
        #expect(!variants.isEmpty)
        for variant in variants {
            let name = variant["name"]?.text ?? "?"
            let options = paginationOptions(variant["options"] ?? .null)
            sameQ(tally, 
                "\(label).\(name)", variant["result"], json(paginateScreenplay(screenplay, options: options)))
        }
        finish(tally, fixture, "pagination", screenplay)
    }

    // MARK: stats

    @Test(arguments: fixtures) func statsMatchGolden(_ fixture: String) throws {
        let screenplay = parseScreenplay(try Resources.fixtureText(fixture))
        let golden = try Resources.golden(fixture, "stats")
        let pagination = try Resources.golden(fixture, "pagination")
        let cases = golden.array
        let tally: Tally? = Self.divergences(fixture, "stats").isEmpty ? nil : Tally()
        #expect(!cases.isEmpty)
        for (i, entry) in cases.enumerated() {
            let format = try #require(PageFormat(rawValue: entry["format"]?.text ?? ""))
            let minutes = try #require(entry["minutesPerPage"]?.double)
            let result = calculateStatistics(screenplay, format: format, minutesPerPage: minutes)
            let label = "\(fixture).stats[\(i)]"
            sameQ(tally, "\(label).statistics", entry["statistics"], json(result.statistics))
            sameQ(tally, "\(label).csv", entry["csv"], .string(statisticsToCsv(result.statistics)))
            sameQ(tally, "\(label).json", entry["json"], .string(statisticsToJson(result.statistics)))
            // The pagination the statistics are computed from is the pagination module's.
            let variant = pagination["variants"]?.array.first { $0["name"]?.text == format.rawValue }
            sameQ(tally, "\(label).pagination", variant?["result"], json(result.pagination))
        }
        finish(tally, fixture, "stats", screenplay)
    }

    // MARK: diff

    @Test(arguments: fixtures) func diffMatchesGolden(_ fixture: String) throws {
        let source = try Resources.fixtureText(fixture)
        let cases = try Resources.golden(fixture, "diff").array
        #expect(!cases.isEmpty)
        for entry in cases {
            let name = entry["name"]?.text ?? "?"
            let before = entry["beforeText"]?.text ?? source
            let after = try #require(entry["afterText"]?.text)
            let label = "\(fixture).diff.\(name)"
            let diff = diffLines(before, after)
            same("\(label).diff", entry["diff"], json(diff))
            same("\(label).hunks", entry["hunks"], .array(collapseToHunks(diff.lines).map(json)))
            same("\(label).tightHunks", entry["tightHunks"], .array(collapseToHunks(diff.lines, context: 0).map(json)))
            let changes: JValue =
                name.hasPrefix("synthetic-")
                ? .null
                : .array(diffScenes(before: parseScreenplay(before), after: parseScreenplay(after)).map(json))
            same("\(label).scenes", entry["scenes"], changes)
        }
    }

    // MARK: repetition

    @Test(arguments: fixtures) func repetitionMatchesGolden(_ fixture: String) throws {
        let views = parseScreenplay(try Resources.fixtureText(fixture)).scenes.map(SceneView.init)
        let golden = try Resources.golden(fixture, "repetition")
        let label = "\(fixture).repetition"
        same("\(label).report", golden["report"], json(findRepeatedPhrases(views)))
        same(
            "\(label).custom", golden["custom"],
            json(
                findRepeatedPhrases(
                    views, options: RepetitionOptions(minLength: 3, maxLength: 6, minOccurrences: 3))))
        same(
            "\(label).short", golden["short"],
            json(findRepeatedPhrases(views, options: RepetitionOptions(minLength: 0, maxLength: 3))))
        same("\(label).digest", golden["digest"], .string(buildSceneDigest(views)))
    }

    // MARK: revision

    @Test(arguments: fixtures) func revisionMatchesGolden(_ fixture: String) throws {
        let source = try Resources.fixtureText(fixture)
        let golden = try Resources.golden(fixture, "revision")
        let diffCases = try Resources.golden(fixture, "diff").array
        let label = "\(fixture).revision"

        same(
            "\(label).colours", golden["colours"],
            .array(
                revisionColours.map {
                    obj([
                        ("colour", .string($0.rawValue)), ("paper", .string($0.paper)),
                        ("next", .string($0.next.rawValue)), ("is", .bool(isRevisionColour($0.rawValue))),
                    ])
                }))
        same(
            "\(label).notColours", golden["notColours"],
            .array(["turquoise", "", "WHITE", " blue"].map { .array([.string($0), .bool(isRevisionColour($0))]) }))
        var labels: [JValue] = []
        for base in [1, 12, 99] {
            for index in 0..<62 {
                labels.append(.array([num(base), num(index - 1), .string(pageLabel(base: base, overflow: index - 1))]))
            }
        }
        same("\(label).pageLabels", golden["pageLabels"], .array(labels))

        let pairs = try #require(golden["pairs"]).array
        #expect(!pairs.isEmpty)
        for pair in pairs {
            let name = pair["name"]?.text ?? "?"
            let entry = try #require(diffCases.first { $0["name"]?.text == name }, "no diff case \(name)")
            let before = entry["beforeText"]?.text ?? source
            let after = try #require(entry["afterText"]?.text)
            let marked = revisedLines(baseline: before, current: after)
            same("\(label).\(name).revisedLines", pair["revisedLines"], .array(marked.sorted().map(num)))
            let alignment = alignLines(baseline: before, current: after)
            same(
                "\(label).\(name).align", pair["align"],
                .array(alignment.sorted { $0.key < $1.key }.map { .array([num($0.key), num($0.value)]) }))
            same(
                "\(label).\(name).revisedElements", pair["revisedElements"],
                .array(
                    revisedElements(parseScreenplay(after).elements, lines: marked).sorted().map(num)))
        }

        for entry in try #require(golden["numbering"]).array {
            let name = entry["name"]?.text ?? "?"
            let mode = try #require(SceneNumberingMode(rawValue: entry["mode"]?.text ?? ""))
            let text = entry["sourceText"]?.text ?? source
            let scenes = parseScreenplay(text).scenes
            same(
                "\(label).numbering.\(name).\(mode.rawValue).numbers", entry["numbers"],
                .array(sceneNumbering(scenes, mode: mode).map { .string($0) }))
            same(
                "\(label).numbering.\(name).\(mode.rawValue).edits", entry["edits"],
                .array(planSceneNumbering(source: text, scenes: scenes, mode: mode).map(json)))
        }
    }

    // MARK: corkboard

    @Test(arguments: fixtures) func corkboardMatchesGolden(_ fixture: String) throws {
        let source = try Resources.fixtureText(fixture)
        let screenplay = parseScreenplay(source)
        let ranges = screenplay.scenes.map(\.range)
        let golden = try Resources.golden(fixture, "corkboard")
        let label = "\(fixture).corkboard"

        same("\(label).blocks", golden["blocks"], .array(sceneBlocks(source: source, scenes: ranges).map(json)))

        for move in try #require(golden["moves"]).array {
            let from = try #require(move["from"]?.int)
            let to = try #require(move["to"]?.int)
            let name = "\(label).move(\(from)->\(to))"
            let plan = planSceneMove(source: source, scenes: ranges, from: from, to: to)
            same("\(name).plan", move["plan"], plan.map(json) ?? .null)
            // The witness: applying the Swift edits yields the TS output text, code unit for code unit.
            let result = plan.flatMap { $0.changes.applied(to: source) }
            same("\(name).result", move["result"], result.map { .string($0) } ?? .null)
        }

        var gaps: [JValue] = []
        for from in 0..<5 {
            for gap in 0..<6 { gaps.append(.array([num(from), num(gap), num(gapToTargetIndex(from: from, gap: gap))])) }
        }
        same("\(label).gaps", golden["gaps"], .array(gaps))

        for entry in try #require(golden["synopses"]).array {
            let index = try #require(entry["scene"]?.int)
            let text = try #require(entry["text"]?.text)
            let name = "\(label).synopsis(\(index), \(text.prefix(12)))"
            let target = SynopsisTarget(screenplay.scenes[index])
            same(
                "\(name).target", entry["target"],
                obj([("headingTo", num(target.headingTo)), ("synopsis", target.synopsis.map(json) ?? .null)]))
            let edit = planSynopsisEdit(source: source, target: target, text: text)
            same("\(name).edit", entry["edit"], edit.map(json) ?? .null)
            let result = edit.flatMap { [$0].applied(to: source) }
            same("\(name).result", entry["result"], result.map { .string($0) } ?? .null)
        }
    }
}
