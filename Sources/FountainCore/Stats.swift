import Foundation

// Port of src/shared/stats/index.ts: every metric derives from the production pagination.

public struct SceneStatistic: Sendable, Equatable {
    public var number: String
    public var heading: String
    public var pages: Double
    public var eighths: Int
    public var estimatedMinutes: Double
}

public struct CharacterStatistic: Sendable, Equatable {
    public var name: String
    public var speeches: Int
    public var words: Int
    public var scenes: Int
    /// Source lines of the character's dialogue (a one-line speech counts 1): what the Stats tab ranks by. Not part of the
    /// JSON / CSV exports, which keep the reference shape.
    public var lines = 0
}

public struct IntExtCounts: Sendable, Equatable {
    public var int = 0
    public var ext = 0
    public var mixed = 0
    public var other = 0

    public init(int: Int = 0, ext: Int = 0, mixed: Int = 0, other: Int = 0) {
        self.int = int
        self.ext = ext
        self.mixed = mixed
        self.other = other
    }
}

public struct TimeOfDayCounts: Sendable, Equatable {
    public var day = 0
    public var night = 0
    public var other = 0

    public init(day: Int = 0, night: Int = 0, other: Int = 0) {
        self.day = day
        self.night = night
        self.other = other
    }
}

public struct ScreenplayStatistics: Sendable, Equatable {
    public var format: PageFormat
    public var pageCount: Int
    public var sceneCount: Int
    public var wordCount: Int
    public var characterCount: Int
    public var locationCount: Int
    public var speechCount: Int
    /// Source lines of all dialogue (the sum of the characters' `lines`); not part of the exports.
    public var dialogueLineCount = 0
    public var minutesPerPage: Double
    public var estimatedMinutes: Double
    public var actionLines: Int
    public var dialogueLines: Int
    public var actionPercent: Double
    public var dialoguePercent: Double
    public var averageSceneEighths: Double
    public var intExt: IntExtCounts
    public var timeOfDay: TimeOfDayCounts
    public var scenes: [SceneStatistic]
    public var characters: [CharacterStatistic]
}

public struct StatisticsResult: Sendable {
    public var pagination: PaginationResult
    public var statistics: ScreenplayStatistics
}

private let dayValues: Set<ExactString> = Set(
    [
        "DAY", "JOUR", "DAWN", "AUBE", "MORNING", "MATIN", "AFTERNOON", "APR\u{C8}S-MIDI",
        "APRES-MIDI",
    ].map { ExactString(value: $0) })
private let nightValues: Set<ExactString> = Set(
    [
        "NIGHT", "NUIT", "DUSK", "CR\u{C9}PUSCULE", "CREPUSCULE", "EVENING", "SOIR",
    ].map { ExactString(value: $0) })

/// `round(value, precision)`: `Math.round(value * 10^p) / 10^p`.
func statRound(_ value: Double, _ precision: Int = 1) -> Double {
    let factor = pow(10.0, Double(precision))
    return jsRound(value * factor) / factor
}

/// Calculates every metric from the production pagination (paginating when none is given).
public func calculateStatistics(
    _ screenplay: Screenplay, format: PageFormat = .a4, minutesPerPage: Double = 1
) -> StatisticsResult {
    calculateStatistics(
        screenplay, pagination: paginateScreenplay(screenplay, options: PaginationOptions(format: format)),
        minutesPerPage: minutesPerPage)
}

