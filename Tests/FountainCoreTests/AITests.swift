import Foundation
import Testing

import FountainCore

// Step 2b, part C: the assistant's prompts and response parsers (src/shared/ai/index.ts and
// rewrite-contract.ts). Golden parity against the frozen TypeScript, plus the vitest cases of
// test/unit/ai.test.ts (all but `sanitizeAiConfig`, which is provider configuration: Step 9).

private let now = 1_800_000_000_000

private func strings(_ values: [String]) -> JValue { .array(values.map { .string($0) }) }
private func exact(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }

private let selections: [(String, String)] = [
    (
        "plain",
        "Un ciel immense, cuivré, figé dans un crépuscule éternel. Une lueur persiste, telle une braise sous les cendres."
    ),
    ("emphasis", "Un ciel **cuivré** s’étend."),
    ("camera", "CAMÉRA plonge sur le ciel.\n\nUn ciel immense."),
    ("dialogue", "ALICE\nJe pars."),
]

private func json(_ result: RewriteContractResult) -> JValue {
    switch result {
    case .accepted(let variants): return obj([("ok", .bool(true)), ("variants", strings(variants))])
    case .rejected(let reason): return obj([("ok", .bool(false)), ("reason", .string(reason.rawValue))])
    }
}

private func parsersJSON(_ text: String) -> JValue {
    var bible = OrderedMap<String>()
    bible = parseBibleDraft(text, allowed: ["role", "wants", "fears"])
    return obj([
        ("rewrite", strings(parseRewriteVariants(text))),
        ("accept", obj(selections.map { ($0.0, json(acceptRewriteVariants(text, selection: $0.1))) })),
        ("suggestions", strings(parseShortSuggestions(text))),
        ("suggestionsMax3", strings(parseShortSuggestions(text, maximum: 3))),
        ("names", strings(parseCharacterNameSuggestions(text))),
        ("namesMax2", strings(parseCharacterNameSuggestions(text, maximum: 2))),
        ("inconsistencies", .array(parseInconsistencies(text, now: now).map(json))),
        ("bible", .object(bible.entries.map { ($0.key, JValue.string($0.value)) }.sorted { utf16Less($0.0, $1.0) })),
    ])
}

// MARK: Parity

@Suite struct AIParityTests {
    static let responses = CompanionResources.names("txt", in: "ai")

    @Test(arguments: responses) func parsersMatchTypeScript(_ name: String) throws {
        let text = try CompanionResources.text("ai", file: "\(name).txt")
        let golden = try CompanionResources.golden("ai-response-\(name).parsers")
        expectNoDifference(golden, parsersJSON(text), "ai/\(name)")
    }

