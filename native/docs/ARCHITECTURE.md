# Architecture (native port)

Status: Steps 1, 2a and 2b done (FountainCore: lexer, parser, inline, incremental re-lex; pagination, stats, diff, repetition, revision, corkboard; companion-folder models, Electron import mapping, assistant prompts and parsers). Other targets are still empty. Decisions: `docs/adr/0002-native-port.md`.

## Targets

SwiftPM, Swift 6 language mode, macOS 15, zero external dependencies, no Xcode project.

| Target | Kind | Owns | Depends on |
|---|---|---|---|
| `FountainCore` | library | Lexer, parser, inline, pagination, stats, diff, repetition, revision, corkboard operations, Codable models of the companion folder, AI prompts and response parsers. Foundation only. | none |
| `FountainStore` | library | Atomic writes, backup rotation, companion folder, versions directory, Save As copy, file presenters. | Core |
| `FountainAI` | library | Provider adapters on URLSession, streaming, Keychain. | Core |
| `FountainPDF` | library | CoreGraphics / CoreText renderer fed by Core's pagination. | Core |
| `FountainEditor` | library | TextKit 2 text view, styling, page geometry, margin drawing, line bar model. | Core, AppKit |
| `FountainAppModel` | library | GUI logic without SwiftUI (palette ranking, inspector selection, view state). Also owns the UI string catalog. | Core |
| `FountainStudio` | executable | SwiftUI shell, `NSDocument`, windows, sheets, settings, theme, bundled fonts. Product `FountainStudioApp` (the name `fountain` is reserved for a future CLI). | all |

Dependency direction: `FountainStudio` -> everything; `Store`, `AI`, `PDF`, `Editor`, `AppModel` -> `Core`;
`Core` -> nothing. Libraries never depend on each other except through Core.

Tests: `FountainCoreTests` (golden presence, golden parity, ported vitest cases, incremental re-lex witness, I2 round-trip, recorded timings), `FountainAppModelTests`
(localization key sets, I9).

## Localization

String Catalog `Sources/FountainAppModel/Resources/Localizable.xcstrings` (EN + FR). `swift build`
compiles it into `en.lproj` / `fr.lproj` `Localizable.strings` inside the target's resource bundle
(checked in Step 0). `LocalizationTests` diffs the compiled key sets: a key missing in one language fails.

## Oracle

The frozen TypeScript domain (`src/shared`) is the reference, never a source to translate blindly.

    npx tsx scripts/oracle/dump.ts     # from the repository root

writes `native/Tests/Fixtures/*.fountain` (oracle set) and `native/Tests/Golden/<fixture>.<module>.json`
(modules: `lexer`, `parse`, `inline`, `pagination`, `stats`, `diff`, `repetition`, `revision`, `corkboard`, `ai`;
the Step 2a modules and `ai` are written without indentation, they are large). Step 2b also writes
`native/Tests/Fixtures/electron/{appdata,bible,snapshots}/*.json` (old-format files, valid and damaged),
`native/Tests/Fixtures/ai/*.txt` (recorded provider answers) and their goldens
(`electron-<kind>-<name>.sanitized.json`, `electron-snapshot-names.names.json`,
`ai-response-<name>.parsers.json`, `ai-constants.static.json`, `ai-contract.cases.json`); the code is in
`scripts/oracle/{electron,ai}.ts`.
Swift tests consume them through SwiftPM resources (`Bundle.module`). Goldens are never edited by hand
(see `Tests/Golden/README.md`). A missing golden fails the test.

## Companion folder (D12)

One folder beside the script, `<script name>.fountainstudio`, replaces the Electron companions:

    The Last Signal.fountain            plain Fountain, the only authority for script content
    The Last Signal.fountainstudio/
      project.json    format version, revision state, view state, assistant memory
      bible.json      entries; images referenced by file name
      bible/          portraits (PNG, HEIC, or WebP imported from Electron; size-capped)
      versions/       one plain .fountain per version + index.json
      backups/        rotated copies of the last saves

The exact schema, limits and the Electron inventory are in `FORMAT.md`. Created lazily. A newer major `format` is refused (read-only), unknown fields of the current version
are preserved. The folder is not declared as a package: Finder shows a normal folder.
Electron companions are imported once, one way, by an isolated module.

## FountainCore (Step 1)

Ports of `src/shared/fountain/*` (frozen TS), proven against the goldens (I1) and the vitest cases.

