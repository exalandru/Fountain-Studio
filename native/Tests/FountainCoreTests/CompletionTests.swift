import Foundation
import Testing

import FountainCore

// Step 3c: the editor autocomplete (src/renderer/editor/autocomplete.ts) and the part of
// @codemirror/autocomplete that orders what it offers.
//
//  1. Golden parity: the REAL TypeScript source answers at every caret position of 20 documents
//     (scripts/oracle/completion.ts -> Golden/completion-*.cases.json); Swift must answer the same
//     (`from`, option labels / types / boosts in order, `validFor`).
//  2. Table tests of every branch of the source, citing its lines.
//  3. The ordering CodeMirror applies (fuzzy score + boost, label order), with the scores worked out
//     from FuzzyMatcher (node_modules/@codemirror/autocomplete/dist/index.js:220-345).

private enum CompletionGolden {
    static let fixtures = [
        "complet", "title-late", "title-edge", "title-only", "quirks-body", "inline-edge", "dual-dialogue",
        "boneyard-nested", "crlf", "empty", "no-trailing-newline", "numbering-edge", "generated-120pages",
    ]
    static let synthetic = [
        "title-keys", "title-late", "headings", "headings-no-locations", "forced-and-blocks", "no-index",
        "index-order",
    ]
    static let all = Array(Set(fixtures + synthetic)).sorted()

    static func load(_ name: String) throws -> JValue {
        let url = try Resources.directory("Golden").appendingPathComponent("completion-\(name).cases.json")
        return try JSONParser.parse(Array(try Data(contentsOf: url)))
    }

    static func strings(_ v: JValue?) -> [String] { (v?.array ?? []).compactMap(\.text) }
}

