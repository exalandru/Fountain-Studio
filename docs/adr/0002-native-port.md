# ADR 0002 — Native macOS port

## Status

Accepted — 2026-11-29.

## Context

The Electron application is frozen on `main`. Its domain logic (about 6,900 lines of TypeScript in
`src/shared`) is covered by 694 unit tests that act as an executable specification. The owner wants a
native macOS application (Swift) that keeps every capability of the Electron build, matches the accepted
mockups, and keeps the screenplay a plain `.fountain` file. Sibling apps use pure SwiftPM, zero external
dependencies, a library holding the testable logic, and a `make`-driven build.

## Amendment — after the port

The Electron sources were removed once every step was implemented (tag `electron-final`), and the package moved from
`native/` to the repository root. Paths `native/…` below read from the root.

## Decision

- **D1 — Package layout.** One SwiftPM package under `native/`, no external dependencies, no Xcode
  project. Libraries `FountainCore`, `FountainStore`, `FountainAI`, `FountainPDF`, `FountainEditor`,
  `FountainAppModel`, and the executable `FountainStudio`. Core depends on Foundation only; the other
  libraries depend on Core. Rejected: one large app target (the domain would only be testable through the
  UI); an Xcode project (breaks the `make` workflow).
- **D3 — The TypeScript build is the oracle.** `scripts/oracle/dump.ts` runs the frozen domain with `tsx`
  and writes golden JSON consumed by Swift tests. A module is ported by reading its TypeScript and its
  vitest file. Goldens are generated, never hand-edited; a missing golden fails the test.
- **D4 — `NSDocument` on the plain `.fountain` file**, companions beside it, no App Sandbox (distribution
  outside the App Store). Rejected: a file package wrapping the script (the script must stay a plain
  file); SwiftUI `DocumentGroup` (its value-snapshot model does not fit incremental edits and a shared undo
  manager).
- **D5 — Editor engine: TextKit 2, one text container, pages drawn by the view.** Page breaks are
  paragraph spacing at break lines; page backgrounds, numbers, scene numbers and revision marks are drawn
  in the margin, outside the text storage. Notes and boneyard are hidden at the content-storage level,
  never by editing text. This is the premise proven first in Step 3; the TextKit 1 fallback is an owner
  decision, not an executor workaround.
- **D12 — Companion folder.** `<script name>.fountainstudio/` beside the script holds `project.json`,
  `bible.json`, `bible/`, `versions/` and `backups/`, versioned by a `format` field. It replaces the five
  Electron items. The folder is not a package. Electron companions are imported once, one way.

## Consequences

- Two languages coexist until cut-over: the TypeScript tree stays executable as the oracle.
- Every ported module has a parity witness against goldens; UTF-16 offsets must match JavaScript indices.
- The scripts remain readable by any editor; the app's own data lives in one visible folder.
- Localization is a String Catalog compiled by `swift build`; a test diffs EN and FR key sets.
- Distribution is ad-hoc signed, outside the App Store.

## Non-guarantees

- No pixel oracle: visual conformance with the mockups is a reviewed comparison.
- No typing-latency guarantee: measurements are recorded, not promised.
- No compatibility claim with Final Draft or Highland pagination.
- Accessibility (VoiceOver) is checked by hand on the shell, not proven.
