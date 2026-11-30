# Fountain Studio

The all-in-one application for screenwriting, native on macOS.

![Fountain Studio main window](img/app-1.jpg)

## What is Fountain Studio?

Fountain Studio is a screenwriting app built on the Fountain format. It carries a screenplay all the way from first draft to
production pages.

Your screenplay stays a plain-text `.fountain` file you can open in any editor. Everything the application adds (layout, versions,
the bible, revision state) lives in companion files beside it, so nothing is locked inside a proprietary document.

It is a native Mac app (SwiftUI and AppKit, macOS 15 or later). The earlier Electron version is replaced; its projects open
as they are (see "Coming from the Electron version").

## Features

- Broad Fountain syntax support for standard screenplay workflows (scene headings, dialogue, dual dialogue, notes, boneyards, title page and related constructs; see [docs/compatibility.md](docs/compatibility.md))
- Exact pages: the script is laid out on US Letter or A4 pages with the paginator that produces the PDF
- Formatted mode, typewriter scrolling, focus mode, Paper Night and Paper White
- Navigation by scene, location and character; command palette
- Corkboard, with drag-and-drop reordering
- Timeline view
- Narrative bible
- Versions, with a scene-by-scene comparison
- Production revisions: locked scene and page numbers, revision marks, coloured pages
- PDF export, statistics
- Settings (⌘,): interface language, spelling, autosave, backups, runtime estimate
- English and French interface; spelling follows the language of the script
- And more...

Automated tests cover parsing, pagination and analysis of large screenplays against the frozen reference implementation, and
timings of the editor on a 120-page script are recorded, not promised: no fixed typing SLA is published. Details:
[native/docs/ARCHITECTURE.md](native/docs/ARCHITECTURE.md) and [docs/compatibility.md](docs/compatibility.md).

## Helpers and AI features

![Fountain Studio helpers](img/app-2.jpg)

Fountain Studio ships with AI features meant to help you write faster, not to write for you.

- Synonym search
- Reformulation
- Coherence analysis
- Character voice consistency
- Narrative repetition detection
- Character name suggestions
- And more...

No key and no model are bundled: you point the application at your own provider: OpenAI, Anthropic, Google, Mistral or a local
Ollama (or any OpenAI-compatible endpoint). Your key is stored in the macOS Keychain, and when the Keychain refuses it
the key is held for the session only rather than written to disk in the clear.

Nothing else reaches the network. There is no updater, no telemetry and no account: every feature other than these ones works
offline. A script is sent only when you ask for an analysis.

## Install

Open `Fountain-Studio-<version>.dmg` and drag the app onto Applications. The build is ad-hoc signed, not notarized: the first
time, open the app with right-click > Open.

## Coming from the Electron version

Open the `.fountain` file. The first time, the companion files the Electron version wrote (bible, snapshots, revision state) are
imported into the new companion folder; the old files are left untouched and are not read again once the new folder exists.

## Development

Requires macOS 15 or later and a Swift 6 toolchain (Xcode). Everything is run from `native/`:

```sh
cd native
make app          # dist/Fountain Studio.app
make dmg          # dist-dmg/Fountain-Studio-<version>.dmg
make test         # all tests, through the guarded runner
```

See [native/README.md](native/README.md). The TypeScript domain in `src/shared` is kept as the oracle that generates the golden
files; it is not part of the app.

## Licence

Fountain Studio - desktop screenwriting application for the Fountain format. Copyright (C) 2026 Corin Alexandru

This program is free software: you can redistribute it and/or modify it under the terms of the GNU Affero General Public License
as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

This program is distributed in the hope that it will be useful, but **without any warranty**; without even the implied warranty of
merchantability or fitness for a particular purpose. See the GNU Affero General Public License for more details.

You should have received a copy of the GNU Affero General Public License along with this program. The full text is in
[LICENSE](LICENSE); if not, see [https://www.gnu.org/licenses/](https://www.gnu.org/licenses/).

### Third-party

The app has no third-party code dependency. The Courier Prime typeface is distributed under the SIL Open Font License 1.1, whose
text accompanies the font files (`native/Sources/FountainStudio/Resources/Fonts/`).

<!-- Draft: check before it replaces the root README: the provider list, the Xcode version, the notice file (THIRD-PARTY-NOTICES.md
     describes the Electron build's npm dependencies) and the font licence path once the Electron sources are removed. -->
