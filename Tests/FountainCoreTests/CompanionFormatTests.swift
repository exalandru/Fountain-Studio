import Foundation
import Testing

import FountainCore

// Step 2b, part A: the companion-folder models (docs/FORMAT.md). Round trip, version refusal,
// unknown-field preservation (I6) and the sanitiser cases ported from the TypeScript tests
// (test/unit/appdata.test.ts, bible.test.ts, snapshots.test.ts, snapshot-repair.test.ts), with
// only the container adapted: `format` instead of `version`, the grouped `script.json` (`project.json` before format 2),
// `versions` instead of `snapshots`, `file` and `stats` in the entries.

private func parse(_ text: String) throws -> JSONValue { try JSONValue.parse(text) }
private func rep(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }

private func utc(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Double {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let date = calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    return date.timeIntervalSince1970 * 1000
}

// MARK: JSON value

@Suite struct JSONValueTests {
    @Test(arguments: [
        "{}", "[]", "null", "true", "false", "0", "-0", "1.5e3", "1E-2", "\"x\"", " [1 , 2 ]\n", "{\"a\":{\"b\":[null]}}",
        "\"\\u00e9\\ud83d\\ude00\\n\\/\"", "1e999", "-1e999",
    ])
    func accepts(_ text: String) throws { _ = try parse(text) }

    @Test(arguments: [
        "", "{", "[1,]", "{\"a\":1,}", "01", "+1", ".5", "1.", "1e", "'a'", "{a:1}", "\"\u{1}\"", "\"\\x\"", "\"\\u12\"",
        "tru", "nul", "[1 2]", "{\"a\" 1}", "1 2", "\u{FEFF}{}", "\"a", "NaN", "Infinity", "// c\n1",
    ])
    func rejects(_ text: String) {
        #expect(throws: JSONValue.ParseError.self) { try parse(text) }
    }

    @Test func tooDeepIsRefused() {
        #expect(throws: JSONValue.ParseError.self) { try parse(rep("[", 200) + rep("]", 200)) }
        #expect(throws: Never.self) { try parse(rep("[", 100) + rep("]", 100)) }
    }

    @Test func objectsKeepInsertionOrderAndLastDuplicateWins() throws {
        let value = try parse("{\"b\":1,\"a\":2,\"b\":3}")
        let object = try #require(value.objectValue)
        #expect(object.keys == ["b", "a"])
        #expect(object["b"] == .number(3))
    }

    @Test func keysAreComparedByCodeUnits() throws {
        let value = try parse("{\"\u{E9}\":1,\"e\u{301}\":2}")
        #expect(try #require(value.objectValue).count == 2)
    }

    @Test func infinityAndUnicodeEscapes() throws {
        #expect(try parse("1e999") == .number(.infinity))
        #expect(try parse("\"\\ud83d\\ude00\"") == .string("😀"))
    }

    @Test func encodingSortsKeysIndentsAndEndsWithANewline() throws {
        let text = try parse("{\"b\":[1,{\"z\":null,\"a\":true}],\"a\":\"\u{E9}\\n\",\"c\":{},\"d\":[]}").encoded()
        #expect(
            text == """
                {
                  "a": "\u{E9}\\n",
                  "b": [
                    1,
                    {
                      "a": true,
                      "z": null
                    }
                  ],
                  "c": {},
                  "d": []
                }

                """)
    }

    @Test func numbersAreWrittenLikeJavaScript() throws {
        let text = try parse("[1e21,1e-7,0.1,-0,100,1.5e300,12345678901234567890,1e999]").encoded()
        #expect(text == "[\n  1e+21,\n  1e-7,\n  0.1,\n  0,\n  100,\n  1.5e+300,\n  12345678901234567000,\n  null\n]\n")
    }

    @Test func orderedMapEqualityIgnoresInsertionOrder() throws {
        let ab = try parse("{\"a\":1,\"b\":2}")
        #expect(ab == (try parse("{\"b\":2,\"a\":1}")))
        #expect(ab != (try parse("{\"a\":1}")))
    }
}

// MARK: script.json

@Suite struct ScriptFileTests {
    private func decode(_ text: String) throws -> ScriptFile { try ScriptFile(decoding: text) }

    @Test func defaultsRoundTripAndLiveInsideTheirBounds() throws {
        // A default outside its clamp range would be rewritten on the next open (appdata.test.ts).
        let defaults = ScriptFile()
        #expect(try decode(defaults.encoded()) == defaults)
        #expect(try decode("{\"format\":1}") == defaults)
        #expect(defaults.view.sidebar.width == 280 && defaults.view.preview.width == 320)
        #expect(defaults.view.corkboard.visible == false && defaults.view.timeline.zoom == 1)
        #expect(defaults.revision.colour == .blue && defaults.revision.versionId == nil)
    }

