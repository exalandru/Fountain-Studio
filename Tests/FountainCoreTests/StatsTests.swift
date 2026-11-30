import Foundation
import Testing

import FountainCore

// Ported from test/unit/stats.test.ts (all 4 cases).

@Suite struct StatsTests {
    static let screenplay = parseScreenplay(
        "INT. KITCHEN - DAY\n\nALICE\nHello there.\n\nEXT. STREET - NIGHT\n\nALICE\nGoodbye.\n\nBOB\nWait!\n")

    @Test func sharesItsPageCountWithProductionPagination() {
        let result = calculateStatistics(Self.screenplay)
        #expect(result.pagination.format == .a4)
        #expect(result.statistics.pageCount == result.pagination.pages.count)
        #expect(result.statistics.sceneCount == 2)
        #expect(result.statistics.characterCount == 2)
        #expect(result.statistics.locationCount == 2)
        #expect(result.statistics.speechCount == 3)
        #expect(result.statistics.estimatedMinutes == Double(result.statistics.pageCount))
    }

    @Test func classifiesDialogueLocationsAndTimesOfDay() {
        let statistics = calculateStatistics(Self.screenplay).statistics
        #expect(statistics.dialogueLines > 0)
        #expect(statistics.actionLines > 0)
        #expect(statistics.actionPercent + statistics.dialoguePercent == 100)
        #expect(statistics.intExt == IntExtCounts(int: 1, ext: 1, mixed: 0, other: 0))
        #expect(statistics.timeOfDay == TimeOfDayCounts(day: 1, night: 1, other: 0))
        #expect(statistics.characters[0].name == "ALICE")
        #expect(statistics.characters[0].speeches == 2)
    }

    /// The Stats tab ranks characters by dialogue lines and shows the total: both come from the parse, never from the view.
    @Test func countsDialogueLinesPerCharacterFromTheParse() {
        let sp = parseScreenplay(
            "INT. KITCHEN - DAY\n\nALICE\nOne line.\n\nBOB\nFirst line\nsecond line\nthird line\n\nALICE\nAgain.\n\nEXT. STREET - NIGHT\n\nBOB\n(quietly)\nOne more.\n")
        let statistics = calculateStatistics(sp).statistics
        let alice = statistics.characters.first { $0.name == "ALICE" }
        let bob = statistics.characters.first { $0.name == "BOB" }
        #expect(alice?.lines == 2)
        #expect(bob?.lines == 4, "three source lines plus one; a parenthetical is not dialogue")
        #expect(statistics.dialogueLineCount == 6)
        #expect(statistics.dialogueLineCount == statistics.characters.reduce(0) { $0 + $1.lines })
    }

    @Test func dialogueLinesStayOutOfTheExports() {
        let statistics = calculateStatistics(Self.screenplay).statistics
        #expect(!statisticsToJson(statistics).contains("dialogueLineCount"))
        #expect(!statisticsToCsv(statistics).contains("dialogue_line"))
    }

    @Test func exportsDeterministicCsvAndJson() throws {
        let statistics = calculateStatistics(Self.screenplay).statistics
        let csv = statisticsToCsv(statistics)
        #expect(csv.contains("record_type,key,name,value,pages,eighths,estimated_minutes,speeches,words,scenes"))
        #expect(csv.contains("summary,page_count"))
        #expect(csv.contains("character,,ALICE"))
        #expect(csv.contains("INT. KITCHEN - DAY"))
        let object = try #require(
            JSONSerialization.jsonObject(with: Data(statisticsToJson(statistics).utf8)) as? [String: Any])
        #expect(object["sceneCount"] as? Int == 2)
    }

    @Test func appliesTheConfigurableMinutesPerPageRatio() {
        let statistics = calculateStatistics(Self.screenplay, format: .letter, minutesPerPage: 1.5).statistics
        #expect(statistics.minutesPerPage == 1.5)
        #expect(statistics.estimatedMinutes == Double(statistics.pageCount) * 1.5)
    }

    /// Statistics can come from a pagination the caller already holds (the editor does not
    /// re-paginate to refresh the inspector).
    @Test func acceptsAnExistingPagination() {
        let pagination = paginateScreenplay(Self.screenplay, options: PaginationOptions(format: .letter))
        let reused = calculateStatistics(Self.screenplay, pagination: pagination)
        let direct = calculateStatistics(Self.screenplay, format: .letter)
        #expect(serialize(json(reused.statistics)).utf16.elementsEqual(serialize(json(direct.statistics)).utf16))
    }
}
