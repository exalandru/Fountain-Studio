# Companion folder format

Status: format 1. Implemented in `FountainCore` (`ProjectFile.swift`, `BibleFile.swift`,
`VersionsIndex.swift`, `JSON.swift`, `CompanionSupport.swift`); read and written on disk by
`FountainStore` (Step 4b: `CompanionStore`, `BackupChain`, `DocumentSaver`, `ElectronMigration`; Step 8b: `VersionStore`). Decision: D12 (`ARCHITECTURE.md`, Decisions).

Everything the app adds to a screenplay lives in one folder beside it:

    The Last Signal.fountain               plain Fountain, the only authority for script content
    The Last Signal.fountainstudio/
      project.json      per-script state: view, revision, assistant memory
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
consistent folder): plain files (portraits, version texts) -> `versions/index.json` -> `bible.json` -> `project.json`
-> removals. When a version is dropped, the index is first written with old + new entries and rewritten without the
dropped ones after `project.json` (an old project may still lock on it).

**Order of one save** (decision point, see ARCHITECTURE.md, Documents): previous text copied to
`backups/.backup-pending` -> companions -> text published (NSDocument) -> backup chain rotated.

**Newer major `format`** in any of the three files: the whole companion folder is read-only (nothing is written
into it, not the JSON, not the backups), a localized message says so, and edits of companion data are refused with
`DocumentError.companionsReadOnly`. FORMAT.md did not say whether the *text* stays editable; the implementation
leaves it editable (the script is the author's, invariant I2; nothing of the folder is touched). Owner to confirm.

**Damaged file** (not JSON, no `format`, a `versions/index.json` without `versions`): read as the default; the first
write over `project.json` / `bible.json` first keeps the unreadable bytes once in `<file>.damaged` (never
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

**External edits** of `project.json`, `bible.json`, `versions/index.json`: compared by bytes with what was loaded
or written; unedited companions reload silently, with pending changes the author is asked once per disk version.
Delivered by a file presenter on the folder (coordinated writes), when the app becomes active, and before a save.

## Rules common to the three JSON files

- UTF-8, no BOM. English, camelCase names. Every file is a JSON object.
- **`format`**: an integer major version, `1` today. Required.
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

## `project.json`

```json
{
  "format": 1,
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
  }
}
```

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
`project.json` with the next companion change (a sheet, a portrait, ...) or with a save into an existing folder.
Switching a view mode never creates the folder and never marks an untouched script as edited; with the folder
present it is a companion change like any other (the document becomes "edited" and autosaves it).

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
`project.json` `revision.versionId` cannot be deleted until the script is unlocked. While the index is damaged none of these runs. An index written
by a newer format is refused, never repaired.

### The production revision (Step 8b)

`project.json` `revision` is `{ versionId, lockedAt, colour }` as above. Lock sets `versionId` to a new version of the NUMBERED text, `lockedAt` to its
date and `colour` to `blue`. Issue takes a new version (`<Colour> revision`), makes it the locked draft and moves `colour` to the next one (blue, pink,
yellow, green, goldenrod, buff, salmon, cherry, blue). Unlock clears `versionId` and `lockedAt` and keeps `colour`. The marks and the locked page
starts are never stored: they are computed from the locked draft and the text. When `versionId` does not resolve (damaged index, missing file) the
script reads as unlocked and nothing is overwritten.

## Electron inventory

Every field of the Electron companions and where it lands (the importer, `ElectronImport.swift`, maps
them; the report must be empty for every row below).

| Electron item | Field | Destination |
|---|---|---|
| `script.fountain.appdata.json` | `version` | `project.json` `format` |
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
(`rewrite`, findings, voice analyses, repetitions) sits in `project.json` under `assistant`, and the WebP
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