    @Test func roundTripsTheCurrentFormat() throws {
        var data = ScriptFile()
        data.view.preview.syncScroll = true
        data.view.sidebar.activeTab = .characters
        data.view.timeline.colorMode = .timeOfDay
        data.view.timeline.zoom = 1.7
        data.view.corkboard.visible = true
        data.view.corkboard.colorMode = .none
        data.view.corkboard.cardWidth = 320
        data.revision.versionId = "snap-3f2a"
        data.revision.lockedAt = 1_700_000_000_000
        data.revision.colour = .pink
        data.assistant.rewrite.lastTone = .cinematic
        data.assistant.rewrite.customStyle = "Sec et elliptique"
        data.assistant.inconsistencies = FindingsState(
            items: [
                Finding(
                    id: "inconsistency-1", type: .continuity, severity: .minor, description: "Le verre change de main.",
                    references: [FindingReference(sceneNumber: "2", heading: "INT. BAR - NUIT", quote: "Elle tient le verre.")],
                    suggestion: "Conserver la même main.", status: .resolved)
            ], analyzedAt: 42)
        #expect(try decode(data.encoded()) == data)
    }

    @Test func refusesUnreadableAndInvalidFiles() {
        for text in ["{", "", "[]", "null", "\"x\"", "{\"format\":1} x"] {
            #expect(throws: CompanionError.unreadable, "\(text)") { try decode(text) }
        }
        for text in ["{}", "{\"format\":\"1\"}", "{\"format\":0}", "{\"format\":-1}", "{\"format\":1.5}", "{\"format\":null}", "{\"format\":true}"] {
            #expect(throws: CompanionError.invalidFormat, "\(text)") { try decode(text) }
        }
    }

    @Test func refusesANewerMajorWithItsVersion() {
        #expect(throws: CompanionError.newerFormat(3)) { try decode("{\"format\":3,\"view\":{\"sidebar\":{\"width\":300}}}") }
        #expect(throws: CompanionError.newerFormat(99)) { try decode("{\"format\":99}") }
        #expect(throws: CompanionError.newerFormat(Int.max)) { try decode("{\"format\":1e300}") }
    }

    @Test func fillsMissingFieldsAndBoundsUnsafeWidths() throws {
        let parsed = try decode(
            """
            {"format":1,
             "view":{"sidebar":{"width":-100,"filter":"\(rep("x", 300))"},
                     "preview":{"width":10000},
                     "timeline":{"zoom":99,"colorMode":"timeOfDay"},
                     "corkboard":{"cardWidth":4,"colorMode":"rainbow","visible":"yes"}},
             "revision":{"versionId":"../escape","lockedAt":12,"colour":"turquoise"}}
            """)
        #expect(parsed.view.sidebar.width == 220)
        #expect(parsed.view.sidebar.filter.utf16.count == 200)
        #expect(parsed.view.preview.width == 760)
        #expect(parsed.view.sidebar.activeTab == .structure)
        #expect(parsed.view.preview.activeTab == .statistics)
        #expect(parsed.view.timeline.zoom == 2.5)
        #expect(parsed.view.timeline.colorMode == .timeOfDay)
        #expect(parsed.view.corkboard.cardWidth == 180)
        #expect(parsed.view.corkboard.colorMode == .intExt)
        #expect(parsed.view.corkboard.visible == false)
        // A reference that is not an id is no reference: the screenplay reads as unlocked.
        #expect(parsed.revision.versionId == nil)
        #expect(parsed.revision.lockedAt == nil)
        #expect(parsed.revision.colour == .blue)
    }

    @Test func keepsALockedReferenceAndItsColour() throws {
        let parsed = try decode("{\"format\":1,\"revision\":{\"versionId\":\"snap-abc123\",\"lockedAt\":99,\"colour\":\"cherry\"}}")
        #expect(parsed.revision.versionId == "snap-abc123" && parsed.revision.lockedAt == 99 && parsed.revision.colour == .cherry)
    }

    @Test func keepsVoiceFindingsPerCharacterAndBoundsWhatAFileMayCarry() throws {
        let parsed = try decode(
            """
            {"format":1,"assistant":{"voiceConsistency":{
              "ALICE":{"analyzedAt":12,"items":[{"id":"v1","type":"voice","severity":"major","description":"Registre trop soutenu.","references":[]}]},
              "":{"items":[]},"\(rep("x", 400))":{"items":[]},"BOB":"not an object"}}}
            """)
        let voices = parsed.assistant.voiceConsistency
        #expect(voices["ALICE"]?.items.first?.type == .voice)
        #expect(voices["ALICE"]?.analyzedAt == 12)
        #expect(voices[""] == nil)
        #expect(voices["BOB"] == nil)
        #expect(voices.keys.allSatisfy { $0.utf16.count <= 200 })
    }

    @Test func migratesRetiredTabsToTheDefaults() throws {
        let parsed = try decode("{\"format\":1,\"view\":{\"sidebar\":{\"activeTab\":\"syntax\"},\"preview\":{\"activeTab\":\"brainstorm\"}}}")
        #expect(parsed.view.sidebar.activeTab == .structure)
        #expect(parsed.view.preview.activeTab == .statistics)
        #expect(try decode("{\"format\":1,\"view\":{\"preview\":{\"activeTab\":\"inconsistencies\"}}}").view.preview.activeTab == .statistics)
    }