| File | TS origin | Public API |
|---|---|---|
| `Mask.swift` | `mask.ts` | `maskAnnotations(_:)` (boneyard and notes become spaces, same UTF-16 length) |
| `Lexer.swift` | `lexer.ts` | `lexDocument(masked:)`, `splitLines`, `splitCharacter`, `isUpperCase`, `LexedLine`, `LineKind` |
| `Inline.swift` | `inline.ts` | `parseInline`, `inlineMarkerRanges`, `stripEmphasis` |
| `Parse.swift` | `parse.ts` | `parseScreenplay(_:)` (text or `LexDocument`): `Screenplay` with elements, scenes, sections, characters, locations, diagnostics; `parseHeading`, `classifyTimeOfDay`, `countWords`, `tokenizeWords` |
| `Text.swift` | `text/index.ts` | `foldDiacritics`, `foldedIncludes`, `foldedEquals` |
| `IncrementalLexer.swift` | new | `LexDocument`, `TextEdit`, `RelexResult` |
| `Source.swift` | oracle decoding | `decodeFountainText` (UTF-8, BOM kept as U+FEFF, never `String(contentsOf:)`) |
| `JSSemantics.swift` | n/a | JS `trim`/`\s`/`\b`/`toUpperCase` semantics on UTF-16 units, `OrderedMap` (JS Map), `exactlyEqual` |

Rules the code follows (do not break them in later steps):

- Offsets are UTF-16 code units (JS string indices, `NSString` locations). The lexer works on `[UInt16]`.
- `String ==` is canonical equivalence ("\u{E9}" == "e\u{301}"). Domain code compares code units
  (`exactlyEqual`, unit arrays) and keys maps by exact bytes (`OrderedMap`). Tests do the same.
