# Fountain compatibility and performance evidence

This document records what Fountain Studio **claims** publicly and what automated tests currently
**prove**. It is not a Fountain specification and not a guarantee of identical pagination or PDF
output versus Highland, Final Draft, or other tools.

Reference syntax overview (external, not copied into this repository):
[fountain.io/syntax](https://fountain.io/syntax/).

## Public claims (README)

| Claim | Classification | Evidence |
| --- | --- | --- |
| Broad Fountain syntax support for standard screenplay workflows | **PARTIAL → defended by tests** | Lexer / parser / inline / pagination / PDF tests, golden parity suite, project corpus `Tests/Fixtures/complet.fountain` |
| Plain-text `.fountain` files with companion files beside them | **PROVEN** | `FountainStoreTests` (companion store, atomic writes, backups, Electron migration), `FountainStudioTests/Document*Tests` |
| Same parsing and pagination as the former Electron build | **PROVEN on the fixture set** | `GoldenParityTests`, `DerivedParityTests` (below) |
| “Fully compatible with the Fountain format” (historical) | **INCORRECT as absolute claim** | Not claimed; no external conformance corpus or cross-app differential oracle in-tree |
| Pixel / pagination identity with third-party Fountain apps | **UNPROVEN** | Not claimed; the tests cover Fountain Studio’s own pagination engine |

## Golden parity

The Swift domain (`Sources/FountainCore`) is a port of the TypeScript domain of the Electron build (tag
`electron-final`). The TypeScript outputs are recorded as goldens (`Tests/Golden`, never edited by hand) for
lexer, parse, inline, pagination, stats, diff, repetition, revision, corkboard, the assistant prompts and
parsers, and the autocomplete source (8 678 caret positions); the Swift tests require equality on every
fixture of `Tests/Fixtures`. Known, documented differences: `docs/PARITY-QUIRKS.md`.

## Syntax coverage matrix

Layers (Swift test files):

- **Lexer** — line kinds (`FountainCoreTests/LexerTests.swift`, `IncrementalLexTests.swift`)
- **Parser** — AST / indexes / offsets (`ParseTests.swift`, `RoundTripTests.swift`, corpus)
- **Inline** — emphasis (`InlineTests.swift`)
- **Editor** — styling, pages, notes (`FountainEditorTests/*`)
- **Pagination / PDF** — Studio’s engine (`PaginationTests.swift`, `FountainPDFTests/*`)

Every row is also covered by the golden parity suite wherever a fixture contains the construct.

| Construct | Lexer | Parser | Editor | PDF | Primary tests |
| --- | --- | --- | --- | --- | --- |
| Scene headings | yes | yes | yes | yes | lexer, parse, pdf |
| Forced scene heading (`.`) | yes | yes | yes | yes | lexer, corpus, pdf |
| Action | yes | yes | yes | yes | lexer, parse, pdf |
| Forced action (`!`) | yes | yes | — | yes | lexer, corpus |
| Character / dialogue | yes | yes | yes | yes | lexer, parse, pdf |
| Forced character (`@`) | yes | yes | — | — | lexer |
| Parentheticals | yes | yes | yes | yes | lexer, pagination, pdf |
| Dual dialogue (`^`) | yes | yes | — | yes | lexer, `dual-dialogue` fixture, pdf |
| Lyrics (`~`) | yes | yes | — | yes | lexer, pdf |
| Transitions (`TO:` / `>`) | yes | yes | — | yes | lexer, corpus |
| Centered text | yes | yes | — | yes | lexer, pdf |
| Sections / synopsis | yes | yes | yes | never printed | lexer, parse, corkboard |
| Title page | yes | yes | yes | yes | lexer, parse, `title-*` fixtures |
| Notes `[[ ]]` | — | yes | yes (margin) | optional | parse, `MarginNotesTests` |
| Boneyard `/* */` | — | yes | yes | never printed | parse, `boneyard-nested` fixture |
| Emphasis `* _` | — | inline | yes | yes | inline, `InlineFormatTests`, pdf |
| Escaped emphasis | — | inline | — | — | inline |
| Page breaks `===` | yes | yes | — | yes | lexer, pagination |
| Unicode / accents (NFC, NFD) | yes | yes | yes | — | `nfd`, `astral` fixtures, `CellWidthTests` |
| CRLF / LF offsets, BOM | yes | yes | — | — | `crlf`, `bom` fixtures |

“—” means no dedicated witness at that layer (the construct may still round-trip as text).

## What is deliberately not proven

- Full external Fountain conformance suite from fountain.io samples (licence / packaging not vendored here).
- Differential equality against another Fountain parser as absolute oracle.
- Production MORE/CONTINUED behaviour (Fountain itself excludes many production features; Studio’s revision system is separate).
- Typing latency as a hard public SLA (see performance section).

## Project corpus

`Tests/Fixtures/complet.fountain` is an **in-house** French screenplay fixture (project-authored).
It exercises dual dialogue, lyrics, notes, boneyard, forced heading/action, transitions,
centered text, page break, sections/synopses, and accented capitals. Provenance:
authored for Fountain Studio tests — not copied from a third-party corpus.
`Tests/Fixtures/generated-120pages.fountain` is a synthetic 120-page script used for timings.

## Performance evidence

| Measurement | What it covers | What it does **not** cover | Location |
| --- | --- | --- | --- |
| Parse and analysis of the 120-page script | Core CPU | Editor layout, paint | `FountainCoreTests/PerformanceRecordTests.swift` |
| Editor bench (`make editor-bench`) | Keystroke, far jump, scrolling in the TextKit 2 editor | Device-independent SLA | `Sources/FountainEditor/EditorBench.swift` |
| Shell bench (`scripts/shell-bench.sh`) | Keystroke in the full app window | CI-comparable absolute ms | `docs/ARCHITECTURE.md` (I5) |

Results are environment-dependent and recorded, not asserted. Public wording avoids fixed
“always &lt; N ms” guarantees.