    @Test func boundsTheAnalysisLists() throws {
        let items = (0..<520).map { "{\"id\":\"f\($0)\",\"type\":\"plot\",\"severity\":\"info\",\"description\":\"d\"}" }.joined(separator: ",")
        let parsed = try decode("{\"format\":1,\"assistant\":{\"inconsistencies\":{\"items\":[\(items)]}}}")
        #expect(parsed.assistant.inconsistencies.items.count == 500)
        let voices = (0..<320).map { "\"c\($0)\":{\"items\":[]}" }.joined(separator: ",")
        #expect(try decode("{\"format\":1,\"assistant\":{\"voiceConsistency\":{\(voices)}}}").assistant.voiceConsistency.count == 300)
    }

    // MARK: Unknown fields

    private let withUnknowns = """
        {"format":1,"theme":"dark","future":{"nested":[1,{"deep":true}]},
         "view":{"mode":"x","sidebar":{"visible":true,"mood":1},"preview":{"extra":[1,2]},
                 "timeline":{"later":{"a":1}},"corkboard":{"lane":"a"}},
         "revision":{"versionId":"snap-1","lockedAt":5,"colour":"blue","note":"x"},
         "assistant":{"memory":[],"rewrite":{"lastTone":"formal","history":["a"]},
                      "inconsistencies":{"items":[],"analyzedAt":3,"cursor":9},
                      "voiceConsistency":{"BOB":{"items":[],"analyzedAt":1,"tag":"x"}},
                      "repetitions":{"items":[],"extra":null}}}
        """

    @Test func unknownFieldsSurviveARoundTrip() throws {
        let first = try decode(withUnknowns)
        let reencoded = first.encoded()
        let second = try decode(reencoded)
        #expect(second == first)
        let out = try parse(reencoded)
        func at(_ path: [String]) -> JSONValue? {
            var current: JSONValue? = out
            for key in path { current = current?.objectValue?[key] }
            return current
        }
        #expect(at(["theme"]) == .string("dark"))
        #expect(at(["future"]) == (try parse("{\"nested\":[1,{\"deep\":true}]}")))
        #expect(at(["view", "mode"]) == .string("x"))
        #expect(at(["view", "sidebar", "mood"]) == .number(1))
        #expect(at(["view", "preview", "extra"]) == (try parse("[1,2]")))
        #expect(at(["view", "timeline", "later", "a"]) == .number(1))
        #expect(at(["view", "corkboard", "lane"]) == .string("a"))
        #expect(at(["revision", "note"]) == .string("x"))
        #expect(at(["assistant", "memory"]) == .array([]))
        #expect(at(["assistant", "rewrite", "history"]) == (try parse("[\"a\"]")))
        #expect(at(["assistant", "inconsistencies", "cursor"]) == .number(9))
        #expect(at(["assistant", "voiceConsistency", "BOB", "tag"]) == .string("x"))
        #expect(at(["assistant", "repetitions", "extra"]) == .null)
        #expect(reencoded == second.encoded(), "a second pass changes nothing")
    }

    @Test func unknownFieldsOfFindingsAreNotKept() throws {
        let parsed = try decode(
            "{\"format\":1,\"assistant\":{\"inconsistencies\":{\"items\":[{\"id\":\"a\",\"type\":\"plot\",\"severity\":\"info\",\"description\":\"d\",\"mood\":1,\"references\":[{\"sceneNumber\":\"1\",\"heading\":\"h\",\"quote\":\"q\",\"x\":1}]}]}}}")
        let item = try #require(try parse(parsed.encoded()).objectValue?["assistant"]?.objectValue?["inconsistencies"]?.objectValue?["items"]?.arrayValue?.first?.objectValue)
        #expect(item["mood"] == nil)
        #expect(item["references"]?.arrayValue?.first?.objectValue?["x"] == nil)
    }

    @Test func aKnownFieldWithAnInvalidValueIsRepairedNotPreserved() throws {
        let parsed = try decode("{\"format\":1,\"view\":{\"sidebar\":{\"width\":\"wide\",\"activeTab\":7}}}")
        let out = try parse(parsed.encoded())
        #expect(out.objectValue?["view"]?.objectValue?["sidebar"]?.objectValue?["width"] == .number(280))
        #expect(out.objectValue?["view"]?.objectValue?["sidebar"]?.objectValue?["activeTab"] == .string("structure"))
    }

    // MARK: Encoding