/// Same, from a pagination the caller already holds (it must come from `screenplay`, with default
/// options other than the format).
public func calculateStatistics(
    _ screenplay: Screenplay, pagination: PaginationResult, minutesPerPage: Double = 1
) -> StatisticsResult {
    var sceneLines = [Int](repeating: 0, count: screenplay.scenes.count)
    var actionLines = 0
    var dialogueLines = 0

    for page in pagination.pages {
        for item in page.items {
            let lines = item.lines.count + item.leadingLines
            if let s = item.sceneIndex { sceneLines[s] += lines }
            if item.elementIndex == nil { continue }
            switch item.kind {
            case .dialogue, .parenthetical, .character:
                dialogueLines += lines
            case .action, .sceneHeading, .transition, .centered, .lyrics:
                actionLines += lines
            default:
                break
            }
        }
    }

    let classified = actionLines + dialogueLines
    let scenes = screenplay.scenes.enumerated().map { index, scene -> SceneStatistic in
        let pages = Double(sceneLines[index]) / Double(pagination.linesPerPage)
        let eighths = max(1, Int(jsRound(pages * 8)))
        return SceneStatistic(
            number: scene.number, heading: scene.heading, pages: statRound(pages, 3),
            eighths: eighths, estimatedMinutes: statRound(pages * minutesPerPage))
    }

    var intExt = IntExtCounts()
    var timeOfDay = TimeOfDayCounts()
    for scene in screenplay.scenes {
        switch scene.intExt {
        case .int: intExt.int += 1
        case .ext, .est: intExt.ext += 1
        case .intExt: intExt.mixed += 1
        case nil: intExt.other += 1
        }
        let time = ExactString(value: decode(jsUppercased(units(scene.timeOfDay ?? ""))))
        if dayValues.contains(time) {
            timeOfDay.day += 1
        } else if nightValues.contains(time) {
            timeOfDay.night += 1
        } else {
            timeOfDay.other += 1
        }
    }

    var wordCount = 0
    for element in screenplay.elements where element.kind != .note && element.kind != .boneyard {
        wordCount += countWords(element.text)
    }

    var dialogueLinesBySpeaker: [String: Int] = [:]
    for element in screenplay.elements where element.kind == .dialogue {
        guard let speaker = element.speaker, !speaker.isEmpty else { continue }
        dialogueLinesBySpeaker[speaker, default: 0] += max(element.lineCount, 1)
    }
    let characters = stableSorted(screenplay.characters.values) { left, right in
        right.speeches != left.speeches
            ? right.speeches - left.speeches : jsLocaleCompare(left.name, right.name)
    }.map {
        CharacterStatistic(
            name: $0.name, speeches: $0.speeches, words: $0.words, scenes: $0.sceneIndexes.count,
            lines: dialogueLinesBySpeaker[$0.name] ?? 0)
    }

    let pageCount = pagination.pages.count
    let statistics = ScreenplayStatistics(
        format: pagination.format,
        pageCount: pageCount,
        sceneCount: screenplay.scenes.count,
        wordCount: wordCount,
        characterCount: screenplay.characters.count,
        locationCount: screenplay.locations.count,
        speechCount: screenplay.characters.values.reduce(0) { $0 + $1.speeches },
        dialogueLineCount: characters.reduce(0) { $0 + $1.lines },
        minutesPerPage: minutesPerPage,
        estimatedMinutes: statRound(Double(pageCount) * minutesPerPage),
        actionLines: actionLines,
        dialogueLines: dialogueLines,
        actionPercent: classified == 0 ? 0 : statRound(Double(actionLines) / Double(classified) * 100),
        dialoguePercent: classified == 0
            ? 0 : statRound(Double(dialogueLines) / Double(classified) * 100),
        averageSceneEighths: scenes.isEmpty
            ? 0 : statRound(Double(scenes.reduce(0) { $0 + $1.eighths }) / Double(scenes.count)),
        intExt: intExt,
        timeOfDay: timeOfDay,
        scenes: scenes,
        characters: characters)
    return StatisticsResult(pagination: pagination, statistics: statistics)
}

// MARK: Exports

private func csvCell(_ value: String) -> String {
    var needsQuotes = false
    var out = String.UnicodeScalarView()
    for s in value.unicodeScalars {
        if s == "\"" {
            needsQuotes = true
            out.append("\"")
        } else if s == "," || s == "\n" {
            needsQuotes = true
        }
        out.append(s)
    }
    return needsQuotes ? "\"" + String(out) + "\"" : value
}

private func n(_ v: Int) -> String { String(v) }
private func n(_ v: Double) -> String { jsNumberString(v) }

