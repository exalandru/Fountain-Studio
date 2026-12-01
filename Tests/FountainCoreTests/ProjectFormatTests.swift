import Foundation
import Testing

import FountainCore

// Projects, plan Step 1: the models of the `.fountainproject` folder (docs/FORMAT.md, "Project folder
// (format 1)"): the shared pieces (format gate, SourceRef, name rules) and `manifest.json`. Limits are
// written as literals on purpose: a change of a limit must break a test, not follow the constant.

func R(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }
func jparse(_ text: String) throws -> JSONValue { try JSONValue.parse(text) }
/// A JSON string literal of plain ASCII text (no escaping needed).
func q(_ s: String) -> String { "\"\(s)\"" }
func jarr(_ items: [String]) -> String { "[" + items.joined(separator: ",") + "]" }
func units(_ s: String) -> Int { s.utf16.count }

private func src(_ script: String = "a.fountain", scene: String = "INT. HALL - DAY", quote: String = "Hello.") -> String {
    "{\"script\":\(q(script)),\"scene\":\(q(scene)),\"quote\":\(q(quote))}"
}

// MARK: Shared pieces

@Suite struct ProjectSupportTests {
    @Test func theProjectHasItsOwnFormatVersion() {
        #expect(projectFormatVersion == 1)
        #expect(bibleFormatVersion == 1)
    }

    /// The format gate is the companion one, for all four files of the project.
    @Test func everyFileRefusesWhatTheCompanionFilesRefuse() {
        let decoders: [(String) throws -> Void] = [
            { _ = try ManifestFile(decoding: $0) }, { _ = try WorldFile(decoding: $0) },
            { _ = try CanonFile(decoding: $0) }, { _ = try IdeasFile(decoding: $0) },
        ]
        for decode in decoders {
            for raw in ["", "not json", "{", "null", "[]", "7", "\"x\""] {
                #expect(throws: CompanionError.unreadable, "\(raw)") { try decode(raw) }
            }
            for raw in ["{}", "{\"format\":0}", "{\"format\":-1}", "{\"format\":1.5}", "{\"format\":\"1\"}", "{\"format\":null}"] {
                #expect(throws: CompanionError.invalidFormat, "\(raw)") { try decode(raw) }
            }
            #expect(throws: CompanionError.newerFormat(2)) { try decode("{\"format\":2}") }
            #expect(throws: CompanionError.newerFormat(99)) { try decode("{\"format\":99,\"x\":1}") }
            #expect(throws: Never.self) { try decode("{\"format\":1}") }
        }
    }

    @Test(arguments: [
        ("a.fountain", true), ("Main story/Pilot.fountain", true), ("a/b/c/d.fountain", true),
        ("é/ü.fountain", true), ("a..b.fountain", true), ("..a/b.fountain", true), ("a/b..fountain", true),
        ("../x.fountain", false), ("/abs.fountain", false), ("a/../b.fountain", false), ("a/..", false),
        ("a/b/../c.fountain", false), ("a\u{0}b.fountain", false), ("a.txt", false), ("a.fountain.bak", false),
        ("a.FOUNTAIN", false), ("a.fountainstudio", false), ("", false), (".fountain", false), ("a", false),
        ("a/.fountain", true),
    ] as [(String, Bool)])
    func scriptPathContainment(_ path: String, _ ok: Bool) {
        #expect(isProjectScriptPath(path) == ok, "\(path.debugDescription)")
    }

    @Test func scriptPathLengthIsInUTF16Units() {
        #expect(isProjectScriptPath(R("a", 1_024 - 9) + ".fountain"))
        #expect(!isProjectScriptPath(R("a", 1_024 - 9 + 1) + ".fountain"))
        // An astral character is two units.
        #expect(isProjectScriptPath(R("a", 1_024 - 9 - 2) + "😀.fountain"))
        #expect(!isProjectScriptPath(R("a", 1_024 - 9 - 1) + "😀.fountain"))
    }