    @Test func encodingIsDeterministicWhateverTheOrderOfTheKeys() throws {
        let a = try decode("{\"format\":1,\"view\":{\"sidebar\":{\"width\":300,\"visible\":false}},\"zeta\":1,\"alpha\":2}")
        let b = try decode("{\"alpha\":2,\"zeta\":1,\"view\":{\"sidebar\":{\"visible\":false,\"width\":300}},\"format\":1}")
        #expect(a.encoded() == b.encoded())
        #expect(a.encoded().hasSuffix("}\n") && !a.encoded().hasSuffix("\n\n"))
        let lines = a.encoded().split(separator: "\n").map(String.init)
        #expect(lines.first == "{" && lines[1].hasPrefix("  \"alpha\""))
        let top = lines.filter { $0.hasPrefix("  \"") }.compactMap { $0.split(separator: "\"").dropFirst().first.map(String.init) }
        #expect(top == ["alpha", "assistant", "format", "revision", "view", "zeta"])
    }

    @Test func worksThroughCodable() throws {
        let original = try decode(withUnknowns)
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(ScriptFile.self, from: data) == original)
    }

    @Test func nonBMPAndCombiningTextSurvives() throws {
        var data = ScriptFile()
        data.view.sidebar.filter = "garage 😀 e\u{301} \u{E9}"
        let back = try decode(data.encoded())
        #expect(back.view.sidebar.filter.utf16.elementsEqual(data.view.sidebar.filter.utf16))
    }
}

// MARK: bible.json

@Suite struct BibleFileTests {
    private func decode(_ text: String) throws -> BibleFile { try BibleFile(decoding: text) }
    private func entry(_ id: String, kind: String = "character", name: String = "Alice", rest: String = "") -> String {
        "{\"id\":\"\(id)\",\"kind\":\"\(kind)\",\"name\":\"\(name)\"\(rest.isEmpty ? "" : ",")\(rest)}"
    }
    private func file(_ entries: String...) -> String { "{\"format\":1,\"entries\":[\(entries.joined(separator: ","))]}" }

