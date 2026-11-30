# Fountain Studio

The all-in-one application for screenwriting, native on macOS.

![Fountain Studio main window](img/app-main.jpg)

## What is Fountain Studio?

Fountain Studio is a screenwriting app built on the Fountain format. It carries a screenplay all the way from first draft to
production pages.

Your screenplay stays a plain-text `.fountain` file you can open in any editor. Everything the application adds (layout,
versions, the bible, revision state) lives in a companion folder beside it, so nothing is locked inside a proprietary document.

It is a native Mac app: SwiftUI and AppKit over a TextKit 2 editor, macOS 15 or later, no third-party dependency. It replaces
the earlier Electron version, whose projects open as they are (see [Coming from the Electron version](#coming-from-the-electron-version)).

## Features

- Broad Fountain syntax support for standard screenplay workflows (scene headings, dialogue, dual dialogue, notes, boneyards,
  title page and related constructs; see [docs/compatibility.md](docs/compatibility.md))
- Exact pages: the script is laid out on US Letter or A4 pages by the same paginator that produces the PDF
- Formatting from the selection bar or ⌘B / ⌘I / ⌘U; autocomplete of characters, locations and transitions
- Notes in the margin, focus mode, typewriter scrolling
- Navigation by scene, location and character; command palette
- Board, with drag-and-drop reordering, grouped by act, location or character
- Timeline view
- Narrative bible, with portraits
- Versions, with a scene-by-scene comparison
- Production revisions: locked scene and page numbers, revision marks, coloured pages
- PDF export and printing, statistics
- Settings (⌘,): interface language, spelling, autosave, backups, runtime estimate
- English and French interface; spelling follows the language of the script

![Board](img/app-board.jpg)

Automated tests cover parsing, pagination and analysis against the frozen reference implementation of the former Electron
build, and the editor on a 120-page script. Timings are recorded, not promised: no fixed typing SLA is published. Details:
[docs/compatibility.md](docs/compatibility.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Helpers and AI features

![Rewrite](img/app-rewrite.jpg)

Fountain Studio ships with AI features meant to help you write faster, not to write for you.

- Synonym search
- Reformulation, and questions about a passage
- Coherence analysis
- Character voice consistency
- Narrative repetition detection
- Character name suggestions and bible drafting

No key and no model are bundled: you point the application at your own provider: OpenAI, Anthropic, Google, Mistral, a local
Ollama, or any OpenAI-compatible endpoint, including a server on your own machine. Your key is stored in the macOS Keychain;
when the Keychain refuses it, the key is held for the session only rather than written to disk in the clear.

Nothing else reaches the network. There is no updater, no telemetry and no account: every feature other than these ones works
offline. A script is sent only when you ask for an analysis.

## Install

Open `Fountain-Studio-<version>.dmg` and drag the app onto Applications. The build is ad-hoc signed, not notarized: the first
time, open the app with right-click > Open.

## Coming from the Electron version

Open the `.fountain` file. The first time, the companion files the Electron version wrote (bible, snapshots, revision state) are
imported into the new companion folder (`<script>.fountainstudio`); the old files are left untouched. The last Electron source
is kept at the tag `electron-final`.

## Development

Requires macOS 15 or later and a Swift 6 toolchain (Xcode 16 or later). From the repository root:

```sh
make app          # dist/Fountain Studio.app: release build, ad-hoc signed
make run          # build and open
make dmg          # app + dist-dmg/Fountain-Studio-<version>.dmg
make test         # all test suites, through scripts/swift-test-guarded.sh
make editor-bench # release timings of the editor on a file
make clean
```

`DIST=<dir>` builds somewhere else (`make app DIST=build/mine`): use it while a copy of the app runs from `dist/`, which
`make app` would replace. `make install` copies the app into `/Applications`, replacing an installed one.

Run the tests through `make test` or `scripts/swift-test-guarded.sh [swift test arguments]`, never a bare `swift test`: the
guard stops the run and its helper processes on a timeout or a memory ceiling.

| Path | What |
|---|---|
| `Sources/FountainCore` | lexer, parser, pagination, statistics, diff, revisions (Foundation only) |
| `Sources/FountainStore` | atomic writes, backups, companion folder, versions |
| `Sources/FountainAI` | provider adapters, streaming, Keychain |
| `Sources/FountainPDF` | PDF export on CoreGraphics / CoreText |
| `Sources/FountainEditor` | TextKit 2 script view, page geometry, line bar |
| `Sources/FountainAppModel` | GUI logic without SwiftUI, the string catalog (EN, FR) |
| `Sources/FountainStudio` | the app: documents, windows, shell, settings |
| `Tests/` | one test target per library; `Fixtures/` and `Golden/` shared |
| `scripts/` | test guard, captures, benchmarks, disk image |
| `docs/` | `ARCHITECTURE.md`, `FORMAT.md` (companion folder), `PARITY-QUIRKS.md`, `compatibility.md`, ADRs |
| `assets/` | app icon and its source, disk image background, the demo script of the screenshots |

Contributing notes:

- UI strings live only in `Sources/FountainAppModel/Resources/Localizable.xcstrings`, in English and French (no-break space
  before `: ; ! ?` and inside « »); `LocalizationTests` fails on a missing key, a swapped format specifier or a plain space there.
- Build with zero warnings.
- Goldens in `Tests/Golden` are never edited by hand (see their README).

## Licence

Fountain Studio - desktop screenwriting application for the Fountain format. Copyright (C) 2026 Corin Alexandru

This program is free software: you can redistribute it and/or modify it under the terms of the GNU Affero General Public License
as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

This program is distributed in the hope that it will be useful, but **without any warranty**; without even the implied warranty of
merchantability or fitness for a particular purpose. See the GNU Affero General Public License for more details.

You should have received a copy of the GNU Affero General Public License along with this program. The full text is in
[LICENSE](LICENSE); if not, see [https://www.gnu.org/licenses/](https://www.gnu.org/licenses/).

Third-party components: [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
