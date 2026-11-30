# Fountain Studio (native)

The native macOS build of Fountain Studio: SwiftUI and AppKit over a TextKit 2 editor, SwiftPM only, no third-party
dependency. macOS 15 or later, Swift 6 (strict concurrency).

The screenplay stays a plain `.fountain` file. Everything the app adds (layout, versions, bible, revision state) lives in
companion files beside it.

## Build

Run from `native/`:

    make app             # dist/Fountain Studio.app: release build, ad-hoc signed
    make run             # build and open
    make dmg             # app + dist-dmg/Fountain-Studio-<version>.dmg (ad-hoc signed, not notarized)
    make test            # all test suites, through scripts/swift-test-guarded.sh
    make editor-bench    # release timings of the editor on a file (I5)
    make clean

`DIST=<dir>` builds somewhere else (`make app DIST=build/mine`, `make dmg DIST=build/mine`): use it when a copy of the app is
running from `dist/`, which `make app` would replace.

`make install` copies the app into `/Applications` and replaces an installed one.

### Tests

Always through `make test` or `scripts/swift-test-guarded.sh [swift test args]`, never `swift test` directly: the guard
kills the test run and its helper processes on a timeout (10 min) or a memory ceiling (8 GB). A bare `swift test` that
runs away leaves orphan helpers behind.

### Disk image

`scripts/make-dmg.sh` makes a dressed image (app on the left, Applications on the right, volume icon). Finder draws the window,
so it needs a desktop session; headless it still writes a valid, plain image and says so. The image and the app inside it are
ad-hoc signed, not notarized: on another Mac, open the app with right-click > Open the first time.
`assets/dmg/background*.png` are committed; `make dmg-background` redraws them (needs `uv`).

## Settings

⌘, opens Settings: General (interface language, spelling, autosave, backups kept, minutes per page), Editor (paper, typewriter
scrolling, line bar, formatted mode, what to show) and Assistant (connection profiles). Every control stores at once.

- The interface language applies at the next launch.
- Spelling defaults to automatic: the language of the script is detected from its text. Sluglines, cues, transitions and the
  character and location names of the script are never underlined.
- The Assistant sends text only when you ask, to the endpoint of your own profile. No key and no model are bundled; the key is
  stored in the macOS Keychain.

## Layout

| Path | What |
|---|---|
| `Sources/FountainCore` | lexer, parser, pagination, statistics, diff, revisions (Foundation only) |
| `Sources/FountainStore` | atomic writes, backups, companion folder, versions |
| `Sources/FountainAI` | provider adapters, streaming, Keychain |
| `Sources/FountainPDF` | PDF export on CoreGraphics / CoreText |
| `Sources/FountainEditor` | TextKit 2 script view, page geometry, line bar |
| `Sources/FountainAppModel` | GUI logic without SwiftUI, the string catalog (EN, FR) |
| `Sources/FountainStudio` | the app: documents, windows, shell, settings |
| `Tests/` | one test target per library, `Fixtures/` and `Golden/` shared |
| `scripts/` | test guard, captures, benchmarks, DMG |
| `docs/` | `ARCHITECTURE.md`, `FORMAT.md`, `PARITY-QUIRKS.md` |

The frozen TypeScript domain at the repository root is the oracle for `Tests/Golden`; see `docs/ARCHITECTURE.md`.

## Contributing notes

- UI strings live only in `Sources/FountainAppModel/Resources/Localizable.xcstrings`, in English and French (no-break space
  before `: ; ! ?` and inside « »); `LocalizationTests` fails on a missing key, a swapped format specifier or a plain space there.
- Build with zero warnings.
- Visual contract: `.hermes/mockups/UI-DIRECTION.md` at the repository root.