    @Test func kindsAreAClosedSet() {
        for kind in ["character", "location", "object", "concept"] { #expect(BibleEntryKind(rawValue: kind) != nil) }
        for kind in ["characters", "place", "object ", "Character", ""] { #expect(BibleEntryKind(rawValue: kind) == nil) }
    }

    @Test func identifiersAreStableAndStrict() {
        for id in ["bib-abc123", "bib-a", "bib-A_B-9", "bib--test", "some-id-within-length-limit", rep("a", 80)] {
            #expect(isBibleId(id), "\(id)")
        }
        for id in ["bib with space", "", rep("a", 81), "id$pecial", "id/name", "é", "bib-é", "a.b"] { #expect(!isBibleId(id), "\(id)") }
        #expect(!isBibleId(nil))
    }

    @Test func emptyBibleRoundTrips() throws {
        let original = BibleFile()
        #expect(try decode(original.encoded()) == original)
        #expect(original.encoded() == "{\n  \"entries\": [],\n  \"format\": 1\n}\n")
    }

    @Test func roundTripsABibleWithEntries() throws {
        var fields = OrderedMap<String>()
        fields["role"] = "Protagonist"
        fields["wants"] = "Survival"
        let bible = BibleFile(entries: [
            BibleEntry(id: "bib-abc123", kind: .character, name: "Alice", fields: fields, updatedAt: 1_770_000_000_000)
        ])
        #expect(try decode(bible.encoded()) == bible)
    }

    @Test func sanitisesNamesLikeTheTypeScript() {
        #expect(sanitizeBibleName("  two   spaces    ") == "two spaces")
        #expect(sanitizeBibleName("  trimmed   ") == "trimmed")
        #expect(sanitizeBibleName(rep("x", maxBibleNameLength + 10)).utf16.count == maxBibleNameLength)
        #expect(sanitizeBibleName("    ") == "")
        #expect(sanitizeBibleName("a\u{A0}\u{2003}\tb\n") == "a b")
    }

    @Test func fieldsKeepNewlinesAndAreBounded() {
        #expect(sanitizeBibleField("Line one\nLine two\n") == "Line one\nLine two\n")
        #expect(sanitizeBibleField(rep("x", maxBibleFieldLength + 100)).utf16.count == maxBibleFieldLength)
    }

    @Test func eachKindOffersAFixedSetOfFields() {
        #expect(BibleEntryKind.character.fields == ["role", "wants", "fears", "arc", "voice", "background"])
        #expect(BibleEntryKind.location.fields == ["atmosphere", "meaning", "history"])
        #expect(BibleEntryKind.object.fields == ["significance", "history"])
        #expect(BibleEntryKind.concept.fields == ["definition", "rules"])
    }

    @Test func garbageIsRefusedAtTheContainerAndNewerFormatsToo() throws {
        for raw in ["", "not json", "{", "{{", "null", "[]"] {
            #expect(throws: CompanionError.unreadable, "\(raw)") { try decode(raw) }
        }
        #expect(throws: CompanionError.newerFormat(99)) { try decode("{\"format\":99,\"entries\":[]}") }
        #expect(throws: CompanionError.invalidFormat) { try decode("{\"entries\":[]}") }
        #expect(try decode("{\"format\":1}").entries.isEmpty, "missing entries read as an empty bible")
        #expect(try decode("{\"format\":1,\"entries\":{}}").entries.isEmpty)
    }

    @Test func dropsMalformedEntriesKeepsSoundOnes() throws {
        let parsed = try decode(
            file(
                entry("bib-1", rest: "\"aliases\":[],\"image\":null,\"fields\":{},\"draftedAt\":null,\"updatedAt\":1"),
                "{\"id\":\"\",\"kind\":\"character\",\"name\":\"Bob\",\"fields\":{},\"draftedAt\":null,\"updatedAt\":1}",
                entry("bib-3", kind: "unknown", name: "Charlie"),
                entry("bib-4", name: ""),
                entry("bib-5", kind: "object", name: "The Key", rest: "\"fields\":{\"significance\":\"Important\"}"),
                "\"text\"", "null", "7", "[]"))
        #expect(parsed.entries.map(\.id) == ["bib-1", "bib-5"])
    }

    @Test func dropsADuplicatedIdKeepingTheFirst() throws {
        let parsed = try decode(file(entry("bib-same", name: "First"), entry("bib-same", name: "Second", rest: "\"updatedAt\":2")))
        #expect(parsed.entries.count == 1 && parsed.entries[0].name == "First")
    }

    @Test func anInvalidEntryStillClaimsItsId() throws {
        let parsed = try decode(file(entry("bib-x", kind: "unknown"), entry("bib-x", name: "Late")))
        #expect(parsed.entries.isEmpty)
    }

    @Test func boundsTheListToMaxEntries() throws {
        let entries = (0..<(maxBibleEntries + 10)).map { entry("bib-entry-\($0)", name: "Character \($0)") }.joined(separator: ",")
        #expect(try decode("{\"format\":1,\"entries\":[\(entries)]}").entries.count == maxBibleEntries)
    }

    @Test func dropsUnknownFieldKeysOfTheProse() throws {
        let parsed = try decode(file(entry("bib-abc", rest: "\"fields\":{\"role\":\"Protagonist\",\"invented\":\"y\",\"significance\":\"z\",\"wants\":4}")))
        let fields = parsed.entries[0].fields
        #expect(fields["role"] == "Protagonist")
        #expect(fields["invented"] == nil && fields["significance"] == nil && fields["wants"] == nil)
        #expect(fields.count == 1)
    }

    @Test func sanitisesNamesAndFieldsDuringDecode() throws {
        let parsed = try decode(file(entry("bib-san", name: "  spaced   name   ", rest: "\"fields\":{\"role\":\"\(rep("r", 4100))\"}")))
        #expect(parsed.entries[0].name == "spaced name")
        #expect(parsed.entries[0].fields["role"]?.utf16.count == maxBibleFieldLength)
    }

    @Test func rejectsMissingOrNonFiniteTimestamps() throws {
        let parsed = try decode(
            "{\"format\":1,\"entries\":[{\"id\":\"bib-t\",\"kind\":\"character\",\"name\":\"Alice\",\"draftedAt\":1e999,\"updatedAt\":1e999},{\"id\":\"bib-u\",\"kind\":\"character\",\"name\":\"B\",\"draftedAt\":\"x\"}]}")
        #expect(parsed.entries.map(\.draftedAt) == [nil, nil])
        #expect(parsed.entries.map(\.updatedAt) == [0, 0])
    }

    @Test func aNameThatIsNotAStringIsDroppedNotCoerced() throws {
        let parsed = try decode(
            "{\"format\":1,\"entries\":[{\"id\":\"bib-1\",\"kind\":\"character\",\"name\":{},\"fields\":{}},{\"id\":\"bib-2\",\"kind\":\"character\",\"name\":42},{\"id\":\"bib-3\",\"kind\":\"character\",\"name\":\"ALICE\"}]}")
        #expect(parsed.entries.map(\.name) == ["ALICE"])
    }

    @Test func validatesBoundsAndDeduplicatesAliasesOnTheFoldedForm() throws {
        let parsed = try decode(
            file(
                entry(
                    "bib-1", kind: "location", name: "MÉGALOPOLE",
                    rest: "\"aliases\":[\"MÉGALOPOLE - REMPARTS\",\"MEGALOPOLE - REMPARTS\",\"megalopole\",\"   \",42,{\"name\":\"nope\"}]")))
        #expect(parsed.entries[0].aliases == ["MÉGALOPOLE - REMPARTS"])
    }

    @Test func boundsTheAliasList() throws {
        let aliases = (0..<(maxBibleAliases + 20)).map { "\"ALIAS \($0)\"" }.joined(separator: ",")
        let parsed = try decode(file(entry("bib-1", kind: "location", name: "LIEU", rest: "\"aliases\":[\(aliases)]")))
        #expect(parsed.entries[0].aliases.count <= maxBibleAliases)
        #expect(parsed.entries[0].aliases.count == maxBibleAliases)
    }

    @Test func keepsAPictureNameOnlyWhenItMatchesTheSheetId() throws {
        let parsed = try decode(
            file(
                entry("bib-1", name: "A", rest: "\"image\":\"bib-1.webp\""),
                entry("bib-2", name: "B", rest: "\"image\":\"../../secret.webp\""),
                entry("bib-3", name: "C", rest: "\"image\":\"bib-9.webp\""),
                entry("bib-4", name: "D", rest: "\"image\":\"bib-4.png\""),
                entry("bib-5", name: "E", rest: "\"image\":\"bib-5.heic\""),
                entry("bib-6", name: "F", rest: "\"image\":\"bib-6.gif\""),
                entry("bib-7", name: "G", rest: "\"image\":\"bib/bib-7.png\""),
                entry("bib-8", name: "H", rest: "\"image\":\"BIB-8.png\""),
                entry("bib-9", name: "I", rest: "\"image\":\"bib-9.png.exe\""),
                entry("bib-10", name: "J", rest: "\"image\":12"),
                entry("bib-11", name: "K", rest: "\"image\":\"bib-11.png\\u0000\"")))
        #expect(parsed.entries.map(\.image) == ["bib-1.webp", nil, nil, "bib-4.png", "bib-5.heic", nil, nil, nil, nil, nil, nil])
    }

    @Test func pictureReferencesAreFileNamesOnly() {
        for bad in ["../x.png", "a/b.png", "a\\b.png", ".png", "..png", ""] { #expect(!isBibleImageName(bad, id: "bib-1"), "\(bad)") }
        #expect(isBibleImageName("bib-1.png", id: "bib-1"))
        #expect(bibleImageName(id: "bib-1", ext: "heic") == "bib-1.heic")
    }

    @Test func encodingIsStableAndHumanReadable() throws {
        let bible = BibleFile()
        let text = bible.encoded()
        #expect(text.hasSuffix("\n"))
        #expect(try parse(text).objectValue?["entries"] == .array([]))
        #expect(try parse(text).objectValue?["format"] == .number(1))
    }

    @Test func unknownFieldsOfTheRootAndOfEntriesAreKeptThoseOfFieldsAreNot() throws {
        let text = "{\"format\":1,\"schema\":\"future\",\"entries\":[{\"id\":\"bib-1\",\"kind\":\"character\",\"name\":\"A\",\"mood\":{\"a\":[1]},\"tags\":[\"x\"],\"fields\":{\"role\":\"r\",\"mystery\":\"m\"}}]}"
        let first = try decode(text)
        let second = try decode(first.encoded())
        #expect(second == first)
        let out = try parse(first.encoded()).objectValue
        #expect(out?["schema"] == .string("future"))
        let entry = out?["entries"]?.arrayValue?.first?.objectValue
        #expect(entry?["mood"] == (try parse("{\"a\":[1]}")))
        #expect(entry?["tags"] == (try parse("[\"x\"]")))
        #expect(entry?["fields"]?.objectValue?["mystery"] == nil, "prose keys outside the kind's set are dropped, like the TypeScript")
        #expect(entry?["fields"]?.objectValue?["role"] == .string("r"))
    }

    @Test func canonicalOrderIsByKindThenBaseLetterName() {
        func e(_ id: String, _ kind: BibleEntryKind, _ name: String) -> BibleEntry { BibleEntry(id: id, kind: kind, name: name) }
        let bible = BibleFile(entries: [
            e("1", .concept, "Pacte"), e("2", .character, "zoé"), e("3", .location, "Bar"), e("4", .character, "Émile"),
            e("5", .character, "alice"), e("6", .object, "Clé"), e("7", .character, "Alice"), e("8", .character, "ÉMILE"),
        ])
        #expect(bible.canonicallyOrdered().entries.map(\.id) == ["5", "7", "4", "8", "2", "3", "6", "1"])
    }

    @Test func worksThroughCodable() throws {
        let bible = try decode(file(entry("bib-1", rest: "\"mood\":1")))
        let data = try JSONEncoder().encode(bible)
        #expect(try JSONDecoder().decode(BibleFile.self, from: data) == bible)
    }
}

// MARK: versions/index.json and file names

@Suite struct VersionsIndexTests {
    private func decode(_ text: String) throws -> VersionsIndex { try VersionsIndex(decoding: text) }
    private func entry(
        _ id: String = "snap-1", name: String = "Avant l’acte III", date: String = "1770000000000", file: String? = nil,
        stats: String = "{\"bytes\":1024,\"lines\":42,\"scenes\":3}"
    ) -> String {
        let fileName = file ?? "20260202-0240-avant-l-acte-iii-\(id).fountain"
        return "{\"id\":\"\(id)\",\"name\":\"\(name)\",\"date\":\(date),\"file\":\"\(fileName)\",\"stats\":\(stats)}"
    }
    private func index(_ entries: String...) -> String { "{\"format\":1,\"versions\":[\(entries.joined(separator: ","))]}" }

    @Test func roundTrips() throws {
        let original = try decode(index(entry()))
        #expect(original.versions.count == 1)
        #expect(try decode(original.encoded()) == original)
        #expect(original.versions[0].stats == VersionStats(bytes: 1024, lines: 42, scenes: 3))
    }

    @Test func refusesAnythingUnusableAtTheContainer() {
        for raw in ["", "not json", "null", "[]"] { #expect(throws: CompanionError.unreadable, "\(raw)") { try decode(raw) } }
        #expect(throws: CompanionError.invalidFormat) { try decode("{}") }
        #expect(throws: CompanionError.newerFormat(3)) { try decode("{\"format\":3,\"versions\":[]}") }
        #expect(throws: CompanionError.invalidSchema) { try decode("{\"format\":1}") }
        #expect(throws: CompanionError.invalidSchema) { try decode("{\"format\":1,\"versions\":{}}") }
    }

    @Test func dropsMalformedEntriesAndKeepsTheSoundOnesNewestFirst() throws {
        let parsed = try decode(
            index(
                entry("good-1"), "{\"id\":\"no timestamp\"}", "{\"id\":\"spaces not allowed\",\"date\":1,\"file\":\"x.fountain\"}",
                "{\"date\":1770000000000,\"file\":\"x.fountain\"}", entry("good-2", date: "1770000100000"), "\"text\"", "null", "[]",
                entry("bad-file", file: "../evasion.fountain"), entry("bad-ext", file: "version.txt"),
                entry("dot-file", file: ".hidden.fountain"), entry("slash", file: "a/b.fountain"),
                entry("zero", date: "0"), entry("neg", date: "-5")))
        #expect(parsed.versions.map(\.id) == ["good-2", "good-1"])
    }

    @Test func rejectsADuplicatedIdKeepingTheFirst() throws {
        let parsed = try decode(index(entry("same", name: "Premier"), entry("same", name: "Second")))
        #expect(parsed.versions.count == 1 && parsed.versions[0].name == "Premier")
    }

    @Test func ordersNewestFirstAndBoundsTheList() throws {
        let many = (0..<(maxVersions + 20)).map { entry("snap-\($0)", date: "\(1_770_000_000_000 + $0 * 1_000)", file: "v\($0).fountain") }
        let parsed = try decode("{\"format\":1,\"versions\":[\(many.joined(separator: ","))]}")
        #expect(parsed.versions.count == maxVersions)
        let dates = parsed.versions.map(\.date)
        #expect(dates == dates.sorted(by: >))
    }

    @Test func equalDatesKeepTheirListedOrder() throws {
        let parsed = try decode(index(entry("b"), entry("a"), entry("c", date: "1770000000001"), entry("d")))
        #expect(parsed.versions.map(\.id) == ["c", "b", "a", "d"])
    }

    @Test func repairsNumericFieldsInsteadOfDiscardingTheEntry() throws {
        let parsed = try decode(index(entry(stats: "{\"bytes\":-5,\"lines\":\"x\",\"scenes\":3.7}")))
        #expect(parsed.versions[0].stats == VersionStats(bytes: 0, lines: 0, scenes: 3))
        let missing = try decode(index("{\"id\":\"snap-1\",\"date\":5,\"file\":\"a.fountain\"}"))
        #expect(missing.versions[0].stats == VersionStats())
        #expect(missing.versions[0].name == "Untitled version")
    }

    @Test func namesAreSanitisedWithAFallback() {
        #expect(sanitizeVersionName(nil, fallback: "Défaut") == "Défaut")
        #expect(sanitizeVersionName(.string("   "), fallback: "Défaut") == "Défaut")
        #expect(sanitizeVersionName(.number(42), fallback: "Défaut") == "Défaut")
        #expect(sanitizeVersionName(.string("  deux   espaces  "), fallback: "Défaut") == "deux espaces")
        #expect(sanitizeVersionName(.string(rep("x", 400)), fallback: "Défaut").utf16.count == 120)
    }

    @Test func unknownFieldsOfTheRootAndOfEntriesAreKept() throws {
        let text = "{\"format\":1,\"note\":[1],\"versions\":[{\"id\":\"snap-1\",\"name\":\"n\",\"date\":5,\"file\":\"a.fountain\",\"stats\":{\"bytes\":1,\"lines\":2,\"scenes\":3},\"pinned\":true}]}"
        let first = try decode(text)
        let second = try decode(first.encoded())
        #expect(second == first)
        let out = try parse(first.encoded()).objectValue
        #expect(out?["note"] == .array([.number(1)]))
        #expect(out?["versions"]?.arrayValue?.first?.objectValue?["pinned"] == .bool(true))
    }

    @Test func worksThroughCodable() throws {
        let value = try decode(index(entry()))
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(VersionsIndex.self, from: data) == value)
    }

    // MARK: Naming is a containment boundary (snapshots.test.ts)

    private static let hostile = [
        "../../../etc/passwd", "..", ".", "....//....//evasion", "/absolute/path", "C:\\Windows\\System32",
        "nom\\avec\\antislash", "nom/avec/slash", ".hidden", "espaces   partout", "accentué — ponctué !", "nul\u{0}byte",
    ]

    @Test(arguments: hostile) func slugContains(_ name: String) {
        let slug = VersionNaming().slug(name)
        #expect(!slug.isEmpty)
        #expect(slug.unicodeScalars.allSatisfy { ($0.value >= 0x61 && $0.value <= 0x7A) || ($0.value >= 0x30 && $0.value <= 0x39) || $0 == "-" })
        #expect(!slug.contains("/") && !slug.contains("\\") && !slug.contains(".."))
        #expect(!slug.hasPrefix("-") && !slug.hasPrefix("."))
    }

    @Test func neverYieldsAnEmptySlug() {
        for name in ["", "   ", "...", "///", "???", "\u{0}"] { #expect(!VersionNaming().slug(name).isEmpty) }
        #expect(VersionNaming().slug("???") == "version")
    }

    @Test func fileNameHasNoPathSeparator() {
        let name = VersionNaming().fileName(id: "snap-abc", name: "../../evasion", createdAt: 1_770_000_000_000)
        #expect(!name.contains("/") && !name.contains("\\"))
        #expect(name.hasSuffix(".fountain") && name.contains("snap-abc"))
        #expect(isContainedFileName(name))
    }

    @Test func foldsAccentsAndCollapsesRuns() {
        #expect(VersionNaming().slug("Avant l’acte III") == "avant-l-acte-iii")
        #expect(VersionNaming().slug("Réécriture — séquence 12") == "reecriture-sequence-12")
    }

    @Test func boundsTheSlugLength() {
        #expect(VersionNaming().slug(rep("a", 500)).count <= 48)
    }

    @Test func stampsSortNaturally() {
        let naming = VersionNaming(timeZone: TimeZone(identifier: "UTC")!)
        let earlier = naming.stamp(utc(2026, 7, 30, 19, 12))
        let later = naming.stamp(utc(2026, 7, 31, 8, 40))
        #expect(earlier == "20260730-1912" && later == "20260731-0840")
        #expect(earlier.utf16.lexicographicallyPrecedes(later.utf16))
    }

    @Test func stampsAreLocalTime() {
        let paris = VersionNaming(timeZone: TimeZone(identifier: "Europe/Paris")!)
        #expect(paris.stamp(utc(2026, 7, 30, 19, 12)) == "20260730-2112")
        #expect(paris.stamp(utc(2026, 12, 31, 23, 59)) == "20270101-0059")
    }

    @Test func containedFileNames() {
        for good in ["a.fountain", "20260101-1200-x-snap-1.fountain", "é.fountain"] { #expect(isContainedFileName(good), "\(good)") }
        for bad in ["", "../a", "a/b", "a\\b", ".hidden", "a..b", "a\u{0}b", rep("a", 256)] { #expect(!isContainedFileName(bad), "\(bad)") }
    }

    // MARK: parseSnapshotFileName (snapshot-repair.test.ts)

    @Test func aFileNameProvesTheIdentityOfItsVersion() throws {
        let naming = VersionNaming.electron(timeZone: TimeZone(identifier: "UTC")!)
        let fileName = naming.fileName(id: "snap-abc", name: "avant acte III", createdAt: utc(2026, 7, 30, 19, 12))
        let parsed = try #require(naming.parse(fileName: fileName))
        // The name is the lossy reverse of the slug: lower case, spaces for hyphens.
        #expect(parsed.id == "snap-abc" && parsed.name == "avant acte iii" && parsed.createdAt == utc(2026, 7, 30, 19, 12))
        #expect(naming.fileName(id: parsed.id, name: parsed.name, createdAt: parsed.createdAt) == fileName)
    }

    @Test func rejectsUnknownOrphansThatDoNotEncodeASnapId() {
        let naming = VersionNaming()
        #expect(naming.parse(fileName: "notes.fountain") == nil)
        #expect(naming.parse(fileName: "20260101-1200-hello.fountain") == nil)
        #expect(naming.parse(fileName: "20260101-1200-hello-snap-1.txt") == nil)
        #expect(naming.parse(fileName: ".20260101-1200-hello-snap-1.fountain") == nil)
        #expect(naming.parse(fileName: "20260101-1200-a..b-snap-1.fountain") == nil)
    }

    @Test func aStampThatDoesNotRoundTripIsRefused() {
        let paris = VersionNaming(timeZone: TimeZone(identifier: "Europe/Paris")!)
        #expect(paris.createdAt(fromStamp: "20270328-0230") == nil, "inside the spring gap")
        #expect(paris.createdAt(fromStamp: "20260230-1200") == nil)
        #expect(paris.createdAt(fromStamp: "20261301-1200") == nil)
        #expect(paris.createdAt(fromStamp: "00991231-1200") == nil)
        #expect(paris.createdAt(fromStamp: "20260101-1200") != nil)
    }
}