/// Stable rectangular table: summaries, distributions, characters and scenes.
public func statisticsToCsv(_ s: ScreenplayStatistics) -> String {
    var rows: [[String]] = [
        [
            "record_type", "key", "name", "value", "pages", "eighths", "estimated_minutes",
            "speeches", "words", "scenes",
        ],
        ["summary", "page_count", "", n(s.pageCount)],
        ["summary", "scene_count", "", n(s.sceneCount)],
        ["summary", "word_count", "", n(s.wordCount)],
        ["summary", "character_count", "", n(s.characterCount)],
        ["summary", "location_count", "", n(s.locationCount)],
        ["summary", "speech_count", "", n(s.speechCount)],
        ["summary", "minutes_per_page", "", n(s.minutesPerPage)],
        ["summary", "estimated_minutes", "", n(s.estimatedMinutes)],
        ["distribution", "action_percent", "", n(s.actionPercent)],
        ["distribution", "dialogue_percent", "", n(s.dialoguePercent)],
        ["distribution", "interior_scenes", "", n(s.intExt.int)],
        ["distribution", "exterior_scenes", "", n(s.intExt.ext)],
        ["distribution", "mixed_scenes", "", n(s.intExt.mixed)],
        ["distribution", "day_scenes", "", n(s.timeOfDay.day)],
        ["distribution", "night_scenes", "", n(s.timeOfDay.night)],
    ]
    for c in s.characters {
        rows.append(
            ["character", "", c.name, "", "", "", "", n(c.speeches), n(c.words), n(c.scenes)])
    }
    for scene in s.scenes {
        rows.append(
            [
                "scene", scene.number, scene.heading, "", n(scene.pages), n(scene.eighths),
                n(scene.estimatedMinutes),
            ])
    }
    let columnCount = rows[0].count
    let lines = rows.map { row -> String in
        let padded = row + [String](repeating: "", count: max(0, columnCount - row.count))
        return padded.map(csvCell).joined(separator: ",")
    }
    return lines.joined(separator: "\n") + "\n"
}

/// `JSON.stringify(statistics, null, 2)` plus a newline.
public func statisticsToJson(_ s: ScreenplayStatistics) -> String {
    s.jsonValue.stringified(indent: 2) + "\n"
}

extension ScreenplayStatistics {
    var jsonValue: JSONOut {
        .object([
            ("format", .string(format.rawValue)),
            ("pageCount", .number(Double(pageCount))),
            ("sceneCount", .number(Double(sceneCount))),
            ("wordCount", .number(Double(wordCount))),
            ("characterCount", .number(Double(characterCount))),
            ("locationCount", .number(Double(locationCount))),
            ("speechCount", .number(Double(speechCount))),
            ("minutesPerPage", .number(minutesPerPage)),
            ("estimatedMinutes", .number(estimatedMinutes)),
            ("actionLines", .number(Double(actionLines))),
            ("dialogueLines", .number(Double(dialogueLines))),
            ("actionPercent", .number(actionPercent)),
            ("dialoguePercent", .number(dialoguePercent)),
            ("averageSceneEighths", .number(averageSceneEighths)),
            (
                "intExt",
                .object([
                    ("int", .number(Double(intExt.int))), ("ext", .number(Double(intExt.ext))),
                    ("mixed", .number(Double(intExt.mixed))),
                    ("other", .number(Double(intExt.other))),
                ])
            ),
            (
                "timeOfDay",
                .object([
                    ("day", .number(Double(timeOfDay.day))),
                    ("night", .number(Double(timeOfDay.night))),
                    ("other", .number(Double(timeOfDay.other))),
                ])
            ),
            (
                "scenes",
                .array(
                    scenes.map {
                        .object([
                            ("number", .string($0.number)), ("heading", .string($0.heading)),
                            ("pages", .number($0.pages)), ("eighths", .number(Double($0.eighths))),
                            ("estimatedMinutes", .number($0.estimatedMinutes)),
                        ])
                    })
            ),
            (
                "characters",
                .array(
                    characters.map {
                        .object([
                            ("name", .string($0.name)), ("speeches", .number(Double($0.speeches))),
                            ("words", .number(Double($0.words))),
                            ("scenes", .number(Double($0.scenes))),
                        ])
                    })
            ),
        ])
    }
}