    @Test func constantsAndSmallHelpersMatchTypeScript() throws {
        let g = try CompanionResources.golden("ai-constants.static")
        func check(_ key: String, _ actual: String) {
            #expect(exact(g[key]?.stringValue ?? "<missing>", actual), "\(key)")
        }
        check("rewriteSystem", rewriteSystemPrompt)
        check("synonymSystem", synonymSystemPrompt)
        check("characterNamesSystem", characterNamesSystemPrompt)
        check("bibleSystem", bibleSystemPrompt)
        for (key, build) in [
            ("inconsistencySystem", inconsistencySystemPrompt), ("voiceSystem", voiceConsistencySystemPrompt),
            ("repetitionSystem", structuralRepetitionSystemPrompt),
        ] as [(String, (PromptLocale) -> String)] {
            for locale in PromptLocale.allCases {
                #expect(exact(g[key]?[locale.rawValue]?.stringValue ?? "<missing>", build(locale)), "\(key) \(locale)")
            }
        }
        #expect(g["temperature"]?["factual"]?.numberValue == modeTemperature(.factual))
        #expect(g["temperature"]?["creative"]?.numberValue == modeTemperature(.creative))
        #expect(g["tones"]?.arrayValue?.compactMap(\.stringValue) == RewriteTone.allCases.map(\.rawValue))
        let tokenTexts = ["1234567", "", "a", "é😀x", String(repeating: "a", count: 7000), "e\u{301}"]
        for (entry, text) in zip(try #require(g["tokens"]?.arrayValue), tokenTexts) {
            #expect(entry["length"]?.intValue == text.utf16.count)
            #expect(entry["value"]?.intValue == approximateTokens(text), "tokens of \(entry["text"]?.stringValue ?? "")")
        }
        for entry in try #require(g["plausible"]?.arrayValue) {
            let name = try #require(entry["name"]?.stringValue)
            #expect(entry["value"]?.boolValue == isPlausibleCharacterName(name), "plausible: \(name.debugDescription)")
        }
    }

    @Test func rewriteContractMatchesTypeScript() throws {
        let cases = try #require(try CompanionResources.golden("ai-contract.cases").arrayValue)
        #expect(cases.count > 30)
        for entry in cases {
            let selection = try #require(entry["selection"]?.stringValue)
            let variant = try #require(entry["variant"]?.stringValue)
            let label = "\(selection.debugDescription) -> \(variant.debugDescription)"
            #expect(entry["structural"]?.boolValue == introducesStructuralEscape(selection: selection, variant: variant), "structural \(label)")
            #expect(entry["emphasis"]?.boolValue == introducesEmphasisDrift(selection: selection, variant: variant), "emphasis \(label)")
            #expect(entry["camera"]?.boolValue == introducesCameraStructure(selection: selection, variant: variant), "camera \(label)")
        }
    }

    // MARK: Prompts built from the oracle fixtures

    static let fixtures = Resources.fixtureNames

    @Test(arguments: fixtures) func promptsMatchTypeScript(_ fixture: String) throws {
        let source = try Resources.fixtureText(fixture)
        let g = try Resources.golden(fixture, "ai")
        let screenplay = parseScreenplay(source)
        let units = Array(source.utf16)
        func sceneText(_ index: Int) -> String {
            guard screenplay.scenes.indices.contains(index) else { return "" }
            let range = screenplay.scenes[index].range
            return String(decoding: units[range.from..<range.to], as: UTF16.self)
        }
        func same(_ expected: JValue?, _ actual: String, _ what: String) {
            #expect(exact(expected?.stringValue ?? "<missing>", actual), "\(fixture): \(what)")
        }
        func template(_ value: JValue?, _ payload: String, _ actual: String, _ what: String) {
            let wrapped = (value?["before"]?.stringValue ?? "<missing>") + payload + (value?["after"]?.stringValue ?? "")
            #expect(exact(wrapped, actual), "\(fixture): \(what)")
        }

        #expect(g["tokens"]?.intValue == approximateTokens(source))

        for entry in try #require(g["synonyms"]?.arrayValue) {
            let scene = try #require(entry["scene"]?.intValue)
            same(entry["prompt"], buildSynonymPrompt(word: try #require(entry["word"]?.stringValue), sceneContext: sceneText(scene)), "synonym \(scene)")
        }

        for entry in try #require(g["rewrites"]?.arrayValue) {
            let element = screenplay.elements[try #require(entry["element"]?.intValue)]
            let toneName = try #require(entry["tone"]?.stringValue)
            let tone = try #require(RewriteTone(rawValue: toneName))
            let input = RewritePromptInput(
                selection: element.text, elementKind: element.kind.rawValue, speaker: element.speaker, tone: tone,
                customStyle: try #require(entry["customStyle"]?.stringValue))
            same(entry["prompt"], buildRewritePrompt(input), "rewrite \(element.kind.rawValue) \(tone)")
        }

        for entry in try #require(g["names"]?.arrayValue) {
            let styleName = try #require(entry["style"]?.stringValue)
            let style = try #require(CharacterNameStyle(rawValue: styleName))
            let existing = try #require(entry["existing"]?.arrayValue).compactMap(\.stringValue)
            same(
                entry["prompt"],
                buildCharacterNamesPrompt(
                    currentName: try #require(entry["name"]?.stringValue), existingNames: existing,
                    sceneContext: sceneText(try #require(entry["scene"]?.intValue)), style: style), "names \(style)")
        }

        template(g["inconsistency"], source, buildInconsistencyPrompt(screenplay: source), "inconsistency")
        template(g["factExtraction"], source, buildFactExtractionPrompt(screenplayChunk: source), "fact extraction")
        template(g["factCrossCheck"], source, buildFactCrossCheckPrompt(facts: source), "fact cross-check")

        let contents = screenplay.scenes.indices.map(sceneText)
        for entry in try #require(g["chunkings"]?.arrayValue) {
            let limit = try #require(entry["limit"]?.intValue)
            let expected = try #require(entry["runs"]?.arrayValue).map { run -> String in
                let bounds = run.arrayValue!.map { $0.intValue! }
                return contents[bounds[0]..<bounds[1]].joined(separator: "\n\n")
            }
            let actual = chunkScenes(contents, maximumTokens: limit)
            #expect(actual.count == expected.count, "\(fixture): chunk count at \(limit)")
            for (a, e) in zip(actual, expected) { #expect(exact(a, e), "\(fixture): chunk at \(limit)") }
        }

        let views = screenplay.scenes.map(SceneView.init)
        let digest = buildSceneDigest(views)
        same(g["repetition"]?["digest"], digest, "digest")
        same(g["repetition"]?["prompt"], buildStructuralRepetitionPrompt(digest: digest), "repetition prompt")

        for entry in try #require(g["voices"]?.arrayValue) {
            let name = try #require(entry["name"]?.stringValue)
            let context = buildCharacterVoiceContext(scenes: views, characterName: name)
            same(entry["context"], context, "voice context of \(name)")
            template(entry["template"], context, buildVoiceConsistencyPrompt(characterName: name, context: context), "voice prompt of \(name)")
        }

        for entry in try #require(g["bible"]?.arrayValue) {
            let fields = try #require(entry["fields"]?.arrayValue).compactMap(\.stringValue)
            same(
                entry["prompt"],
                buildBibleDraftPrompt(
                    kind: try #require(entry["kind"]?.stringValue), name: try #require(entry["name"]?.stringValue),
                    fields: fields, context: sceneText(try #require(entry["scene"]?.intValue))), "bible draft")
        }
    }
}

// MARK: Ported vitest cases (test/unit/ai.test.ts)

@Suite struct AIVitestPortTests {
    // M6 structured AI helpers

    @Test func buildsAnAstAwareRewritePromptAndParsesExactlyThreeDistinctVariants() {
        let prompt = buildRewritePrompt(
            RewritePromptInput(selection: "Je pars.", elementKind: "dialogue", speaker: "ALICE", tone: .dramatic, customStyle: ""))
        #expect(prompt.contains("Fountain kind of the selection: dialogue"))
        #expect(prompt.contains("Speaking character: ALICE"))
        #expect(prompt.contains("More dramatic"))
        #expect(!prompt.contains("<scene>"))
        #expect(!prompt.contains("INT. CUISINE"))
        // The old behaviour truncated four variants to three; the contract rejects extras.
        #expect(parseRewriteVariants("```json\n{\"variants\":[\"A\",\"B\",\"C\",\"D\"]}\n```") == [])
        #expect(parseRewriteVariants("```json\n{\"variants\":[\"A\",\"B\",\"C\"]}\n```") == ["A", "B", "C"])
    }

    @Test func validatesStructuredInconsistenciesAndIgnoresMalformedItems() {
        let items = parseInconsistencies(
            """
            {"items":[{"type":"chronology","severity":"major","description":"Le jour change sans transition.",
              "references":[{"sceneNumber":"12","heading":"EXT. RUE - JOUR","quote":"Le soleil se lève."}],
              "suggestion":"Ajouter une ellipse."},
             {"type":"invalid","severity":"major","description":"Non valide"}]}
            """, now: now)
        #expect(items.count == 1)
        #expect(items[0].type == .chronology && items[0].severity == .major && items[0].status == .open)
        #expect(items[0].id == "inconsistency-\(now)-0")
        #expect(items[0].references == [FindingReference(sceneNumber: "12", heading: "EXT. RUE - JOUR", quote: "Le soleil se lève.")])
    }

    @Test func chunksLongScriptsOnlyBetweenCompleteScenes() {
        let a = String(repeating: "A", count: 40), b = String(repeating: "B", count: 40), c = String(repeating: "C", count: 40)
        #expect(chunkScenes([a, b, c], maximumTokens: 20) == [a, b, c])
        #expect(chunkScenes([a, b, c]) == ["\(a)\n\n\(b)\n\n\(c)"])
        #expect(chunkScenes([]) == [])
    }

    @Test func buildsConciseSynonymAndCharacterNamePromptsAndBoundsSuggestions() {
        #expect(buildSynonymPrompt(word: "marche", sceneContext: "Elle marche vite.").contains("<word>\nmarche\n</word>"))
        #expect(buildCharacterNamesPrompt(currentName: "ALICE", existingNames: ["ALICE", "BOB"], sceneContext: "INT. BAR").contains("ALICE, BOB"))
        let many = (0..<20).map { "\"s\($0)\"" }.joined(separator: ",")
        #expect(parseShortSuggestions("{\"suggestions\":[\"avance\",\"progresse\",\"avance\",\(many)]}") == ["avance", "progresse", "s0", "s1", "s2", "s3", "s4", "s5", "s6", "s7"])
    }

    @Test func usesTheMilestoneTemperaturesAndAConservativeTokenEstimate() {
        #expect(modeTemperature(.factual) == 0.2)
        #expect(modeTemperature(.creative) == 0.7)
        #expect(approximateTokens("1234567") == 2)
        #expect(approximateTokens("") == 0)
    }

    // Character voice context

    private static let screenplay = parseScreenplay(
        """
        INT. LABO - NUIT

        ALICE
        Les serveurs tiennent.

        BOB
        Pas longtemps.

        EXT. RUE - JOUR

        ALICE
        (sèchement)
        On y va.

        Elle claque la portière.

        ALICE
        Maintenant.

        """)
    private static let scenes = screenplay.scenes.map(SceneView.init)

    @Test func gathersOneCharactersSpeechesEachTaggedWithItsScene() {
        let context = buildCharacterVoiceContext(scenes: Self.scenes, characterName: "ALICE")
        #expect(context.contains("[1 · INT. LABO - NUIT]\nALICE: Les serveurs tiennent."))
        #expect(context.contains("[2 · EXT. RUE - JOUR]\nALICE: On y va."))
        #expect(context.contains("[2 · EXT. RUE - JOUR]\nALICE: Maintenant."))
        #expect(!context.contains("Pas longtemps."))
        #expect(!context.contains("portière"))
    }

    @Test func tagsEachSpeechWithTheSceneNumberTheModelMustQuoteBack() {
        for chunk in buildCharacterVoiceContext(scenes: Self.scenes, characterName: "ALICE").components(separatedBy: "\n\n") {
            #expect(chunk.hasPrefix("[1 · ") || chunk.hasPrefix("[2 · "), "\(chunk)")
        }
    }

    @Test func keepsParentheticalsWhichArePartOfHowACharacterSounds() {
        #expect(buildCharacterVoiceContext(scenes: Self.scenes, characterName: "ALICE").contains("(sèchement)"))
    }

    @Test func attributesEverySpeechOfASceneNotOnlyTheFirst() {
        let chunks = buildCharacterVoiceContext(scenes: Self.scenes, characterName: "ALICE").components(separatedBy: "\n\n")
        #expect(chunks.last == "[2 · EXT. RUE - JOUR]\nALICE: Maintenant.")
    }

    @Test func returnsNothingForACharacterWhoNeverSpeaks() {
        #expect(buildCharacterVoiceContext(scenes: Self.scenes, characterName: "CHLOÉ") == "")
    }

    @Test func acceptsVoiceFindingsWhoseTypeTheParserMustRecognise() {
        let items = parseInconsistencies(
            "{\"items\":[{\"type\":\"voice\",\"severity\":\"minor\",\"description\":\"Registre trop soutenu.\",\"references\":[{\"sceneNumber\":\"2\",\"heading\":\"EXT. RUE - JOUR\",\"quote\":\"On y va.\"}]}]}",
            now: now)
        #expect(items.count == 1 && items[0].type == .voice)
    }

    @Test func asksForAnEmptyListRatherThanPressingTheModelToFindSomething() {
        #expect(buildVoiceConsistencyPrompt(characterName: "ALICE", context: "x").contains("{\"items\":[]}"))
        #expect(voiceConsistencySystemPrompt(.en).contains("legitimately"))
    }

    // Bible drafting

    private let fields = ["role", "wants", "fears"]

    @Test func keepsOnlyTheFieldsThatWereAskedFor() {
        let drafted = parseBibleDraft("{\"fields\":{\"role\":\"Chef de projet.\",\"invented\":\"n’importe quoi\",\"wants\":\"Finir à temps.\"}}", allowed: fields)
        #expect(drafted.count == 2 && drafted["role"] == "Chef de projet." && drafted["wants"] == "Finir à temps.")
        #expect(drafted["invented"] == nil)
    }

    @Test func stripsAMarkdownFence() {
        #expect(parseBibleDraft("```json\n{\"fields\":{\"role\":\"Témoin.\"}}\n```", allowed: fields)["role"] == "Témoin.")
    }

    @Test func dropsEmptyAndWhitespaceOnlyValues() {
        let drafted = parseBibleDraft("{\"fields\":{\"role\":\"\",\"wants\":\"   \",\"fears\":\"La nuit.\"}}", allowed: fields)
        #expect(drafted.count == 1 && drafted["fears"] == "La nuit.")
    }

    @Test func returnsNothingOnAnythingUnusable() {
        for raw in ["not json", "{\"fields\":null}", "{\"fields\":[\"role\"]}", "{}"] {
            #expect(parseBibleDraft(raw, allowed: fields).isEmpty, "\(raw)")
        }
    }

    @Test func tellsTheModelThatABlankFieldIsAValidAnswer() {
        #expect(bibleSystemPrompt.contains("empty string"))
        #expect(bibleSystemPrompt.contains("not a failure"))
        #expect(bibleSystemPrompt.contains("invent"))
    }

    // Prompt language

    private static let reportPrompts: [@Sendable (PromptLocale) -> String] = [
        inconsistencySystemPrompt, voiceConsistencySystemPrompt, structuralRepetitionSystemPrompt,
    ]

    @Test func namesTheReadersLanguageInEveryReportPrompt() {
        for build in Self.reportPrompts {
            #expect(build(.en).contains("in English"))
            #expect(build(.fr).contains("in French"))
            #expect(!build(.fr).contains("in English"))
        }
    }

    @Test func keepsTheQuotesInTheScreenplaysOwnLanguage() {
        for build in Self.reportPrompts {
            #expect(build(.fr).contains("verbatim"))
            #expect(build(.fr).contains("never translated"))
        }
    }

    @Test func changesNothingButTheLanguageLineBetweenTwoLocales() {
        for build in Self.reportPrompts {
            func strip(_ locale: PromptLocale) -> String {
                build(locale).components(separatedBy: "\n").filter { !$0.hasPrefix("Write every description") }.joined(separator: "\n")
            }
            #expect(strip(.en) == strip(.fr))
        }
    }

    @Test func neverPinsALanguageOnWhatGoesBackIntoTheScreenplay() {
        for prompt in [rewriteSystemPrompt, synonymSystemPrompt, characterNamesSystemPrompt, bibleSystemPrompt] {
            #expect(!prompt.contains("in English"))
            #expect(!prompt.contains("in French"))
        }
        #expect(rewriteSystemPrompt.contains("language of the excerpt"))
        #expect(synonymSystemPrompt.contains("language of the excerpt"))
        #expect(bibleSystemPrompt.contains("language of the screenplay"))
    }

    @Test func carriesTheRestraintThatKeepsEachAnalysisQuiet() {
        let voice = voiceConsistencySystemPrompt(.en)
        #expect(voice.contains("not a straitjacket") && voice.contains("no situation would justify") && voice.contains("rather than speculate"))
        let repetition = structuralRepetitionSystemPrompt(.en)
        #expect(repetition.contains("deliberate return is not a repetition") && repetition.contains("treading water") && repetition.contains("you abstain"))
        #expect(inconsistencySystemPrompt(.en).contains("backed by the passages"))
    }

    @Test func holdsNoFrenchLeftOverFromTheTranslation() {
        let accented = Set("àâçèéêëîïôûùœÀÂÇÈÉÊËÎÏÔÛÙŒ")
        let prompts = [
            rewriteSystemPrompt, synonymSystemPrompt, characterNamesSystemPrompt, bibleSystemPrompt,
            inconsistencySystemPrompt(.fr), voiceConsistencySystemPrompt(.fr), structuralRepetitionSystemPrompt(.fr),
            buildVoiceConsistencyPrompt(characterName: "ALICE", context: "x"), buildSynonymPrompt(word: "mot", sceneContext: "scene"),
            buildCharacterNamesPrompt(currentName: "ALICE", existingNames: [], sceneContext: "INT. BAR"),
        ]
        for prompt in prompts {
            #expect(!prompt.contains { accented.contains($0) }, "\(prompt.prefix(40))")
            for word in ["Tu", "Réponds", "Retourne", "Propose", "scénario", "réplique"] { #expect(!prompt.contains(word)) }
        }
    }

    // Rewrite selection contract

    private let selection = "Un ciel immense, cuivré, figé dans un crépuscule éternel. Une lueur persiste, telle une braise sous les cendres."

    private func payload(_ variants: [String]) -> String {
        let items = variants.map { "\"\($0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n"))\"" }
        return "{\"variants\":[\(items.joined(separator: ","))]}"
    }

    @Test func acceptsThreeValidPlainRewritesOfTheSelectedProse() {
        let variants = [
            "Le ciel cuivré s’étend à perte de vue, suspendu dans un crépuscule immobile.",
            "Un firmament immense, teinté de cuivre, reste figé dans un soir sans fin.",
            "Le ciel occupe tout l’horizon, cuivré, comme une braise sous la cendre du jour.",
        ]
        #expect(acceptRewriteVariants(payload(variants), selection: selection) == .accepted(variants))
    }

    @Test func rejectsASceneHeadingEscapeForOrdinaryActionProse() {
        let raw = payload(["EXT. MÉTROPOLE MORTE - JOUR\n\nLe ciel occupe tout le cadre.", "Un ciel cuivré s’étend.", "Une lueur persiste sous les cendres."])
        #expect(parseRewriteVariants(raw) == ["EXT. MÉTROPOLE MORTE - JOUR\n\nLe ciel occupe tout le cadre.", "Un ciel cuivré s’étend.", "Une lueur persiste sous les cendres."])
        #expect(acceptRewriteVariants(raw, selection: selection) == .rejected(.scope))
    }

    @Test func rejectsStructuralEscapesSuchAsCharacterCues() {
        let raw = payload(["NARRATEUR\nLe ciel cuivré s’étend.", "Un firmament immense reste figé.", "Une lueur persiste sous les cendres."])
        #expect(acceptRewriteVariants(raw, selection: selection) == .rejected(.scope))
    }

    @Test func rejectsTransitionLinesTheIsolatedParseMayNotClassify() {
        #expect(acceptRewriteVariants(payload(["CUT TO:", "Un firmament immense reste figé.", "Une lueur persiste."]), selection: selection) == .rejected(.scope))
        #expect(acceptRewriteVariants(payload(["CUT TO:\n\nLe ciel occupe tout le cadre.", "Un firmament immense reste figé.", "Une lueur persiste."]), selection: selection) == .rejected(.scope))
    }

    @Test func acceptsCinematicVisualProseWithoutScreenplayStructure() {
        let variants = [
            "La lumière glisse sur les ruines sous un ciel cuivré.",
            "Une braise de crépuscule couve au-dessus de la métropole morte.",
            "Le firmament, immense et figé, tient le soir comme une cendre chaude.",
        ]
        #expect(acceptRewriteVariants(payload(variants), selection: selection) == .accepted(variants))
    }

    @Test func rejectsEmphasisThatTheSelectionDidNotUse() {
        let raw = payload(["Un ciel immense, **cuivré**, figé dans un crépuscule éternel.", "Un firmament immense reste figé.", "Une lueur persiste sous les cendres."])
        #expect(acceptRewriteVariants(raw, selection: selection) == .rejected(.formatting))
    }

    @Test func preservesEmphasisWhenTheSelectionAlreadyUsesIt() {
        let variants = ["Un firmament **cuivré** demeure.", "Le ciel **cuivré** reste immense.", "Une voûte **cuivrée** s’immobilise."]
        #expect(acceptRewriteVariants(payload(variants), selection: "Un ciel **cuivré** s’étend.") == .accepted(variants))
    }

    @Test func rejectsCameraDirectionStructureAbsentFromTheSelection() {
        let raw = payload(["CAMÉRA PLONGE sur un ciel cuivré.", "Un firmament immense reste figé.", "Une lueur persiste sous les cendres."])
        #expect(acceptRewriteVariants(raw, selection: selection) == .rejected(.camera))
    }

    @Test func rejectsTooFewTooManyEmptyAndDuplicateVariants() {
        #expect(parseRewriteVariants(payload(["A", "B"])) == [])
        #expect(parseRewriteVariants(payload(["A", "B", "C", "D"])) == [])
        #expect(parseRewriteVariants(payload(["A", "B", "   "])) == [])
        #expect(parseRewriteVariants(payload(["A", "A", "B"])) == [])
    }

    @Test func rejectsCommentaryWrappersInsteadOfExtractingEmbeddedJSON() {
        let wrapped = "Voici trois propositions :\n" + payload(["Le ciel cuivré s’étend.", "Un firmament immense reste figé.", "Une lueur persiste sous les cendres."])
        #expect(parseRewriteVariants(wrapped) == [])
        #expect(acceptRewriteVariants(wrapped, selection: selection) == .rejected(.shape))
    }

    @Test func keepsFrenchAccentsAndPunctuationThroughAValidPayload() {
        let variants = ["L'horizon s'embrase, cuivré, figé.", "Une lueur d’ambre persiste sous les cendres.", "Le crépuscule étreint la métropole."]
        #expect(acceptRewriteVariants(payload(variants), selection: selection) == .accepted(variants))
    }

    @Test func forbidsInventingStructureInTheRewriteSystemPrompt() {
        for needle in ["selected text only", "scene headings", "camera directions", "evocative prose"] { #expect(rewriteSystemPrompt.contains(needle)) }
    }

    @Test func omitsSurroundingSceneContextFromTheRewriteUserPrompt() {
        let prompt = buildRewritePrompt(RewritePromptInput(selection: selection, elementKind: "action", speaker: nil, tone: .cinematic, customStyle: ""))
        #expect(prompt.contains("<selection>") && prompt.contains(selection) && !prompt.contains("<scene>"))
        #expect(prompt.contains("without camera directions"))
    }

    // Synonym and character-name contracts

    @Test func boundsSynonymSuggestionsAndRejectsNonJSONCommentary() {
        #expect(parseShortSuggestions("Voici des synonymes : marche, avance") == [])
        #expect(parseShortSuggestions("{\"suggestions\":[\"marche\",\"avance\",\"marche\"]}") == ["marche", "avance"])
    }

    @Test func rejectsCharacterNameCommentaryThatWouldBeInsertedAsACue() {
        #expect(parseCharacterNameSuggestions("{\"suggestions\":[\"Je suggère : CORIN\",\"CORIN\",\"EVELYN STONE\",\"Maybe Nora?\"]}") == ["CORIN", "EVELYN STONE"])
    }

    @Test func acceptsOrdinaryMultiWordNames() {
        #expect(parseCharacterNameSuggestions("{\"suggestions\":[\"EVELYN STONE\",\"MAYA VALE\",\"NORA BLAKE\"]}") == ["EVELYN STONE", "MAYA VALE", "NORA BLAKE"])
    }

    // Specifics of this port

    @Test func customStyleFallsBackToTheNeutralInstruction() {
        let prompt = buildRewritePrompt(RewritePromptInput(selection: "x", elementKind: "action", speaker: nil, tone: .custom, customStyle: "  \u{A0} "))
        #expect(prompt.contains("Requested style: Neutral, natural, faithful to the text."))
        let custom = buildRewritePrompt(RewritePromptInput(selection: "x", elementKind: "action", speaker: nil, tone: .custom, customStyle: "  Sec  "))
        #expect(custom.contains("Requested style: Sec\n"))
    }

    @Test func aSpeakerLineAppearsForDialogueEvenWithoutASpeaker() {
        let none = buildRewritePrompt(RewritePromptInput(selection: "x", elementKind: "dialogue", speaker: nil, tone: .neutral, customStyle: ""))
        #expect(none.contains("Speaking character: none\n"))
        let empty = buildRewritePrompt(RewritePromptInput(selection: "x", elementKind: "dialogue", speaker: "", tone: .neutral, customStyle: ""))
        #expect(empty.contains("Speaking character: \n"))
        let action = buildRewritePrompt(RewritePromptInput(selection: "x", elementKind: "action", speaker: nil, tone: .neutral, customStyle: ""))
        #expect(!action.contains("Speaking character"))
    }

    @Test func aFenceNeedsNoLanguageAndIsCaseInsensitive() {
        for raw in ["```\n{\"suggestions\":[\"a\"]}\n```", "```JSON\n{\"suggestions\":[\"a\"]}```", "  ```Json  {\"suggestions\":[\"a\"]}  ```  "] {
            #expect(parseShortSuggestions(raw) == ["a"], "\(raw)")
        }
        #expect(parseShortSuggestions("```jsonx\n{\"suggestions\":[\"a\"]}\n```") == [])
    }
}