    @Test func aSourceRefIsKeptOrDroppedWhole() throws {
        func sources(_ refs: String...) throws -> [SourceRef] {
            let event = "{\"id\":\"e1\",\"sources\":\(jarr(refs))}"
            return try WorldFile(decoding: "{\"format\":1,\"events\":[\(event)]}").events[0].sources
        }
        let kept = try sources(
            src(), src("Spin-off/Ep. 1.fountain", scene: "", quote: ""), src("../x.fountain"), src("/abs.fountain"),
            src("a/../b.fountain"), src("a.txt"), "{\"script\":\"b.fountain\",\"scene\":\"S\"}",
            "{\"script\":\"b.fountain\",\"scene\":1,\"quote\":\"q\"}", "{\"script\":7,\"scene\":\"S\",\"quote\":\"q\"}",
            "\"a.fountain\"", "null", "[]", "{}")
        #expect(kept == [SourceRef(script: "a.fountain", scene: "INT. HALL - DAY", quote: "Hello."),
                         SourceRef(script: "Spin-off/Ep. 1.fountain", scene: "", quote: "")])
    }

    @Test func sourceRefStringsAreCutInUTF16Units() throws {
        func ref(scene: Int, quote: Int) throws -> SourceRef {
            let event = "{\"id\":\"e1\",\"sources\":[\(src(scene: R("s", scene), quote: R("q", quote)))]}"
            return try WorldFile(decoding: "{\"format\":1,\"events\":[\(event)]}").events[0].sources[0]
        }
        #expect(try units(ref(scene: 300, quote: 500).scene) == 300)
        #expect(try units(ref(scene: 301, quote: 500).scene) == 300)
        #expect(try units(ref(scene: 300, quote: 500).quote) == 500)
        #expect(try units(ref(scene: 300, quote: 501).quote) == 500)
        #expect(try units(ref(scene: 5_000, quote: 5_000).quote) == 500)
    }

    @Test func aSourceRefKeepsNoUnknownFieldAndNoOffset() throws {
        let event = "{\"id\":\"e1\",\"sources\":[{\"script\":\"a.fountain\",\"scene\":\"S\",\"quote\":\"q\",\"offset\":12,\"range\":[1,2]}]}"
        let file = try WorldFile(decoding: "{\"format\":1,\"events\":[\(event)]}")
        let out = try jparse(file.encoded()).objectValue?["events"]?.arrayValue?[0].objectValue?["sources"]?.arrayValue?[0]
        #expect(out == (try jparse("{\"quote\":\"q\",\"scene\":\"S\",\"script\":\"a.fountain\"}")))
    }

    @Test(arguments: [
        ("Main story", true), ("Spin-off", true), ("a b", true), ("é", true), ("a.b", true), (R("a", 255), true),
        ("", false), (R("a", 256), false), ("a/b", false), ("/a", false), (".hidden", false), (".", false),
        ("..", false), ("a\u{0}b", false), ("x\\y", true),
    ] as [(String, Bool)])
    func collectionFolderNames(_ name: String, _ ok: Bool) {
        #expect(isCollectionFolderName(name) == ok, "\(name.debugDescription)")
    }

    @Test func moodImageNamesAreContained() {
        for ext in ["heic", "png", "webp"] { #expect(isMoodImageName(moodImageName(id: "a1_B-2", ext: ext))) }
        #expect(moodImageName(id: "x", ext: "png") == "mood-x.png")
        #expect(isMoodImageName("mood-" + R("a", 80) + ".png"))
        for bad in [
            "", "mood-.png", "mood-" + R("a", 81) + ".png", "mood-a.gif", "mood-a.PNG", "mood-a", "mood-a.png.exe",
            "mood-a/b.png", "mood-../x.png", "../mood-a.png", "/mood-a.png", "mood-a\\b.png", "mood-a b.png",
            "mood-é.png", "mood-a.png\u{0}", "Mood-a.png", "bib-a.png", "mood.png", "mood--.png.", ".mood-a.png",
            "moods/mood-a.png",
        ] { #expect(!isMoodImageName(bad), "\(bad.debugDescription)") }
    }
}

// MARK: manifest.json

@Suite struct ManifestFileTests {
    private func decode(_ text: String) throws -> ManifestFile { try ManifestFile(decoding: text) }
    private func manifest(_ body: String) -> String { "{\"format\":1,\(body)}" }
    private func brief(_ body: String) throws -> ProjectBrief { try decode(manifest("\"brief\":{\(body)}")).brief }

    @Test func defaultBytes() throws {
        let expected = """
            {
              "assistant": {},
              "brief": {
                "logline": "",
                "moodImages": [],
                "references": [],
                "themes": [],
                "toneKeywords": []
              },
              "collections": {},
              "context": {
                "brief": true,
                "canon": true,
                "ideas": true,
                "sheets": true,
                "world": true
              },
              "format": 1,
              "name": ""
            }

            """
        #expect(ManifestFile().encoded() == expected)
        #expect(try decode("{\"format\":1}") == ManifestFile())
        #expect(try decode("{\"format\":1}").encoded() == expected)
    }

    @Test func roundTrips() throws {
        var collections = OrderedMap<CollectionNote>()
        collections["Main story"] = CollectionNote(note: "The feature.\nTwo lines.", format: "feature")
        collections["Spin-off"] = CollectionNote(note: "", format: "episodes")
        var assistant = OrderedMap<JSONValue>()
        assistant["memory"] = .array([.string("x"), .number(2), .null])
        var context = ContextSwitches()
        context.canon = false
        let original = ManifestFile(
            name: "The Last Signal",
            brief: ProjectBrief(
                logline: "A signal.\nA lie.", themes: [BriefTheme(title: "Trust", text: "Who lies?")],
                toneKeywords: ["bleak", "dry"], references: [BriefReference(title: "Alien", year: "1979", note: "Dread")],
                moodImages: ["mood-1.heic", "mood-2.png"]),
            collections: collections, context: context, assistant: assistant)
        let text = original.encoded()
        let back = try decode(text)
        #expect(back == original)
        #expect(back.encoded() == text)
        #expect(try JSONDecoder().decode(ManifestFile.self, from: try JSONEncoder().encode(original)) == original)
    }

    @Test func nameIsCollapsedTrimmedAndBounded() throws {
        #expect(try decode(manifest("\"name\":\"  The   Last \\t Signal \\n\"")).name == "The Last Signal")
        #expect(try units(decode(manifest("\"name\":\"\(R("n", 120))\"")).name) == 120)
        #expect(try units(decode(manifest("\"name\":\"\(R("n", 121))\"")).name) == 120)
        // A cut that would leave a trailing space is trimmed so that the written file reads back the same.
        let cut = try decode(manifest("\"name\":\"\(R("n", 119)) \(R("m", 10))\""))
        #expect(cut.name == R("n", 119))
        #expect(try decode(cut.encoded()) == cut)
        for wrong in ["7", "null", "[]", "{}", "true"] { #expect(try decode(manifest("\"name\":\(wrong)")).name == "", "\(wrong)") }
    }

    @Test func briefStringsAreBounded() throws {
        #expect(try units(brief("\"logline\":\"\(R("l", 1_000))\"").logline) == 1_000)
        #expect(try units(brief("\"logline\":\"\(R("l", 1_001))\"").logline) == 1_000)
        #expect(try brief("\"logline\":\"a\\nb\"").logline == "a\nb", "newlines are kept")
        for wrong in ["1", "null", "[]", "{}"] { #expect(try brief("\"logline\":\(wrong)").logline == "") }
        func theme(_ title: Int, _ text: Int) throws -> BriefTheme {
            try brief("\"themes\":[{\"title\":\"\(R("t", title))\",\"text\":\"\(R("x", text))\"}]").themes[0]
        }
        #expect(try units(theme(120, 1_000).title) == 120 && units(theme(120, 1_000).text) == 1_000)
        #expect(try units(theme(121, 1_001).title) == 120 && units(theme(121, 1_001).text) == 1_000)
        func reference(_ title: Int, _ year: Int, _ note: Int) throws -> BriefReference {
            try brief("\"references\":[{\"title\":\"\(R("t", title))\",\"year\":\"\(R("y", year))\",\"note\":\"\(R("n", note))\"}]")
                .references[0]
        }
        let ok = try reference(200, 20, 500)
        #expect(units(ok.title) == 200 && units(ok.year) == 20 && units(ok.note) == 500)
        let over = try reference(201, 21, 501)
        #expect(units(over.title) == 200 && units(over.year) == 20 && units(over.note) == 500)
    }

    @Test func briefListsAreBounded() throws {
        func themes(_ n: Int) throws -> Int {
            try brief("\"themes\":\(jarr((0..<n).map { _ in "{\"title\":\"t\",\"text\":\"x\"}" }))").themes.count
        }
        #expect(try themes(50) == 50 && themes(51) == 50)
        func references(_ n: Int) throws -> Int {
            try brief("\"references\":\(jarr((0..<n).map { _ in "{\"title\":\"t\"}" }))").references.count
        }
        #expect(try references(50) == 50 && references(51) == 50)
        func keywords(_ n: Int) throws -> Int {
            try brief("\"toneKeywords\":\(jarr((0..<n).map { q("k\($0)") }))").toneKeywords.count
        }
        #expect(try keywords(40) == 40 && keywords(41) == 40)
        func moods(_ n: Int) throws -> Int {
            try brief("\"moodImages\":\(jarr((0..<n).map { q("mood-\($0).png") }))").moodImages.count
        }
        #expect(try moods(40) == 40 && moods(41) == 40)
    }

    @Test func briefEntriesWithTheWrongShapeAreDropped() throws {
        let b = try brief(
            "\"themes\":[{\"title\":\"ok\"},\"x\",7,null,{\"title\":4,\"text\":[]}],\"references\":[\"x\",{\"title\":\"ok\",\"year\":1979}]")
        #expect(b.themes == [BriefTheme(title: "ok", text: ""), BriefTheme(title: "", text: "")])
        #expect(b.references == [BriefReference(title: "ok", year: "", note: "")])
        for wrong in ["{}", "\"x\"", "7", "null"] {
            let w = try brief("\"themes\":\(wrong),\"toneKeywords\":\(wrong),\"references\":\(wrong),\"moodImages\":\(wrong)")
            #expect(w.themes.isEmpty && w.toneKeywords.isEmpty && w.references.isEmpty && w.moodImages.isEmpty, "\(wrong)")
        }
        for wrong in ["[]", "\"x\"", "7", "null"] { #expect(try decode(manifest("\"brief\":\(wrong)")).brief == ProjectBrief()) }
    }

    @Test func toneKeywordsAreBoundedTrimmedAndFoldedUnique() throws {
        let kept = try brief(
            "\"toneKeywords\":[\"Bleak\",\"  dry   wit \",\"BLEAK\",\"bleak\",\"Épique\",\"epique\",\"\",\"   \",7,null,{},\"\(R("k", 41))\"]")
            .toneKeywords
        #expect(kept == ["Bleak", "dry wit", "Épique", R("k", 40)])
        #expect(try units(brief("\"toneKeywords\":[\"\(R("k", 40))\"]").toneKeywords[0]) == 40)
    }

    @Test func moodImagesAreContainedAndUnique() throws {
        let kept = try brief(
            "\"moodImages\":[\"mood-a.heic\",\"mood-a.heic\",\"mood-b.png\",\"mood-c.webp\",\"mood-d.gif\",\"../mood-a.png\",\"mood-a/b.png\",\"x.png\",7,\"mood-.png\"]"
        ).moodImages
        #expect(kept == ["mood-a.heic", "mood-b.png", "mood-c.webp"])
    }

    @Test func collectionsAreKeyedByFolderName() throws {
        let m = try decode(
            manifest(
                "\"collections\":{\"Main story\":{\"note\":\"n\",\"format\":\"feature\"},\".hidden\":{},\"a/b\":{},\"\":{},\"\(R("a", 256))\":{},\"bad\":\"x\",\"also\":7,\"nul\":null,\"Spin-off\":{}}"
            ))
        #expect(m.collections.keys == ["Main story", "Spin-off"])
        #expect(m.collections["Main story"] == CollectionNote(note: "n", format: "feature"))
        #expect(m.collections["Spin-off"] == CollectionNote())
        #expect(try decode(manifest("\"collections\":{\"\(R("a", 255))\":{}}")).collections.count == 1)
        for wrong in ["[]", "\"x\"", "7", "null"] { #expect(try decode(manifest("\"collections\":\(wrong)")).collections.isEmpty) }
    }

    @Test func collectionNotesAreBounded() throws {
        func note(_ n: Int, _ f: Int) throws -> CollectionNote {
            try decode(manifest("\"collections\":{\"A\":{\"note\":\"\(R("n", n))\",\"format\":\"\(R("f", f))\"}}")).collections["A"]!
        }
        #expect(try units(note(4_000, 60).note) == 4_000 && units(note(4_000, 60).format) == 60)
        #expect(try units(note(4_001, 61).note) == 4_000 && units(note(4_001, 61).format) == 60)
        #expect(try decode(manifest("\"collections\":{\"A\":{\"note\":4,\"format\":[]}}")).collections["A"] == CollectionNote())
    }

    @Test func collectionsAreBoundedToOneHundred() throws {
        func count(_ n: Int) throws -> Int {
            let body = (0..<n).map { "\(q("c\($0)")):{\"note\":\"x\"}" }.joined(separator: ",")
            return try decode(manifest("\"collections\":{\(body)}")).collections.count
        }
        #expect(try count(100) == 100 && count(101) == 100)
    }

    @Test func contextDefaultsToAllOnAndKeepsUnknownParts() throws {
        let d = try decode(manifest("\"context\":{}")).context
        #expect(d.brief && d.world && d.sheets && d.canon && d.ideas && d.extra.isEmpty)
        let m = try decode(
            manifest("\"context\":{\"brief\":false,\"world\":\"no\",\"sheets\":0,\"canon\":false,\"ideas\":null,\"voices\":false,\"x\":{\"a\":[1]}}")
        ).context
        #expect(!m.brief && m.world && m.sheets && !m.canon && m.ideas)
        #expect(m.extra.keys == ["voices", "x"])
        let out = try jparse(try decode(manifest("\"context\":{\"voices\":false,\"x\":{\"a\":[1]}}")).encoded())
            .objectValue?["context"]?.objectValue
        #expect(out?["voices"] == .bool(false))
        #expect(out?["x"] == (try jparse("{\"a\":[1]}")))
        for wrong in ["[]", "7", "\"x\"", "null"] {
            let c = try decode(manifest("\"context\":\(wrong)")).context
            #expect(c == ContextSwitches(), "\(wrong)")
        }
    }

    @Test func assistantIsKeptVerbatimWhateverItHolds() throws {
        let text = manifest("\"assistant\":{\"b\":[1,{\"c\":null}],\"a\":\"é\",\"n\":1e21,\"deep\":{\"x\":{\"y\":[]}}}")
        let m = try decode(text)
        #expect(m.assistant.count == 3 + 1)
        #expect(try jparse(m.encoded()).objectValue?["assistant"] == (try jparse("{\"a\":\"é\",\"b\":[1,{\"c\":null}],\"deep\":{\"x\":{\"y\":[]}},\"n\":1e21}")))
        for wrong in ["[1]", "\"x\"", "7", "null", "true"] { #expect(try decode(manifest("\"assistant\":\(wrong)")).assistant.isEmpty) }
    }

    @Test func unknownFieldsAreKeptAtTheRootTheBriefAndTheCollections() throws {
        let text = manifest(
            "\"future\":{\"a\":[1]},\"brief\":{\"logline\":\"l\",\"mystery\":[true],\"themes\":[{\"title\":\"t\",\"x\":1}],\"references\":[{\"title\":\"r\",\"x\":1}]},\"collections\":{\"A\":{\"note\":\"n\",\"colour\":\"red\"}},\"context\":{\"voices\":true}"
        )
        let first = try decode(text)
        let second = try decode(first.encoded())
        #expect(second == first)
        let out = try jparse(first.encoded()).objectValue
        #expect(out?["future"] == (try jparse("{\"a\":[1]}")))
        let brief = out?["brief"]?.objectValue
        #expect(brief?["mystery"] == (try jparse("[true]")))
        // Themes and references are plain lists of the schema: nothing else survives in them.
        #expect(brief?["themes"]?.arrayValue?[0].objectValue?["x"] == nil)
        #expect(brief?["references"]?.arrayValue?[0].objectValue?["x"] == nil)
        #expect(out?["collections"]?.objectValue?["A"]?.objectValue?["colour"] == .string("red"))
    }

    @Test func bytesAreDeterministicWhateverTheOrderOfTheInput() throws {
        let a = try decode("{\"format\":1,\"name\":\"N\",\"zz\":1,\"aa\":2,\"collections\":{\"B\":{},\"A\":{}}}")
        let b = try decode("{\"collections\":{\"A\":{},\"B\":{}},\"aa\":2,\"zz\":1,\"name\":\"N\",\"format\":1}")
        #expect(a.encoded() == b.encoded())
        #expect(a == b)
        #expect(a.encoded().hasSuffix("}\n"))
        #expect(a.encoded().contains("\n  \"aa\": 2,\n"), "two-space indentation, sorted keys")
    }
}
