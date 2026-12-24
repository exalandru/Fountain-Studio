# Companion folder format

Status: companion format 2 (`script.json`; format 1, `project.json`, still reads), bible format 1. Implemented in `FountainCore` (`ScriptFile.swift`, `BibleFile.swift`,
`VersionsIndex.swift`, `JSON.swift`, `CompanionSupport.swift`); read and written on disk by
`FountainStore` (Step 4b: `CompanionStore`, `BackupChain`, `DocumentSaver`, `ElectronMigration`; Step 8b: `VersionStore`). Decision: D12 (`ARCHITECTURE.md`, Decisions).

The project folder (`<Name>.fountainproject/`, several scripts around one bible) is a second, newer format: see "Project folder (format 1)" below. Its models exist in `FountainCore` (Step 1 of the projects plan: `ProjectSupport.swift`, `ManifestFile.swift`, `WorldFile.swift`, `CanonFile.swift`, `IdeasFile.swift`, `ProjectMembership.swift`); it is discovered, read, written and created on disk by `FountainStore` (Step 2: `ProjectStore.swift`, `ProjectDiscovery.swift`). Status: on disk: Step 2; session and Bible on the project: Step 3a (a script inside a project uses the project's bible); creating a project and migrating the companion bibles into it: Step 3b (the companion `bible.json` is legacy input only: see "The companion `bible.json` is legacy input" under `bible.json`).

Everything the app adds to a screenplay lives in one folder beside it:

    The Last Signal.fountain               plain Fountain, the only authority for script content
    The Last Signal.fountainstudio/
      script.json       per-script state: view, revision, assistant memory (companion format 2; `project.json` in format 1)
      bible.json        the script bible: sheets, aliases, prose fields
      bible/            portraits, one file per sheet, named after the sheet id
      versions/         one plain .fountain per saved version + index.json
      backups/          rotated copies of the last saves (Store, Step 4b; no JSON file)

Each folder item is created lazily, by the first write that needs it. A script with no companion data has no
folder; the folder first appears with the first save that CHANGES the text (it needs `backups/`, see below), or
with the first companion change, or with an Electron import. Opening and saving without edits never creates it.

## On disk (Step 4b)

**Writes.** Every file is written as the Electron build wrote its files (`src/main/files/atomic.ts`): a sibling
temporary `.<name>.<id>.tmp`, flushed (`fsync`), renamed over the target, the directory flushed. The target is the
previous file or the complete new one. A failed attempt removes its temporary; a killed process leaves it, and the
next save removes temporaries older than 60 s. A file is written only when its model changed and, when the file
does not exist yet, only if the model differs from the default (a default project is never written).

**Order inside one companion write** (every reference valid at every instant, so a kill between two files leaves a
consistent folder): plain files (portraits, version texts) -> `versions/index.json` -> `bible.json` -> `script.json`
-> removals (the removal of a format 1 `project.json` is the last of them, see below). When a version is dropped, the index is first written with old + new entries and rewritten without the
dropped ones after `script.json` (an old project may still lock on it).

**Companion format 2: `project.json` -> `script.json` (plan D-G, lazy).** "Project" now names the universe (the
`.fountainproject` folder), so the per-script state file is `script.json`; the schema is unchanged (see
"`script.json`" below). `companionFormatVersion` is 2: `script.json` and `versions/index.json` are written with
`"format": 2`, files with `"format": 1` still read (a newer major than 2 is refused as usual). `bible.json` keeps its own
major (`bibleFormatVersion`, 1) and its bytes. The upgrade is LAZY and never happens on open:

- Reading: `script.json` when it exists; otherwise `project.json` (format 1) is read as the script state. Opening,
  and a save that changes no companion, write nothing.
- Writing: the next companion write that writes the script state writes `script.json` AND removes `project.json` in
  the same write, the removal last of all (plain files -> versions index -> bible -> `script.json` -> removals ->
  `project.json`). A write that does not touch the script state (a sheet, a version) leaves `project.json` alone.
- A kill between the write and the removal leaves both files: **`script.json` wins**, and the next write of the
  script state removes `project.json`. Whatever step fails, the folder holds `project.json` alone, both, or
  `script.json` alone, never neither; a plain retry converges on `script.json` alone.
- A `project.json` of a major newer than 2 keeps the whole folder read-only, even beside a `script.json`: it is never
  removed unseen. A damaged `project.json` read as the script state is kept once as `project.json.damaged`.
- External edits: either name is compared by bytes (the fingerprint holds both), so an edit of `project.json` or of
  `script.json` by another program is detected.
- The Electron importer writes `script.json` directly.

**Order of one save** (decision point, see ARCHITECTURE.md, Documents): previous text copied to
`backups/.backup-pending` -> companions -> text published (NSDocument) -> backup chain rotated.

**Newer major `format`** in any of the three files: the whole companion folder is read-only (nothing is written
into it, not the JSON, not the backups), a localized message says so, and edits of companion data are refused with
`DocumentError.companionsReadOnly`. FORMAT.md did not say whether the *text* stays editable; the implementation
leaves it editable (the script is the author's, invariant I2; nothing of the folder is touched). Owner to confirm.

**Damaged file** (not JSON, no `format`, a `versions/index.json` without `versions`): read as the default; the first
write over `script.json` (or the `project.json` that was read) / `bible.json` first keeps the unreadable bytes once in `<file>.damaged` (never
overwritten later). A damaged `versions/index.json` is never overwritten by the Store; the explicit repair (Step 8b, below) is the only way out.

**Backups** (`backups/backup-1.fountain` newest ... `backup-N.fountain`): the Electron policy, `.bak ... .bakN`
moved inside the folder. `N` = the `backupCount` preference (0...20, default 3; 0 = none). A save that changes the
text puts the previous text in slot 1 and shifts the others, the oldest falls off; a save that changes nothing
makes no backup. Interval (differs from Electron, which saved only on ⌘S): an explicit save always rotates; an
autosave in place rotates only when the last rotation (slot 1's modification date) is at least 10 minutes old. I3: the chain rotates only after the text is
published; the previous text waits in `backups/.backup-pending` (complete or absent; copied as
`.backup-pending.partial`, then renamed). A kill after the publish leaves the pending copy; the next open or save
shifts it into the chain when the text on disk differs from it, and drops it when it is still the same bytes.

**Save As / Save To**: the folder of the source script is copied beside the new script, under a temporary name,
then renamed into place (never a half folder). The copy includes `backups/` except a pending copy. A folder that
already exists at the destination is not deleted: it is renamed `<name>.fountainstudio.replaced` (numbered if
needed). The previous text of a script replaced by Save As is not backed up (the system's replace prompt is the
consent). Renaming or moving the script through the app renames the folder with it (refused if the target name
is taken).

**External edits** of `script.json` (or `project.json`), `bible.json`, `versions/index.json`: compared by bytes with what was loaded
or written; unedited companions reload silently, with pending changes the author is asked once per disk version.
Delivered by a file presenter on the folder (coordinated writes), when the app becomes active, and before a save.

## Rules common to the three JSON files

- UTF-8, no BOM. English, camelCase names. Every file is a JSON object.
- **`format`**: an integer major version: `2` for `script.json` and `versions/index.json`, `1` for `bible.json` (format 1 of the first two still reads). Required.
  - Missing, not an integer, or below 1 -> `CompanionError.invalidFormat`.
  - Above the app's own -> `CompanionError.newerFormat(n)`. The app opens that project read-only
    and never rewrites the file (invariant I6).
  - Not JSON, or not an object -> `CompanionError.unreadable`.
- **Unknown fields of the current major are preserved** on re-encode. A minor addition to format 1
  (a new field) written by a newer build survives an older build's save. Where:

  | Preserved (kept verbatim, any JSON value) | Not preserved (dropped on decode) |
  |---|---|
  | root of each file; `view` and its four panels; `revision`; `assistant`, `rewrite`, each analysis state (`inconsistencies`, `repetitions`, every `voiceConsistency` entry); each bible entry; each version entry | AI findings (`items[]`) and their `references[]`; the prose map `fields` of a bible entry (keys outside the kind's set, as in the TypeScript); `stats` of a version |

  Findings are a cache the assistant recomputes, and `fields` is a closed set per kind (the Electron
  rule); keeping unknown keys there would let a corrupt file smuggle prose into a sheet.
- **Invalid values are sanitised, not refused**, with the rules of the TypeScript sanitizers
  (`src/shared/{appdata,bible,snapshots}`): a wrong type or an unknown enum value reads as the
  default; a number is rounded and clamped; a string is cut to its limit (UTF-16 units); a list is cut
  to its limit; malformed list entries are dropped. The result is written back normalised.
- **Encoding is deterministic**: object keys sorted by UTF-16 code units, two-space indentation,
  `JSON.stringify` number format (`1e+21`, no trailing zeros), a trailing newline, no timestamps. The
  same model always gives the same bytes, so the files diff well. List order is the model's order
  (bible entries: `BibleFile.canonicallyOrdered()`, kind then base-letter name; versions: newest first).
- Durations and dates are epoch milliseconds (JSON numbers).

## `script.json`

Called `project.json` in companion format 1; same schema, only the name and `format` differ.

```json
{
  "format": 2,
  "view": {
    "sidebar":   { "visible": true, "activeTab": "structure", "width": 280, "filter": "", "showSynopses": true },
    "preview":   { "visible": true, "width": 320, "syncScroll": false, "activeTab": "statistics" },
    "timeline":  { "visible": true, "uniformWidth": false, "colorMode": "intExt", "zoom": 1, "lanes": "characters" },
    "corkboard": { "visible": false, "colorMode": "intExt", "cardWidth": 240, "grouping": "act", "filter": "" }
  },
  "revision": { "versionId": null, "lockedAt": null, "colour": "blue" },
  "assistant": {
    "rewrite": { "lastTone": "neutral", "customStyle": "" },
    "inconsistencies": { "items": [], "analyzedAt": null },
    "voiceConsistency": {},
    "repetitions": { "items": [], "analyzedAt": null }
  },
  "reading": { "voices": { "": { "mistral": "voice_592" }, "JONAS": { "google": "Puck" } } }
}
```

`reading` is absent until a reading voice is chosen.

Every key may be absent (the default shown is used). Types and limits:

| Path | Type | Default | Rule |
|---|---|---|---|
| `view.sidebar.visible` | bool | true | |
| `view.sidebar.activeTab` | `structure` `locations` `characters` | structure | other value -> default |
| `view.sidebar.width` | integer | 280 | rounded, clamped 220...480, non-number -> 280 |
| `view.sidebar.filter` | string | "" | at most 200 units |
| `view.sidebar.showSynopses` | bool | true | |
| `view.preview.visible` | bool | true | |
| `view.preview.width` | integer | 320 | clamped 240...760 |
| `view.preview.syncScroll` | bool | false | |
| `view.preview.activeTab` | `statistics` `preview` `syntax` | statistics | the retired `inconsistencies` and `brainstorm` read as the default |
| `view.timeline.visible` / `uniformWidth` | bool | true / false | |
| `view.timeline.colorMode` | `intExt` `timeOfDay` | intExt | |
| `view.timeline.zoom` | number | 1 | `round(zoom * 100)` clamped 50...250, divided by 100 (0.5...2.5); non-finite -> 1 |
| `view.timeline.lanes` | `colour` `characters` `locations` | characters | what the rows under the scenes show (**minor addition to format 1**, Step 7; the Electron build did not store it) |
| `view.corkboard.visible` | bool | false | |
| `view.corkboard.colorMode` | `intExt` `timeOfDay` `none` | intExt | |
| `view.corkboard.cardWidth` | integer | 240 | clamped 180...420 |
| `view.corkboard.grouping` | `act` `location` `character` | act | how the Board groups its cards (**minor addition**, Step 7) |
| `view.corkboard.filter` | string | "" | the Board's filter text, at most 200 units (**minor addition**, Step 7) |
| `revision.versionId` | string or null | null | an id (`[A-Za-z0-9_-]{1,80}`) of an entry of `versions/index.json`; anything else -> null (the script reads as unlocked) |
| `revision.lockedAt` | number or null | null | kept only with a valid `versionId`, and only if finite |
| `revision.colour` | `white` `blue` `pink` `yellow` `green` `goldenrod` `buff` `salmon` `cherry` | blue | |
| `assistant.rewrite.lastTone` | `neutral` `concise` `cinematic` `dramatic` `comic` `formal` `colloquial` `custom` | neutral | |
| `assistant.rewrite.customStyle` | string | "" | at most 500 units |
| `assistant.inconsistencies`, `assistant.repetitions` | `{ items, analyzedAt }` | empty | see below |
| `assistant.voiceConsistency` | object: character name -> `{ items, analyzedAt }` | {} | at most 300 entries, taken in `Object.entries` order (integer-like keys first); a name is cut to 200 units; an empty name, a non-object value and the name `__proto__` are dropped |

**Board and Timeline choices (Step 7).** The window has ONE scene colour mode, shared by the navigator, the Board and
the Timeline (mockup `board`). It is stored in `view.corkboard.colorMode` (the three-valued one) and, unless it is
`none`, mirrored into `view.timeline.colorMode`; on open `view.corkboard.colorMode` is the one read. Grouping,
filter and lanes are stored per script, next to it. They are written when the author changes them, with the same
laziness as everything else: with no companion folder on disk, a choice is kept in memory only; it goes to
`script.json` with the next companion change (a sheet, a portrait, ...) or with a save into an existing folder.
Switching a view mode never creates the folder and never marks an untouched script as edited; with the folder
present it is a companion change like any other (the document becomes "edited" and autosaves it).

`reading.voices` (**minor addition**): the reading voices of who has no bible sheet, keyed by character name (`""` is the narrator;
at most 300 names of at most 200 units), then by speech provider (`mistral` `elevenlabs` `google` `local` `mac`; at most 8
entries, the voice id a non-empty string of at most 200 units, others dropped). Unknown fields of `reading` are kept.
Suggested voices are computed and never written.

`items` is a list of at most 500 findings; `analyzedAt` a finite number or null.

A finding: `id` (string, at most 100 units), `type` (`continuity` `chronology` `character` `location`
`plot` `dialogue` `voice` `repetition`), `severity` (`info` `minor` `major`), `description` (string,
at most 4 000), `references` (at most 20 of `{ sceneNumber` <= 40, `heading` <= 300, `quote` <= 500 `}`,
all three strings), `suggestion` (string, at most 4 000, default ""), `status` (`open` `ignored`
`resolved`, default open). A finding without a string `id` and `description`, or with a type or severity
outside the lists, is dropped; a reference with a missing or non-string part is dropped.


## `bible.json`

```json
{
  "format": 1,
  "entries": [
    {
      "id": "bib-a1b2c3", "kind": "character", "name": "ALICE",
      "aliases": ["LA FILLE"], "image": "bib-a1b2c3.png",
      "fields": { "role": "…", "wants": "…" },
      "draftedAt": null, "updatedAt": 1770000000000
    }
  ]
}
```

| Field | Rule |
|---|---|
| `entries` | at most 500, in file order; missing or not a list -> empty bible |
| `id` | `[A-Za-z0-9_-]{1,80}`; an entry without a valid id is dropped; **a repeated id keeps the first entry, and an entry dropped later for another reason still claims its id** (TypeScript behaviour, Q13) |
| `kind` | `character` `location` `object` `concept`; otherwise the entry is dropped |
| `name` | a string (a non-string drops the entry), whitespace runs collapsed to one space, trimmed, at most 120 units; empty -> entry dropped |
| `aliases` | at most the first 50 candidates; non-strings, empty and names equal to another alias or to the entry's own name under `foldDiacritics` (case and accents ignored) are dropped |
| `image` | a file name of `bible/`, or null. Only `<id>.png`, `<id>.heic` or `<id>.webp` (the sheet's own id + an accepted extension) is kept; anything else -> null. No path, no `..`, no separator, no leading dot can pass this rule |
| `fields` | object; only the keys of the kind survive, string values only, each at most 4 000 units, newlines kept. Character: `role wants fears arc voice background`; location: `atmosphere meaning history`; object: `significance history`; concept: `definition rules` |
| `draftedAt` | finite number or null (the time of the last AI draft into the sheet) |
| `updatedAt` | finite number, default 0 |
| `readingVoices` | optional, written only when one was chosen: `{ provider: voice id }`, the rules of `script.json` `reading.voices`; when a bible is merged into a project, voices the result lacks are added and existing ones stay |
| `relations` | optional, written only when not empty: links to other sheets (see "`bible.json` of a project: `relations`") |

Facts about a sheet (scene count, lines, appearances) are never stored: they are derived from the parse
(invariant I4). A character appears in the scenes where it or one of its aliases speaks (or has a cue), a
location in the scenes whose parsed location is one of its names, compared in upper case; objects and notions
have no counterpart in the parse and show none. Names of the script that no sheet of the same kind covers (name
or alias) are offered as suggestions, and a sheet of a character or location whose names the script no longer
uses is marked "not in the script" (the Electron `reconcileBible`).

**Portraits.** Plain image files in `bible/`, named `<id>.<ext>`. Whatever the author drops, pastes or chooses
(any image the system decodes, a Finder file or image data) is normalised by `BiblePortrait` before it is stored:
orientation applied, downscaled so the longest edge is at most **2048 px** (never enlarged), re-encoded as HEIC
at quality 0.85 (PNG when HEIC cannot be encoded), and shrunk again (edge x 3/4, down to 256 px) until the file is
at most **2 MB** (`CompanionStore.maxImageBytes`, as the Electron build); a file that cannot fit is refused and
nothing is written. The 2048 px edge is a provisional number: neither the plan nor this file named one (the
Electron build stored 512 px squares). The Electron WebP files are kept as they are, hence `webp`. Replacing a
portrait with another extension removes the old file; deleting a sheet removes its portrait; both are part of
the same companion write and of the same undo step (an undo puts the previous bytes back).

### The companion `bible.json` is legacy input (Step 3b)

The bible lives in the PROJECT (`<Name>.fountainproject/bible.json`, `bible/`); a script companion of format 2 is complete
without one. A `bible.json` (and the portraits in `bible/` it names) that a companion still holds is **legacy input**: it is
read for the migration into a project and removed after it, nothing else reads it.

- **Loose script (Q2).** Not in a project: no bible, no sheet list, no inspector, no AI context from a bible, bible edits
  refused. A companion `bible.json` it holds is left untouched on disk until a migration ("Create project here…", or
  File > New Project… on its folder).
- **Migration** (`ARCHITECTURE.md`, "Project creation and bible migration"): the bibles of the scripts under the chosen
  folder are merged (same kind and same folded name or alias = the same sheet; a field both sides filled and that differs is
  decided by the author) into the project's `bible.json` together with one `migrated` record per companion bible (see
  "`bible.json` of a project: `migrated`"), the portraits are copied into the project's `bible/`, and only then each
  companion's `bible.json` and the portraits it named are removed. `script.json`, `versions/` and `backups/` are never
  touched; an empty `bible/` folder is removed.
- **Already migrated (lazy cleanup).** A member script whose companion `bible.json` is recorded in the project's
  `migrated` (same path, same SHA-256 of the file's bytes) is already migrated: no banner, its companion bible is ignored,
  and the leftovers (that `bible.json`, the portraits it names, an empty `bible/`) are removed by the NEXT companion write
  of that script's document, removals last (the same lazy rule as `project.json` -> `script.json`: opening never writes;
  nothing is written for the cleanup alone). An empty `bible/` folder with no `bible.json` (a kill between removing the
  file and the folder) goes the same way. A companion `bible.json` whose hash differs (it changed since) is not migrated:
  it shows the banner again and is not removed.
- **Member with a leftover bible.** A script already inside a project whose companion holds a bible that is NOT recorded
  (a script added to a project, a migration killed before the project was written) shows a banner in the Bible view;
  "Merge" runs the same sheet for that one script.
- A damaged or newer-format companion `bible.json` is not migrated (it stays on disk, and the Bible does not offer it).

## `versions/index.json` and the version files

```json
{
  "format": 1,
  "versions": [
    {
      "id": "snap-3f2a", "name": "Avant l’acte III", "date": 1770000000000,
      "file": "20260202-0340-avant-l-acte-iii-snap-3f2a.fountain",
      "stats": { "bytes": 1024, "lines": 42, "scenes": 3 }
    }
  ]
}
```

| Field | Rule |
|---|---|
| `versions` | required list (a missing one throws `CompanionError.invalidSchema`: the index is damaged, see repair); newest first by `date` (stable); at most 50; a repeated id keeps the first |
| `id` | `[A-Za-z0-9_-]{1,80}`; the app creates `snap-<uuid>` |
| `name` | whitespace collapsed, trimmed, at most 120 units; empty or not a string -> `Untitled version` |
| `date` | creation time, epoch milliseconds, integer part at least 1 (an entry below is dropped) |
| `file` | the file's name inside `versions/`: not empty, no `/` `\` NUL or `..`, no leading dot, ends with `.fountain`. An entry whose `file` fails is dropped (its file then shows up as an orphan the repair adopts) |
| `stats.bytes` `lines` `scenes` | non-negative integers (negative or non-number -> 0, floored): what the list shows without reading the file |

A version file is a plain Fountain file, named `<yyyyMMdd-HHmm>-<slug>-<id>.fountain`: the minute-
precision stamp in the local time zone of the writer, the slug of the name (accents folded, lower case,
runs of other characters become one hyphen, at most 48 characters, `version` when nothing is left) and
the id. The name is a containment boundary: the slug can hold only `a-z 0-9 -`. The Electron build used
the same scheme (with the slug `instantane`), so imported files keep their names. `VersionNaming`
implements the naming, `createdAt(fromStamp:)` and `parse(fileName:)` (the identity a name proves).

### Damaged index and repair

The index is a cache of the `.fountain` files; the files are never touched by a repair. Equivalent of the
TypeScript rule (`inspectSnapshotCatalog`, `repairSnapshotIndex`), implemented in Step 8b: the decisions are pure
(`FountainCore/VersionCatalog.swift`: `inspectVersionCatalog`, `repairedVersionsIndex`), the disk side is
`FountainStore/VersionStore.swift` (`inspect` reads and never writes; `repair` is the only write of `versions/index.json` outside `updateCompanions`):

1. The index is *damaged* when it is missing while `.fountain` files exist, unreadable as JSON, or has no
   `versions` list (`unreadable` / `invalidSchema`). A newer `format` is not damage: it is refused.
2. A damaged index lists nothing trusted. The files whose name proves an identity
   (`VersionNaming.parse(fileName:)`) and whose id is unique are shown as *recoverable*, without writing.
   Files whose name proves nothing are reported and never adopted; two files with the same id are both
   left out.
3. Repair (explicit, the author's choice) rebuilds the index only from recoverable files, newest first,
   at most 50, with `bytes/lines/scenes` measured from the file; ids are never invented. If nothing is
   recoverable but files exist, repair fails rather than write an empty history.
4. Before replacing a damaged index, its bytes are kept once in `versions/index.json.damaged`; an existing
   `.damaged` file is never overwritten by a later failure. If the new index cannot be written and read
   back identically, the previous index bytes are restored.

### Taking, renaming and deleting (Step 8b)

A take puts a new entry FIRST (`date` = now in ms, `file` from the naming above, `stats` measured from the text: bytes, lines = number of `\n` plus
one (0 for an empty text), scenes) and writes the version file in the same companion write as the index. At 50 versions it refuses (`limitReached`:
the author chooses what to delete, nothing is dropped silently). A rename keeps `id` and `date` and recomputes `name` and `file` (a new file with the
new slug; the old one is removed in the same write); an empty name keeps the old one. A delete removes the entry and the file. The version locked by
`script.json` `revision.versionId` cannot be deleted until the script is unlocked. While the index is damaged none of these runs. An index written
by a newer format is refused, never repaired.

### The production revision (Step 8b)

`script.json` `revision` is `{ versionId, lockedAt, colour }` as above. Lock sets `versionId` to a new version of the NUMBERED text, `lockedAt` to its
date and `colour` to `blue`. Issue takes a new version (`<Colour> revision`), makes it the locked draft and moves `colour` to the next one (blue, pink,
yellow, green, goldenrod, buff, salmon, cherry, blue). Unlock clears `versionId` and `lockedAt` and keeps `colour`. The marks and the locked page
starts are never stored: they are computed from the locked draft and the text. When `versionId` does not resolve (damaged index, missing file) the
script reads as unlocked and nothing is overwritten.

## Project folder (format 1)

Status: **models: Step 1; on disk: Step 2; session and Bible: Step 3a; creating a project and migrating companion bibles: Step 3b**. `FountainCore` reads, sanitises and encodes the files
below and decides membership and location from a listing; `FountainStore` lists, reads, writes and creates them
(see "On disk (Step 2)" at the end of this section). A script inside a project (Step 3a) uses the PROJECT's
`bible.json` and `bible/`, shared by every window of the project (`ARCHITECTURE.md`, "Project session and index").
**The companion `bible.json` of a member script is not read by the Bible** (it is offered for a merge, Step 3b) and
**a loose script has no bible at all** (plan Q2): its Bible view is an empty state that offers "Create project here…", and
its bible edits are refused. The script companion is format 2 (`script.json`) and, once its bible has moved, holds no
`bible.json` and no `bible/`.
Plan: `.hermes/plans/2026-12-01_projects-and-second-brain.md`.

A **project** is a universe: a Finder folder holding several scripts, one bible fed by all of them, a Brief, a
world, accepted canon and an ideas board. The folder is marked by one `<Name>.fountainproject/` directory at its
root.

    The Last Signal/                         the project = this folder (any name)
      The Last Signal.fountainproject/
        manifest.json    name, Brief, collection notes, "What the assistant sees" switches, assistant memory
        bible.json       the sheets (the bible's format, plus optional `relations`)
        bible/           portraits
        world.json       rules, chronology
        canon.json       accepted facts, pending proposals (cache)
        ideas.json       idea cards, sparring answers (cache)
        moods/           mood images of the Brief
      Main story/                            a collection = a subfolder of the project folder
        The Last Signal.fountain
        The Last Signal.fountainstudio/      the script's own companion (versions, backups)
      Spin-off/
        Static - Ep. 1.fountain

The rules of "Rules common to the three JSON files" apply to `manifest.json`, `world.json`, `canon.json` and
`ideas.json`: a required `format` integer (here `projectFormatVersion` = 1, independent of the companion's),
`invalidFormat` / `newerFormat(n)` / `unreadable` as above, a wrong type reads as the default, strings are cut in
UTF-16 units, lists are cut (the first N candidates are looked at, malformed ones dropped, so a malformed entry
uses a slot), the bytes are deterministic. `bible.json` of a project keeps its own constant `bibleFormatVersion`
(1): the companion format will move on its own and must not drag the project's bible with it.

**Ids** are `[A-Za-z0-9_-]{1,80}`; in every list that has ids, a repeated id keeps the first entry and an entry
dropped for another reason still claims its id (the bible's rule). Lists of sheet ids (`sheets`) keep each id once.

**References are never offsets.** A `SourceRef` names a passage by script, scene heading and quote; it is resolved
against the current text when it is shown (plan I-P7, D-F).

| `SourceRef` field | Rule |
|---|---|
| `script` | a path relative to the project folder: non-empty, at most 1 024 units, no leading `/`, no `..` component, no NUL, ends with `.fountain` (exact case). It says nothing about whether the script exists |
| `scene` | a string, the scene heading, cut to 300 units |
| `quote` | a string, cut to 500 units |

A reference whose `script` is invalid or whose `scene` / `quote` is not a string is dropped; unknown fields of a
reference are not kept. A `sources` list keeps the first 20 candidates.

### `manifest.json`

| Field | Rule |
|---|---|
| `name` | string, whitespace collapsed, trimmed, at most 120 units, default `""` |
| `brief.logline` | string, at most 1 000 units, newlines kept |
| `brief.themes` | at most 50 `{ title <= 120, text <= 1 000 }`; a non-object is dropped |
| `brief.toneKeywords` | at most 40 strings, each collapsed, trimmed, at most 40 units; empty ones and ones equal under `foldDiacritics` dropped |
| `brief.references` | at most 50 `{ title <= 200, year <= 20, note <= 500 }`; `year` is a string |
| `brief.moodImages` | at most 40 file names of `moods/`, each once. Only `mood-<id>.png`, `.heic` or `.webp` with `<id>` a valid id passes (no path, no `..`, no separator, no leading dot) |
| `collections` | object keyed by the folder name of a collection (non-empty, at most 255 units, no `/`, no NUL, no leading dot) -> `{ note <= 4 000, format <= 60 }`; at most 100 entries (the first 100 of the file are looked at); a key that fails the rule or a value that is not an object is dropped |
| `context` | the switches of "What the assistant sees": `brief world sheets canon ideas`, each a boolean, default `true`; a non-boolean reads as `true` |
| `assistant` | the project assistant's memory: any JSON object, kept verbatim; anything else reads as `{}` |

Preserved (kept verbatim, any JSON value): the root, `brief`, each value of `collections`, `context` (unknown
parts). Not preserved: entries of `themes` and `references`.

**Rules the app follows when it edits these fields** (nothing new on disk; plan step 6). Mood images are named
`mood-<uuid, lower case>.<ext>` (`ext` = what the portrait normaliser produced: `heic`, or `png` when HEIC is not available; the same
normaliser, the same 2 MB cap as portraits); the file is written before the `manifest.json` that names it and removed after the manifest
stops naming it. Every edit of the Brief or of `context` goes through the same sanitiser as a read, so what is written is what a load would
give. The `context` switches decide which parts the assistant context carries (docs/ARCHITECTURE.md, "Brief, World and the assistant
context"); an unknown part of `context` is kept.

### `world.json`

| Field | Rule |
|---|---|
| `rules` | at most 200 `{ id, text <= 1 000 }`, in the author's order. The one home of the world rules (the Brief only links to them) |
| `events` | at most 500 `{ id, label <= 60, title <= 200, text <= 4 000, sheets, sources }`, in story order. `sheets`: at most 50 ids; `sources`: at most 20 references. A sheet id is not checked against the bible (a dangling one is reported by the UI) |

There is no glossary: a glossary term is a `concept` sheet of the bible (plan I-P3). Preserved: the root, each rule,
each event. Not preserved: the fields of a `SourceRef`.

### `canon.json`

| Field | Rule |
|---|---|
| `facts` | at most 5 000 `{ id, sheet, field, text, sources, acceptedAt }` |
| `facts[].sheet` | a valid id (the sheet the fact is about); otherwise the fact is dropped |
| `facts[].field` | one of the field keys of the sheet kinds (`role wants fears arc voice background atmosphere meaning history significance definition rules`) or `fact` (a fact that is not a field). The file does not know the sheet's kind, so the union is accepted; anything else drops the fact |
| `facts[].text` | a string, at most 4 000 units, newlines kept; empty drops the fact |
| `facts[].acceptedAt` | finite number (epoch ms), default 0 |
| `proposals.items` | at most 500 `{ id, sheetName <= 120, field, text <= 4 000, sources <= 20, conflictsWith }`; `field` as above; `sheetName` collapsed and trimmed, not empty; `conflictsWith` a valid fact id or `null` (anything else reads as `null`) |
| `proposals.analyzedAt` | finite number or `null` |
| `proposals.rejected` | at most 5 000 strings, each cut to 200 units; non-strings and empty ones dropped; the keys of rejected proposals, so that a re-run does not propose them again |

Usage (plan step 8). An accepted fact is written ONLY here: `sheet` is the id of the sheet it is about, `field` classifies it (the sheet's
inspector groups by it; the sheet's own text fields are never written by an accept), `text` is the statement (the author may have edited the
proposal's), `sources` hold the SCRIPT's text at the located quote (`script` = path below the root, `scene` = the heading as the script writes it,
`quote` = what the script says there, at most 500 units), `acceptedAt` the epoch milliseconds of the accept. A source whose quote the scripts no
longer hold is kept and shown as "source not found". A proposal's `sheetName` may name nobody (accepting it can create the sheet). `rejected`
entries are the 64 lowercase hex characters of the SHA-256 of `folded(sheetName) | field | normalised statement` (UTF-8; folded = lower case,
diacritics folded, white space collapsed; normalised = folded without `. ! ? …` at the end; `sheetName` = the sheet's name when a sheet matches
the name or an alias). Accepted facts are compared by the same key, so neither is proposed again. `proposals.items` and `analyzedAt` are replaced
by every run.

Preserved: the root and each fact. **`proposals` is a cache** (like the assistant's findings): nothing beyond the
schema is kept, neither in the `proposals` object nor in its items, and the `sources` references lose unknown fields.

### `ideas.json`

| Field | Rule |
|---|---|
| `cards` | at most 2 000 `{ id, kind, text, sheets, collection, order, createdAt, updatedAt }` |
| `cards[].kind` | `idea`, `whatIf`, `question`; anything else drops the card |
| `cards[].text` | string, at most 4 000 units, default `""` |
| `cards[].sheets` | at most 50 ids, each once |
| `cards[].collection` | a collection folder name (same rule as the keys of `manifest.collections`) or `null`; anything else reads as `null` |
| `cards[].order` | integer (a number is rounded and clamped to ±1 000 000 000), default 0 |
| `cards[].createdAt`, `updatedAt` | finite number (epoch ms), default 0 |
| `sparring` | object keyed by card id (a valid id; the card may not exist) -> `{ questions, contradictions, options }`, each `{ items, analyzedAt }`; at most 2 000 entries (the first 2 000 of the file are looked at) |
| `sparring.*.items` | at most 50 `{ text, sources }`; **`text` at most 300 units: a longer item is dropped, never cut** (a line, not prose); an empty text drops the item; `sources` at most 20 references |
| `sparring.*.analyzedAt` | finite number or `null` |

Preserved: the root and each card. **`sparring` is a cache**: nothing beyond the schema is kept.

Usage (plan step 9). The Ideas view writes `cards` (order = the position in the column of the card's kind, renumbered 0…n−1 by a move; a kind change
moves the card to another column and renumbers both) and, after a run of the sparring partner, `sparring[cardID].<kind>` = `{ items, analyzedAt }` where `analyzedAt` is the
START of the run. `sources` of a contradiction are `{ script, scene, quote }` as the verification found them. **Stale results are derived, not stored**: a
result is stale when the card's `updatedAt` is greater than the list's `analyzedAt` (a text, kind, sheet or collection edit moves `updatedAt`; a reorder does
not); there is no new field. A card removed from the board leaves its `sparring` entry (a cache: it may name a card that does not exist).

### `bible.json` of a project: `relations`

A minor addition to the bible's format 1 (it applies to every `bible.json` the app reads; the Electron importer
does not read it). Each entry may carry `relations`, written only when not empty:

| Field | Rule |
|---|---|
| `relations` | at most 50 `{ target, text }`; non-objects dropped |
| `relations[].target` | a valid id; a relation to the entry's own id and a second relation to the same target are dropped (the first is kept). A target that is not a sheet of the bible is **kept**: resolving it is the UI's, which reports it |
| `relations[].text` | string, at most 300 units, default `""` |

Unknown fields of a relation are preserved.

### `bible.json` of a project: `migrated`

A minor addition to the bible's format 1 (no `format` bump; written only when not empty, so every existing bible keeps
identical bytes; an older reader keeps it as an unknown root field). The exact record of the companion bibles a migration
merged into this bible:

| Field | Rule |
|---|---|
| `migrated` | at most 1 000 `{ script, sha256 }`; non-objects and invalid entries dropped; a repeated `script` + `sha256` pair dropped (the first is kept) |
| `migrated[].script` | a relative script path below the project root, the rule of `SourceRef.script` (`isProjectScriptPath`) |
| `migrated[].sha256` | 64 lowercase hexadecimal digits: the SHA-256 of that companion `bible.json`'s exact bytes as read for the merge plan |

The records are in the same file, so the same atomic write, as the merged sheets: either both exist or neither does. When
the list would pass 1 000 the oldest records are dropped.

### Membership and location (plan I-P1, I-P2)

Pure rules (`ProjectMembership.resolve`, `ProjectLocator.locate`) over a listing the caller makes.

- **Scripts of a project** = the `.fountain` regular files below the project folder, except: everything inside a
  `*.fountainstudio` or `*.fountainproject` folder (versions, backups, the project's own files); hidden entries
  (the hidden flag, or a name starting with a dot) and everything below them; packages (`.rtfd`, `.app`…) and what
  is inside them; symlinks (never followed, whatever they point to); the whole subtree of a subfolder that holds a
  `*.fountainproject` of its own (a nested project owns it).
- **Collection** of a script = the first component of its path when it is inside a subfolder, none at the root
  (deeper folders belong to the first-level collection). Members are sorted by collection (the root first, then
  `localizedStandardCompare`), then by file name the same way (numbers by value: `Ep. 2` before `Ep. 10`), then by
  path.
- **Report**: each excluded subtree is listed once, at its top, with a reason (`symlink`, `hidden`, `package`,
  `companionFolder`, `projectFolder`, `nestedProject`); excluded plain files that are not `.fountain` are not listed.
- **Project of a script** = the nearest ancestor folder (nearest first) holding any `*.fountainproject`: exactly one
  -> that folder is the root; two or more -> `ambiguous`, reported, never guessed, and the walk does not continue
  above it; none up to the walk bound -> a loose script. The bound (volume root, the user's home) is the caller's:
  the chain it passes already stops there.
- Suffixes (`.fountainstudio`, `.fountainproject`) are matched ignoring case; a script is a name ending in `.fountain`
  exactly, as everywhere else.

### On disk (Step 2)

`FountainStore`: `ProjectLayout`, `ProjectStore`, `ProjectLocator.find(forScript:)`, `ProjectScanner`. Everything goes
through `StoreIO` / `AtomicFile` like the companion (invariant I3); nothing here has a session or a window.

**Layout.** `ProjectLayout(root:, folderName:)`: `root` is the folder that CONTAINS `<Name>.fountainproject`;
the folder holds `manifest.json`, `bible.json`, `bible/`, `world.json`, `canon.json`, `ideas.json`, `moods/`.

**Write order** (`ProjectStore.write`): plain files (`bible/` portraits, `moods/` images) -> `bible.json` ->
`world.json` -> `canon.json` -> `ideas.json` -> `manifest.json` -> removals. Every JSON file is old or new at every
instant; a portrait or a mood image is on disk before the JSON that names it, and removed only after the JSON that
stopped naming it. The sheets are written before the files that name sheet ids, so a NEW sheet is always on disk
before a fact, an event or a card that names it. A DELETED sheet can still be named by them after a kill between two
files: sheet ids are not checked against the bible on disk, the UI reports a dangling one. A retry converges.

**Rules copied from the companion.** A file is written only when dirty (`ProjectDirty`), and when it does not exist
only if its model differs from the default (a default project is never written; the folder itself is created by the
first write, or by `create`). Unknown fields of the current major survive. A damaged file (not JSON, no `format`)
reads as the default, and the first write over it keeps the unreadable bytes once in `<file>.damaged` (never
overwritten later). A file of a **newer major** makes the WHOLE project read-only: `write` throws
`ProjectStoreError.readOnly(format:)` before touching anything. Paths of plain files are `bible/<name>` (a plain file
name: `isContainedFileName`) or `moods/<name>` (`isMoodImageName`), at most 2 MB each; anything else is refused.
Temporaries (`.<name>.<id>.tmp`) older than 60 s are swept by the next write, recent ones stay (a write in
progress). `ProjectFingerprint` holds the bytes of the five files (what a session compares to see an external edit;
the session compares them, Step 3a).

**Create** (`ProjectStore.create(in:name:)`). `<name>.fountainproject/` holding a `manifest.json` with that name is
built under a hidden sibling `.<id>.creating` and renamed into place, so a failed or killed create never leaves a
half project (at worst the hidden staging folder, swept by a later create once it is 60 s old). It refuses a folder
that already holds any `*.fountainproject` (one project per folder, I-P1; `projectExists`) and a name that is empty
after trimming or not a valid collection folder name (`invalidName`: no `/`, no NUL, no leading dot, the folder name
at most 255 units). The name is trimmed; the folder carries it as typed, the manifest as the sanitiser reads it
(collapsed spaces, at most 120 units).

**Discovery** (`ProjectLocator.find(forScript:)`). Starting from the folder of the script (resolved with
`resolvingSymlinksInPath` once, at the start; the walk itself never follows a link), each ancestor is listed for its
child DIRECTORIES (a symlink never counts, a plain file named `*.fountainproject` neither) whose name ends in
`.fountainproject` (case-insensitive); Core's `ProjectLocator.locate` decides: nearest wins, two in one folder is
`ambiguous` (folder and names, the walk stops there), none is `loose`. The chain stops after the user's home
directory (home included, nothing above it: a project above home is never found) or at the root of the script's volume,
whichever comes first. `home` is a parameter (default: the real one) for tests.

**Scanner** (`ProjectScanner.scan(root:)`). `FileManager.enumerator` without following symlinks produces
`ProjectEntry` values (symlink from the file attributes, `isPackage` and `isHidden` from the resource values) and
Core's `ProjectMembership.resolve` decides, alone. The walk skips the descent into what Core excludes anyway
(symlinks, hidden entries, packages, `*.fountainstudio`, `*.fountainproject`, a subfolder holding a project of its
own, whose project folder is still listed so that Core sees the nesting); `prune: false` lists everything, and a test
holds that both give the same members and the same exclusion report.

## Speech settings and audio cache (outside the companion folders)

`UserDefaults` key `speech.config`, JSON text, no key in it: `provider` (`mistral`), `models` (`{ provider: model }`, absent = the
provider's default), `localAddress` (`http://localhost:8080`), `actParentheticals` (true), `firstUseAnswered` (false),
`dialogueOnly` (false), `stopAtSceneEnd` (false), `announceNames` (false), `speed` (1; one of 0.8, 1, 1.25, 1.5),
`localKeyOrigin` (only for a speech key still in the account `speech.local`, which did not name its address; never set anew).
A wrong value reads as the default.

Keys are in the Keychain: `helpers.<provider>` and `speech.<provider>`; for a server whose address the author chooses,
`helpers.local|<origin>`, `helpers.ollama|<origin>` and `speech.local|<origin>` (`<origin>` = `scheme://host:port`).
`UserDefaults` `ai.config.keysToBind` (`{ provider: origin }`): keys still to move from `helpers.<provider>` to the account of
that origin.

ChatGPT sign-in, same Keychain service, JSON text. `chatgpt.session` (removed at sign-out): `clientID`, `subject`, `email`,
`idToken`, `accessToken`, `refreshToken`, `expiresAt` (seconds since 1970), `scopes`. `chatgpt.registration` (kept): `hostID`
(`urn:uuid:…`), `clientID`, `subject`, `email`. `UserDefaults`: `ai.openai.access` (`plan` / `key` / `none`; absent = `key`
when a key is stored), `ai.openai.planModel`, `ai.openai.planModels` (JSON data, `[{slug, name}]`), `ai.chatgpt.welcomeShown`.

`~/Library/Caches/<bundle id>/ReadAloud/`: one audio file (WAV or MP3, no extension) per clip, named by the SHA-256 of what it
depends on (provider, model, voice, text, cues, language, and for a local server its origin); disposable, at most 500 MB, the least recently used removed first.

## Electron inventory

Every field of the Electron companions and where it lands (the importer, `ElectronImport.swift`, maps
them; the report must be empty for every row below).

| Electron item | Field | Destination |
|---|---|---|
| `script.fountain.appdata.json` | `version` | `script.json` `format` |
| | `sidebar.{visible,activeTab,width,filter,showSynopses}` | `view.sidebar.*` |
| | `preview.{visible,width,syncScroll,activeTab}` | `view.preview.*` |
| | `timeline.{visible,uniformWidth,colorMode,zoom}` | `view.timeline.*` |
| | `corkboard.{visible,colorMode,cardWidth}` | `view.corkboard.*` |
| | `revision.snapshotId` | `revision.versionId` |
| | `revision.lockedAt`, `revision.colour` | `revision.lockedAt`, `revision.colour` |
| | `rewrite.{lastTone,customStyle}` | `assistant.rewrite.*` |
| | `inconsistencies.{items,analyzedAt}` (+ every finding field) | `assistant.inconsistencies.*` |
| | `voiceConsistency[name].{items,analyzedAt}` | `assistant.voiceConsistency[name].*` |
| | `repetitions.{items,analyzedAt}` | `assistant.repetitions.*` |
| `script.fountain.bible.json` | `version` | `bible.json` `format` |
| | `entries[].{id,kind,name,aliases,fields,draftedAt,updatedAt}` | same names |
| | `entries[].image` (`<id>.webp`) | `entries[].image`, same file name |
| `script.fountain.bible.images/<id>.webp` | the picture | `bible/<id>.webp` (copied, never rewritten) |
| `script.fountain.snapshots/index.json` | `version` | `versions/index.json` `format` |
| | `snapshots[].id`, `.name` | `versions[].id`, `.name` |
| | `snapshots[].createdAt` | `versions[].date` |
| | `snapshots[].byteLength` `lineCount` `sceneCount` | `versions[].stats.bytes` `lines` `scenes` |
| | the file name (derived: stamp, slug, id) | `versions[].file`, same name |
| `script.fountain.snapshots/<name>.fountain` | the version text | `versions/<name>.fountain` (copied) |
| `script.fountain.snapshots/index.json.damaged` | forensic copy | not imported (stays beside the old files) |
| `script.fountain.bak`, `.bak2` … | save backups | not imported: `backups/` starts empty and is the Store's (Step 4b) |
| `settings.json` (app-wide) | preferences | not a companion: `UserDefaults` (D7) |

**Result: every field of the Electron companion models has a destination in D12; no STOP.** Two
placements are choices of this step, within the field-level latitude of D12: the assistant's memory
(`rewrite`, findings, voice analyses, repetitions) sits in `script.json` under `assistant`, and the WebP
extension is accepted for portraits (D12 amended 2026-11-29: imported Electron portraits are kept as they are).

What the importer cannot carry is listed in `ImportReport` (it is empty when nothing is lost): unreadable
files, unknown fields of the old files (the Electron sanitizers drop them), bible sheets, findings and
versions the old sanitizer dropped, aliases dropped, picture references that are not `<id>.webp`,
pictures or version files missing or unlisted, and a revision lock pointing at a version that was not
imported.

## The import on open (Step 4b)

`ElectronMigration` (one isolated file in `FountainStore`). When `<script>.fountainstudio` does not exist and at
least one of `.appdata.json`, `.bible.json`, `.bible.images/`, `.snapshots/` exists beside the script, the
document runs `ElectronImport` on their text and file names, builds the whole new folder under a hidden temporary
name (`.<id>.importing`) and renames it into place: a failed or killed import leaves no half folder and the next
open imports again. Pictures and version texts are copied byte for byte (regular files only, never a link;
imported pictures are not subject to the 2 MB cap of new ones). The old files are never modified, moved or
deleted, and are no longer read once the folder exists. The status bar says what was imported (sheets, versions);
when the `ImportReport` is not empty a sheet lists it (one line per item, the kind in words and the path/id).
An import that produces nothing to write (no readable file) creates no folder and reports each time.
The Electron userData folder holds no companion: `settings.json` and the AI profiles are application preferences
(Step 10), `autosave/` is the Electron crash-recovery record of unsaved tabs; none is imported.
