import Foundation

import FountainCore

// Swift model -> golden JSON shape for the Step 2a modules (pagination, stats, diff, repetition,
// revision, corkboard). Built on the helpers of TestSupport.swift (obj, num, str, JValue).

// MARK: Reading golden inputs

extension JValue {
    subscript(key: String) -> JValue? {
        guard case .object(let fields) = self else { return nil }
        return fields.first { $0.0.utf16.elementsEqual(key.utf16) }?.1
    }

    var array: [JValue] {
        if case .array(let a) = self { return a }
        return []
    }

    var text: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var int: Int? {
        if case .number(let d) = self { return Int(d) }
        return nil
    }

    var double: Double? {
        if case .number(let d) = self { return d }
        return nil
    }

    var bool: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }
}

// MARK: Pagination

func json(_ p: PreviewPage) -> JValue {
    obj([
        ("index", num(p.index)), ("range", json(p.range)),
        ("elementIndexes", .array(p.elementIndexes.map(num))), ("estimatedLines", num(p.estimatedLines)),
    ])
}

func json(_ i: PaginationItem) -> JValue {
    obj([
        ("kind", .string(i.kind.rawValue)), ("text", .string(i.text)),
        ("lines", .array(i.lines.map { .string($0) })),
        ("elementIndex", i.elementIndex.map(num) ?? .null),
        ("range", i.range.map(json) ?? .null), ("sceneIndex", i.sceneIndex.map(num) ?? .null),
        ("leadingLines", num(i.leadingLines)),
    ])
}

func json(_ p: ScreenplayPage) -> JValue {
    obj([
        ("index", num(p.index)), ("items", .array(p.items.map(json))), ("usedLines", num(p.usedLines)),
        ("range", json(p.range)), ("elementIndexes", .array(p.elementIndexes.map(num))),
        ("number", .string(p.number)), ("lockIndex", p.lockIndex.map(num) ?? .null),
    ])
}

func json(_ r: PaginationResult) -> JValue {
    obj([
        ("format", .string(r.format.rawValue)), ("linesPerPage", num(r.linesPerPage)),
        ("pages", .array(r.pages.map(json))), ("scenePages", .array(r.scenePages.map(num))),
    ])
}

/// The options of a golden variant, as the TS recorded them.
func paginationOptions(_ v: JValue) -> PaginationOptions {
    var o = PaginationOptions()
    if let f = v["format"]?.text, let format = PageFormat(rawValue: f) { o.format = format }
    o.includeSections = v["includeSections"]?.bool ?? false
    o.includeSynopses = v["includeSynopses"]?.bool ?? false
    o.includeNotes = v["includeNotes"]?.bool ?? false
    o.lockedPageStarts = v["lockedPageStarts"]?.array.compactMap(\.int) ?? []
    return o
}

// MARK: Stats

func json(_ s: ScreenplayStatistics) -> JValue {
    obj([
        ("format", .string(s.format.rawValue)), ("pageCount", num(s.pageCount)),
        ("sceneCount", num(s.sceneCount)), ("wordCount", num(s.wordCount)),
        ("characterCount", num(s.characterCount)), ("locationCount", num(s.locationCount)),
        ("speechCount", num(s.speechCount)), ("minutesPerPage", .number(s.minutesPerPage)),
        ("estimatedMinutes", .number(s.estimatedMinutes)), ("actionLines", num(s.actionLines)),
        ("dialogueLines", num(s.dialogueLines)), ("actionPercent", .number(s.actionPercent)),
        ("dialoguePercent", .number(s.dialoguePercent)),
        ("averageSceneEighths", .number(s.averageSceneEighths)),
        (
            "intExt",
            obj([
                ("int", num(s.intExt.int)), ("ext", num(s.intExt.ext)),
                ("mixed", num(s.intExt.mixed)), ("other", num(s.intExt.other)),
            ])
        ),
        (
            "timeOfDay",
            obj([
                ("day", num(s.timeOfDay.day)), ("night", num(s.timeOfDay.night)),
                ("other", num(s.timeOfDay.other)),
            ])
        ),
        (
            "scenes",
            .array(
                s.scenes.map {
                    obj([
                        ("number", .string($0.number)), ("heading", .string($0.heading)),
                        ("pages", .number($0.pages)), ("eighths", num($0.eighths)),
                        ("estimatedMinutes", .number($0.estimatedMinutes)),
                    ])
                })
        ),
        (
            "characters",
            .array(
                s.characters.map {
                    obj([
                        ("name", .string($0.name)), ("speeches", num($0.speeches)),
                        ("words", num($0.words)), ("scenes", num($0.scenes)),
                    ])
                })
        ),
    ])
}

// MARK: Diff

func json(_ l: DiffLine) -> JValue {
    obj([
        ("kind", .string(l.kind.rawValue)), ("text", .string(l.text)),
        ("beforeLine", l.beforeLine.map(num)), ("afterLine", l.afterLine.map(num)),
    ])
}

func json(_ d: LineDiff) -> JValue {
    obj([
        ("lines", .array(d.lines.map(json))), ("added", num(d.added)), ("removed", num(d.removed)),
        ("coarse", .bool(d.coarse)),
    ])
}

func json(_ h: DiffHunk) -> JValue {
    obj([("lines", .array(h.lines.map(json))), ("skippedBefore", num(h.skippedBefore))])
}

func json(_ c: SceneChange) -> JValue {
    obj([
        ("kind", .string(c.kind.rawValue)), ("number", .string(c.number)),
        ("heading", .string(c.heading)), ("beforeIndex", c.beforeIndex.map(num)),
        ("afterIndex", c.afterIndex.map(num)),
    ])
}

// MARK: Repetition

func json(_ o: RepetitionOccurrence) -> JValue {
    obj([
        ("sceneNumber", .string(o.sceneNumber)), ("heading", .string(o.heading)),
        ("sceneIndex", num(o.sceneIndex)), ("speaker", str(o.speaker)), ("text", .string(o.text)),
        ("range", json(o.range)),
    ])
}

func json(_ p: RepeatedPhrase) -> JValue {
    obj([
        ("phrase", .string(p.phrase)), ("length", num(p.length)), ("scope", .string(p.scope.rawValue)),
        ("total", num(p.total)), ("occurrences", .array(p.occurrences.map(json))),
        ("speakers", .array(p.speakers.map { .string($0) })),
        ("attribution", .string(p.attribution.rawValue)), ("span", num(p.span)),
    ])
}

func json(_ r: RepetitionReport) -> JValue {
    obj([
        ("phrases", .array(r.phrases.map(json))), ("wordCount", num(r.wordCount)),
        ("truncated", .bool(r.truncated)),
    ])
}


// MARK: Corkboard

func json(_ e: TextEdit) -> JValue {
    obj([
        ("from", num(e.range.lowerBound)), ("to", num(e.range.upperBound)),
        ("insert", .string(e.replacement)),
    ])
}

func json(_ b: SceneBlock) -> JValue { obj([("from", num(b.from)), ("to", num(b.to))]) }

func json(_ p: SceneMovePlan) -> JValue {
    obj([("changes", .array(p.changes.map(json))), ("caret", num(p.caret))])
}