@Suite struct CompletionParityTests {
    @Test(arguments: CompletionGolden.all)
    func sourceMatchesTheTypeScriptAtEveryCaretPosition(name: String) throws {
        let golden = try CompletionGolden.load(name)
        let text = try #require(golden["text"]?.text)
        let ix = try #require(golden["index"])
        let index = CompletionIndex(
            characters: CompletionGolden.strings(ix["characters"]),
            locations: CompletionGolden.strings(ix["locations"]),
            times: CompletionGolden.strings(ix["times"]))

        // Lists, once each.
        let lists: [[Suggestion]] = try (golden["lists"]?.array ?? []).map { list in
            try list.array.map { entry in
                let parts = entry.array
                let label = try #require(parts[0].text)
                let kindName = try #require(parts[1].text)
                let kind = try #require(SuggestionKind(rawValue: kindName))
                let boost = try #require(parts[2].int)
                return Suggestion(label: label, kind: kind, boost: boost)
            }
        }

        // CodeMirror's document ends a line at a lone CR too (`doc.toString()` joins with \n, which the TS lexer
        // then sees); the Swift lexer keeps a lone CR inside its line, as it does for the file. So the
        // positions of the golden are mapped on the document as CodeMirror holds it.
        let cmText = text.replacingOccurrences(of: "\r(?!\n)", with: "\n", options: .regularExpression)
        let doc = LexDocument(text: cmText)
        let probes = try #require(golden["probes"]?.array)
        #expect(!probes.isEmpty)
        var answered = 0
        for probe in probes {
            let p = probe.array
            let lineIndex = try #require(p[0].int)
            let column = try #require(p[1].int)
            try #require(lineIndex < doc.lines.count, "\(name): line \(lineIndex) missing from the lexed document")
            let line = doc.lines[lineIndex]
            try #require(line.from + column <= line.to, "\(name): column \(column) past the line \(lineIndex)")
            let before = String(decoding: doc.units[line.from..<(line.from + column)], as: UTF16.self)
            let got = completionSource(lines: doc.lines, lineIndex: lineIndex, textBefore: before, index: index)

            if case .null = p[2] {
                #expect(got == nil, "\(name) \(lineIndex):\(column): expected no suggestions, got \(got?.options.count ?? 0)")
                continue
            }
            answered += 1
            let want = p[2].array
            let wantFrom = try #require(want[0].int)
            let wantList = lists[try #require(want[1].int)]
            let wantValid = try #require(want[2].text)
            guard let got else {
                Issue.record("\(name) \(lineIndex):\(column): expected \(wantList.count) suggestions, got none")
                continue
            }
            #expect(got.from == wantFrom, "\(name) \(lineIndex):\(column): from")
            #expect(got.validFor.rawValue == wantValid, "\(name) \(lineIndex):\(column): validFor")
            let same =
                got.options.count == wantList.count
                && zip(got.options, wantList).allSatisfy {
                    exactlyEqual($0.label, $1.label) && $0.kind == $1.kind && $0.boost == $1.boost
                }
            #expect(same, "\(name) \(lineIndex):\(column): options differ (\(got.options.map(\.label)) vs \(wantList.map(\.label)))")
        }
        // The oracle must have exercised the source (not a golden of nulls).
        if !["empty"].contains(name) { #expect(answered > 0, "\(name): the golden holds no answer at all") }
    }

    @Test(arguments: CompletionGolden.fixtures)
    func indexOfTheParseEqualsTheTypeScriptIndex(name: String) throws {
        let golden = try CompletionGolden.load(name)
        let text = try #require(golden["text"]?.text)
        let ix = try #require(golden["index"])
        let built = buildCompletionIndex(parseScreenplay(text))
        #expect(built.characters.map(u) == CompletionGolden.strings(ix["characters"]).map(u), "\(name) characters")
        #expect(built.locations.map(u) == CompletionGolden.strings(ix["locations"]).map(u), "\(name) locations")
        #expect(built.times.map(u) == CompletionGolden.strings(ix["times"]).map(u), "\(name) times")
    }

    @Test func theCorpusIndexIsWhatTheMockupScriptShows() throws {
        let built = buildCompletionIndex(parseScreenplay(try Resources.fixtureText("complet")))
        #expect(built.characters.first == "JULIE")  // most speeches first
        #expect(built.times.contains("JOUR") && built.times.contains("NUIT"))
        #expect(!built.locations.isEmpty)
    }
}

// MARK: - Table: every branch of the source

@Suite struct CompletionContextTests {
    static let index = CompletionIndex(
        characters: ["JULIE", "MARC"], locations: ["CINÉMA LE ROYAL - HALL", "RUE"], times: ["NUIT", "JOUR"])

    /// The source for the caret at the end of `text`'s last line (`|` marks the caret when given).
    static func source(_ document: String, index: CompletionIndex = index) -> (source: CompletionSource, from: Int)? {
        let caret = document.firstIndex(of: "|")
        let text = document.replacingOccurrences(of: "|", with: "")
        let doc = LexDocument(text: text)
        let offset = caret.map { document.utf16.distance(from: document.startIndex, to: $0) } ?? text.utf16.count
        return doc.completionSource(caret: offset, index: index)
    }

    static func labels(_ r: (source: CompletionSource, from: Int)?) -> [String] { r?.source.options.map(\.label) ?? [] }

    // autocomplete.ts:61-86 — title page keys
    @Test func titlePageKeyAtTheTopOfTheFile() throws {
        let r = try #require(Self.source("Ti"))
        #expect(r.source.options.map(\.label) == CompletionLists.titleKeys)
        #expect(r.source.options.first == Suggestion(label: "Title: ", kind: .property, boost: 50))
        #expect(r.source.options.contains { $0.label == "Draft date: " })
        #expect(r.source.validFor == .titleKey)
        #expect(r.from == 0)
    }

    @Test func titleKeyLineAfterAnotherKeyAndItsContinuation() throws {
        let r = try #require(Self.source("Title: A\n    continued\nCr"))
        #expect(r.source.validFor == .titleKey)
        #expect(r.from == 23)  // "Title: A\n" (9) + "    continued\n" (14): "Cr" starts at 23, no indent
    }

    @Test func titleKeyOffersNothingOnceAColonIsTyped() {
        // Falls through to the other rules: "Title:" is not upper case, not a heading → nothing.
        #expect(Self.source("Title: A") == nil)
        #expect(Self.source("Title:") == nil)
    }

    @Test func titleKeyNotOfferedAfterTheBodyStarted() {
        // beforeBody is false: a lower-case word in the body is not a key.
        #expect(Self.source("INT. A - DAY\n\nsome") == nil)
    }

    @Test func titleKeyFromSkipsTheIndentation() throws {
        let r = try #require(Self.source("  Ti"))
        #expect(r.from == 2)
    }

    // :88-105 — times of day after a dash
    @Test func headingAfterADashOffersTheTimesOfTheDocumentThenTheFixedOnes() throws {
        let r = try #require(Self.source("INT. CINÉMA LE ROYAL - HALL - "))
        let l = r.source.options.map(\.label)
        #expect(Array(l.prefix(2)) == ["NUIT", "JOUR"])  // the document's, in index order
        #expect(l.dropFirst(2).first == "AUBE")  // then TIMES_OF_DAY without the ones already listed
        #expect(l.filter { $0 == "NUIT" || $0 == "JOUR" }.count == 2)
        #expect(l.count == 2 + timesOfDay.count - 2)
        #expect(r.source.options.map(\.boost).prefix(3) == [40, 39, 38])
        #expect(r.source.options.allSatisfy { $0.kind == .constant })
        #expect(r.source.validFor == .heading)
    }

    @Test func timeFromIsWhereTheTypedTextStarts() throws {
        let text = "EXT. RUE - NU"
        let r = try #require(Self.source(text))
        #expect(r.from == text.utf16.count - 2)
        let r2 = try #require(Self.source("EXT. RUE -   NU"))  // spaces after the dash are skipped
        #expect(r2.from == "EXT. RUE -   ".utf16.count)
    }

    @Test func aDashNotPrecededByASpaceIsNotAnAfterDash() throws {
        // "CINÉMA-HALL": no `\s-`; the location rule applies instead.
        let r = try #require(Self.source("INT. CINÉMA-HALL"))
        #expect(r.source.options.allSatisfy { $0.kind == .variable })
    }

    @Test func onlyTheLastDashCounts() throws {
        let r = try #require(Self.source("INT. A - B - C"))
        #expect(r.source.options.first?.kind == .constant)
        #expect(r.from == "INT. A - B - ".utf16.count)
        // two dashes in a row: "-- " ends with a dash preceded by a dash, not a space.
        let r2 = try #require(Self.source("INT. WAIT -- "))
        #expect(r2.source.options.first?.kind == .variable)
    }

    // :107-117 — locations after INT./EXT./EST./I/E. or a forcing dot
    @Test(arguments: [
        ("INT. ", 5), ("EXT. R", 5), ("int. ca", 5), ("INT./EXT. ca", 10), ("int./ext. car", 10), ("I/E. tr", 5),
        ("EST. tower", 5), (".NIGHT", 1), (". ", 1), ("INT", 3), ("INT.", 4), ("EXT.CRAMPED", 4),
        ("  INT. X", 7), ("INTERNAL AFFAIRS", 3),
    ])
    func locationsAfterAPrefix(text: String, from: Int) throws {
        // After one line of action: at the very top "INT" would be taken for a title page key.
        let lead = "Action.\n\n"
        let r = try #require(Self.source(lead + text))
        #expect(r.source.options.map(\.label) == Self.index.locations)
        #expect(r.source.options.allSatisfy { $0.kind == .variable })
        #expect(r.source.options.map(\.boost) == [40, 39])
        #expect(r.source.validFor == .heading)
        #expect(r.from == lead.utf16.count + from, "\(text)")
    }

    @Test func noLocationsMeansTheBlockRulesApply() throws {
        let none = CompletionIndex(characters: ["A"], locations: [], times: [])
        let r = try #require(Self.source("INT. ", index: none))
        // "INT. " equals its upper case → the block rule answers.
        #expect(r.source.validFor == .block)
    }

    // :120-127 — @
    @Test func forcedCharacter() throws {
        let r = try #require(Self.source("Action.\n\n@ju"))
        #expect(r.source.options.map(\.label) == ["JULIE", "MARC"])
        #expect(r.source.options.map(\.boost) == [60, 59])
        #expect(r.source.options.allSatisfy { $0.kind == .function })
        #expect(r.source.validFor == .forcedCharacter)
        #expect(r.from == "Action.\n\n@".utf16.count)
        let indented = try #require(Self.source("  @M"))
        #expect(indented.from == 3)
    }

    @Test func forcedCharacterWithNoCharactersIsAnEmptyListNotNil() throws {
        let r = try #require(Self.source("@", index: CompletionIndex()))
        #expect(r.source.options.isEmpty)
    }

    // :129-143 — start of a block
    @Test func blockStartOffersCharactersScenePrefixesAndTransitions() throws {
        let r = try #require(Self.source("Action.\n\nJU"))
        let l = r.source.options
        #expect(l.map(\.label) == ["JULIE", "MARC"] + CompletionLists.scenePrefixes + CompletionLists.transitions)
        #expect(l.map(\.boost) == [60, 59, 30, 29, 28, 27, 26, 10, 9, 8, 7, 6, 5, 4])
        #expect(l.map(\.kind) == [.function, .function] + Array(repeating: .keyword, count: 12))
        #expect(r.source.validFor == .block)
        #expect(r.from == "Action.\n\n".utf16.count)
    }

    @Test func blockStartAtTheVeryFirstLineAndAfterABlankLine() throws {
        #expect(Self.source("J") != nil)  // index 0: previousEmpty
        #expect(Self.source("a\n\nJ") != nil)
    }

    @Test func blockStartNotAfterAnActionLine() {
        #expect(Self.source("Action.\nJU") == nil)  // the previous line is not empty
        #expect(Self.source("JULIE\nM") == nil)
    }

    @Test func blockStartNeedsUpperCase() {
        #expect(Self.source("Action.\n\njul") == nil)
        #expect(Self.source("Action.\n\nJu") == nil)
    }

    @Test func blockStartWithNothingTypedIsOfferedOnAnEmptyLine() throws {
        let r = try #require(Self.source("Action.\n\n"))  // an empty line after a blank one
        #expect(r.source.validFor == .block)
        #expect(r.from == "Action.\n\n".utf16.count)
    }

    @Test func aTransitionLineIsNotACharacterButStillGetsTheBlockList() throws {
        let r = try #require(Self.source("Action.\n\nCUT"))
        #expect(r.source.options.contains { $0.label == "CUT TO:" })
    }

    @Test func accentedUpperCaseIsUpperCase() throws {
        #expect(Self.source("Action.\n\nÉL") != nil)
        #expect(Self.source("Action.\n\nél") == nil)
    }

    // :145 — anything else
    @Test func anythingElseOffersNothing() {
        #expect(Self.source("Action.\n\nthe quick") == nil)
        #expect(Self.source("JULIE\n(softly)") == nil)
        #expect(Self.source("JULIE\nHello there") == nil)
    }

    @Test func caretInTheMiddleOfALineUsesTheTextBeforeIt() throws {
        let r = try #require(Self.source("Action.\n\nJU|LIE"))
        #expect(r.from == "Action.\n\n".utf16.count)
        let mid = Self.source("INT. RUE - |JOUR")
        #expect(mid?.source.options.first?.kind == .constant)
    }

    @Test func everythingIsUTF16() throws {
        // Astral characters before the caret: offsets are UTF-16 units, as in JS.
        let r = try #require(Self.source("INT. 😀 - NU"))
        #expect(r.from == "INT. 😀 - ".utf16.count)
    }
}

// MARK: - Table: validFor

@Suite struct CompletionValidityTests {
    @Test(arguments: [
        (CompletionValidity.titleKey, "", true), (.titleKey, "Draft date", true), (.titleKey, "Écrit", true),
        (.titleKey, "Title:", false), (.titleKey, "a1", false), (.titleKey, "ÿ", true), (.titleKey, "Ā", false),
        (.heading, "CINÉMA - HALL", true), (.heading, "l'été 12", true), (.heading, "A.B", false),
        (.heading, "A/B", false), (.heading, "日本", true),
        (.forcedCharacter, "MARC (V.O.)", true), (.forcedCharacter, "A:B", false), (.forcedCharacter, "A/B", false),
        (.block, "INT./EXT. ", true), (.block, "CUT TO:", true), (.block, "Cut", false), (.block, "É", true),
        (.block, "A1", true), (.block, "A,", false),
    ])
    func accepts(kind: CompletionValidity, typed: String, expected: Bool) {
        #expect(kind.accepts(typed) == expected, "\(kind) \(typed)")
    }
}

// MARK: - Ordering (CodeMirror sortOptions + FuzzyMatcher)

@Suite struct CompletionRankingTests {
    static func sug(_ label: String, _ boost: Int, _ kind: SuggestionKind = .function) -> Suggestion {
        Suggestion(label: label, kind: kind, boost: boost)
    }

    @Test func nothingTypedKeepsBoostOrderWithTheNotFullPenalty() {
        let ranked = rankCompletions([Self.sug("JULIE", 60), Self.sug("MARC", 59), Self.sug("INT.", 30)], typed: "")
        #expect(ranked.map(\.suggestion.label) == ["JULIE", "MARC", "INT."])
        #expect(ranked.map(\.score) == [-100 + 60, -100 + 59, -100 + 30])  // index.js:254-255
    }

    @Test func oneCharacterMatchesOnlyAtTheStart() {
        let ranked = rankCompletions(
            [Self.sug("JULIE", 60), Self.sug("MARC", 59), Self.sug("J", 10), Self.sug("jo", 0)], typed: "J")
        // J: the whole word (0) + 10; JULIE: not full (-100) + 60; jo: folded (-200), not full (-100); MARC: no match.
        #expect(ranked.map(\.suggestion.label) == ["J", "JULIE", "jo"])
        #expect(ranked.map(\.score) == [0 + 10, -100 + 60, -300 + 0])  // index.js:261-269
    }

    @Test func aPrefixMatchBeatsEverythingElseOfTheSameBoost() {
        // "JU" is a prefix of JULIE (-100), inside MAJUSCULE (direct > 0: -700 - length 9).
        let ranked = rankCompletions([Self.sug("MAJUSCULE", 60), Self.sug("JULIE", 59)], typed: "JU")
        #expect(ranked.map(\.suggestion.label) == ["JULIE", "MAJUSCULE"])
        #expect(ranked.map(\.score) == [-100 + 59, -700 - 9 + 60])  // index.js:271-273, 330-331
    }

    @Test func caseFoldedPrefixMatchHasTheFoldPenaltyAndTheLengthGap() {
        // "ju" against JULIE: adjacent match from 0, folded: -200 - 5, not the whole word: -100.
        let ranked = rankCompletions([Self.sug("JULIE", 60)], typed: "ju")
        #expect(ranked.map(\.score) == [-200 - 5 - 100 + 60])  // index.js:328-329
        // The whole word, folded: -200 - length, no NotFull.
        #expect(rankCompletions([Self.sug("JU", 0)], typed: "ju").map(\.score) == [-200 - 2])
    }

    @Test func acronymMatchByWordStart() {
        // "CH" against "CASTLE HALL": C, then H at a word start; every word start seen was matched
        // (`wordAdjacent`): ByWord (-100) - word.length (11). index.js:326-327.
        let r = rankCompletions([Self.sug("CASTLE HALL", 40, .variable)], typed: "CH")
        #expect(r.map(\.score) == [-100 - 11 + 40])
    }

    @Test func anAccentedLetterCountsAsAWordBoundaryLikeCodeMirrorDoes() {
        // index.js:314-316: below U+00FF only [0-9a-z] and [A-Z] are word characters, so É is a
        // non-word and the M after it "starts a word" that the pattern does not match: not adjacent.
        // "CL" against "CINÉMA LE": by word from 0 but with a gap: ByWord + NotStart + Gap - length (9).
        let r = rankCompletions([Self.sug("CINÉMA LE", 0, .variable)], typed: "CL")
        #expect(r.map(\.score) == [-100 - 700 - 1100 - 9])  // index.js:333-335
    }

    @Test func aWordThatDoesNotContainThePatternIsDropped() {
        #expect(rankCompletions([Self.sug("MARC", 60)], typed: "JU").isEmpty)
        #expect(rankCompletions([Self.sug("JU", 60)], typed: "JUL").isEmpty)  // shorter than the pattern: index.js:256
    }

    @Test func ordersTiesByLocaleCompareOfTheLabel() {
        // Same score (same boost, same match): the label decides, `localeCompare`: É sorts with E (ICU,
        // primary strength first: ELO < ELS < EMI < EMM).
        let ranked = rankCompletions(
            [Self.sug("ÉMILE", 50), Self.sug("ELSA", 50), Self.sug("EMMA", 50), Self.sug("ÉLODIE", 50)], typed: "")
        #expect(ranked.map(\.suggestion.label) == ["ÉLODIE", "ELSA", "ÉMILE", "EMMA"])
    }

    @Test func aBoostOutweighsTheMatchQualityOnlyInsideItsRange() {
        // Character boost 60 vs scene prefix 30 with nothing typed: characters first.
        let all =
            JulieMarc.options + CompletionLists.scenePrefixes.enumerated().map { Self.sug($1, 30 - $0, .keyword) }
        let ranked = rankCompletions(all, typed: "")
        #expect(ranked.map(\.suggestion.label).prefix(4) == ["JULIE", "MARC", "INT.", "EXT."])
    }

    @Test func typingIntSlashShowsTheCombinedPrefixFirst() {
        let prefixes = CompletionLists.scenePrefixes.enumerated().map { Self.sug($1, 30 - $0, .keyword) }
        let ranked = rankCompletions(prefixes, typed: "INT")
        // INT. (prefix, not full, boost 30) then INT./EXT. (prefix, boost 27); the others do not contain INT.
        #expect(ranked.map(\.suggestion.label) == ["INT.", "INT./EXT."])
    }

    @Test func thirtyCharactersMeetTheScenePrefixesAndTiesFallToTheLabel() {
        // Character #30 has boost 60 - 30 = 30, as INT.: same score, label order decides.
        var names: [String] = []
        for i in 0..<31 { names.append(String(format: "ZZ%02d", i)) }
        let list = names.enumerated().map { Self.sug($1, 60 - $0) } + [Self.sug("INT.", 30, .keyword)]
        let ranked = rankCompletions(list, typed: "")
        let at30 = ranked.filter { $0.score == -100 + 30 }.map(\.suggestion.label)
        #expect(at30 == ["INT.", "ZZ30"])
    }

    @Test func equalNeighboursAreCollapsed() {
        let ranked = rankCompletions([Self.sug("MARC", 60), Self.sug("MARC", 60)], typed: "")
        #expect(ranked.count == 1)
        // A different boost is a different completion.
        #expect(rankCompletions([Self.sug("MARC", 60), Self.sug("MARC", 50)], typed: "").count == 2)
    }

    @Test func theStaleByWordBufferOfCodeMirrorIsKept() {
        // index.js:320 reads `byWord.length` as "a word start was already matched", but the buffer is
        // created with the matcher and outlives one word. "XYZ CAT HAT" for "CH": its first word start
        // (X) is not matched; on a fresh matcher that costs nothing (-100 ByWord -700 NotStart - 11)
        // but after "CAT HAT" has written into the buffer it clears `wordAdjacent` (-1100 Gap more).
        let alone = rankCompletions([Self.sug("XYZ CAT HAT", 0)], typed: "CH")
        #expect(alone.map(\.score) == [-100 - 700 - 11])
        let both = rankCompletions([Self.sug("CAT HAT", 0), Self.sug("XYZ CAT HAT", 0)], typed: "CH")
        #expect(both.map(\.score) == [-100 - 7, -100 - 700 - 1100 - 11])
    }
}

private enum JulieMarc {
    static let options = [
        Suggestion(label: "JULIE", kind: .function, boost: 60), Suggestion(label: "MARC", kind: .function, boost: 59),
    ]
}
