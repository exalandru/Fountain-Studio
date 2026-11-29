# Architecture (native port)

Status: Step 0 scaffold. Targets exist, domain logic does not yet. Decisions: `docs/adr/0002-native-port.md`.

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

Tests: `FountainCoreTests` (golden presence today, parity tests from Step 1), `FountainAppModelTests`
(localization key sets, I9).

## Localization

String Catalog `Sources/FountainAppModel/Resources/Localizable.xcstrings` (EN + FR). `swift build`
compiles it into `en.lproj` / `fr.lproj` `Localizable.strings` inside the target's resource bundle
(checked in Step 0). `LocalizationTests` diffs the compiled key sets: a key missing in one language fails.

## Oracle

The frozen TypeScript domain (`src/shared`) is the reference, never a source to translate blindly.

    npx tsx scripts/oracle/dump.ts     # from the repository root

writes `native/Tests/Fixtures/*.fountain` (oracle set) and `native/Tests/Golden/<fixture>.<module>.json`.
Swift tests consume them through SwiftPM resources (`Bundle.module`). Goldens are never edited by hand
(see `Tests/Golden/README.md`). A missing golden fails the test.

## Companion folder (D12)

One folder beside the script, `<script name>.fountainstudio`, replaces the Electron companions:

    The Last Signal.fountain            plain Fountain, the only authority for script content
    The Last Signal.fountainstudio/
      project.json    format version, scene colours, synopsis overrides, revision state, view state
      bible.json      entries; images referenced by file name
      bible/          portraits (HEIC or PNG, size-capped)
      versions/       one plain .fountain per version + index.json
      backups/        rotated copies of the last saves

Created lazily. A newer major `format` is refused (read-only), unknown fields of the current version
are preserved. The folder is not declared as a package: Finder shows a normal folder.
Electron companions are imported once, one way, by an isolated module.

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