- Text is never normalised; a BOM stays U+FEFF; CRLF and lone CR are kept (I2).
- TS behaviour is replicated, quirks included; Unicode predicates follow the Swift runtime's Unicode
  data (newer than Node's ICU for a few thousand rare scalars, see the step 1 report).

### Incremental re-lex contract

`LexDocument` holds the lexer result (source units, masked units, annotations, lines) plus the per-line
lexer state. `mutating func apply(_ edit: TextEdit) -> RelexResult` replaces a UTF-16 range
(scalar boundaries) and updates the result so that it EQUALS `LexDocument(text: newText)` in every field.

- Masking restarts one unit before the edit (or at the start of the annotation containing it) and stops
  at the first position after the edit where the previous scan was outside an annotation too; old
  annotations after that point are reused, shifted.
- Lexing restarts one line before the first changed line and stops at the first later line whose inputs
  (state before it, emptiness of the previous line) equal the previous version's.
- `RelexResult.changedLines` (new indices): lines before it are unchanged; lines at or after its upper
  bound are the previous line `index - lineDelta`, identically lexed, with `from`/`to` shifted by
  `offsetDelta` and `line` by `lineDelta`. `stats.linesClassified` is the work counter.
- Cost: classification is local (2 lines for a character typed in an action line); the array splices
  and offset shifts are O(lines) integer work. Edits that change masking (`/*`, `[[`) re-lex as far as
  the masking really changes, up to the end of the document.
- `apply(_:newText:)` verifies a caller-supplied text and returns nil without mutating on mismatch.
- The parser is not incremental: `parseScreenplay(document)` derives the AST from a lexed document.

## FountainCore derived models (Step 2a)

Ports of `src/shared/{pagination,stats,diff,repetition,revision,corkboard}`: the vitest cases are ported as
Swift Testing suites and every module has golden parity (I1) on 18 fixtures.

| File | TS origin | Public API |
|---|---|---|
| `Pagination.swift` | `pagination/index.ts` | `paginateScreenplay(_:options:)` and `paginateScreenplay(elements:scenes:options:)`: they take an already parsed document, nothing is re-lexed or re-parsed. `PageFormat` (`letter` 54 lines, `a4` 58), `PaginationOptions` (sections, synopses, notes, `lockedPageStarts`), `PaginationResult` (pages with `number` / `lockIndex`, `scenePages`); `paginatePreview`, `estimateElementLines`, `wrapElement` |
| `Stats.swift` | `stats/index.ts` | `calculateStatistics(_:format:minutesPerPage:)` or `calculateStatistics(_:pagination:minutesPerPage:)` (reuses a pagination the editor already holds), `statisticsToCsv`, `statisticsToJson` |
| `Diff.swift` | `diff/index.ts` | `diffLines`, `collapseToHunks`, `diffScenes(before:after:)`; lines are interned by exact code units before the LCS |
| `Repetition.swift` | `repetition/index.ts` | `findRepeatedPhrases(_:options:)`, `buildSceneDigest`, `SceneView` |
| `Revision.swift` | `revision/index.ts` | `RevisionColour` (`paper`, `next`), `revisedLines`, `alignLines`, `revisedElements`, `sceneNumbering`, `planSceneNumbering` (returns `[TextEdit]`), `pageLabel` |
| `Corkboard.swift` | `corkboard/index.ts` | `sceneBlocks`, `planSceneMove` returning a `SceneMovePlan`, `gapToTargetIndex`, `planSynopsisEdit` returning a `TextEdit?` |
| `Edits.swift` | `apply()` of the TS tests | `[TextEdit].applied(to:)`: reference application of a batch in original coordinates (nil on overlap or out of bounds) |
| `JSValues.swift` | n/a | `jsNumberString`, `jsParseNumber`, `jsRound`, `jsLocaleCompare`, `stableSorted`, `JSONOut` (`JSON.stringify` key order and number format) |

### Corkboard contract (I4)

A reorder is never a stored scene order. `planSceneMove` returns a `SceneMovePlan`: `changes` is a list of
`TextEdit` (UTF-16 ranges in the ORIGINAL `.fountain` text, ascending, non-overlapping: one removal and one
insertion) and `caret` is where the moved heading starts afterwards. The caller applies the whole batch in one
transaction (one undo step). `planSceneNumbering` and `planSynopsisEdit` follow the same rule.
Witness: `DerivedParityTests.corkboardMatchesGolden` applies the Swift edits to the fixture and compares the
text with the TS output, code unit for code unit, for every golden move and synopsis edit.
`LexDocument.apply` takes one edit at a time, so a batch has to be applied from the last edit to the first
(or with `applied(to:)` on a plain string).

Pagination timings (120 pages, parsed document) are recorded by `PerformanceRecordTests` (`PERF pagination` lines).

## FountainCore companion models and assistant (Step 2b)

Pure code, no file access (FountainStore, Step 4, reads and writes the files).

| File | TS origin | Public API |
|---|---|---|
| `JSON.swift` | n/a | `JSONValue` (a `JSON.parse` value: ordered keys, last duplicate wins, strict grammar, depth <= 128), `encoded()` (sorted keys, 2 spaces, trailing newline); `Codable` |
| `CompanionSupport.swift` | n/a | `CompanionError` (`unreadable`, `invalidFormat`, `newerFormat(Int)`, `invalidSchema`), `companionFormatVersion`, `isCompanionId`; internal `Rec`, `jsEntries` (JS property order) |
| `ProjectFile.swift` | `appdata/index.ts` | `ProjectFile(decoding:)`, `encoded()`: `view`, `revision`, `assistant`; `Finding`, `FindingsState` |
| `BibleFile.swift` | `bible/index.ts` | `BibleFile(decoding:)`, `canonicallyOrdered()`, `BibleEntry`, `sanitizeBibleName/Field`, `isBibleImageName` |
| `VersionsIndex.swift` | `snapshots/index.ts` | `VersionsIndex(decoding:)`, `VersionEntry`, `VersionNaming` (slug, stamp, file name, `parse(fileName:)`, time zone explicit) |
| `ElectronImport.swift` | `main/files/*` | `ElectronAppData.parse`, `ElectronBible.parse`, `ElectronSnapshotIndex.interpret` (the old sanitizers), `ElectronImport.run(_:)` -> `ElectronImportResult` (new models, `ImportFileCopy` plan, `ImportReport`) |
| `AI.swift` | `ai/index.ts`, `ai/rewrite-contract.ts` | prompt constants and builders, `parseRewriteVariants`, `acceptRewriteVariants`, `parseShortSuggestions`, `parseCharacterNameSuggestions`, `parseInconsistencies(_:now:)`, `parseBibleDraft`, `chunkScenes`, `buildCharacterVoiceContext`, the rewrite contract |

Rules: a decode throws only for what makes the file unusable as a whole (`CompanionError`); inside, every
value is sanitised like the TypeScript did. Unknown fields are kept where `FORMAT.md` says. The importer reads
the OLD files with the old rules (dropping unknown fields, which it reports) and is meant to be deleted
once the owner's scripts are migrated. `Date.now()` (ids of findings) and the time zone (version file names)
are parameters, never read from the clock.

Not ported: `sanitizeAiConfig`, request limits and endpoint origin checks of `ai/` (provider configuration,
Step 9), snapshot catalog diagnosis and repair over a directory (Step 8; the rule is in `FORMAT.md`, the
pure naming pieces are here), bible facts / reconciliation / grouping (Step 7).

## Build

Run from `native/`:

    swift build            # debug build
    swift test             # all suites (alias: make test)
    make app               # dist/Fountain Studio.app, release, ad-hoc signed
    make run               # build and open
    make install           # copies into /Applications, REPLACING an installed app
    make dmg               # TODO (Step 10)
    make clean
    scripts/make-icon.sh   # regenerates assets/AppIcon.icns from ../build/icon.png

`make app` copies the SwiftPM resource bundles (`FountainStudio_*.bundle`) into `Contents/Resources`,
where `Bundle.module` looks for them.
