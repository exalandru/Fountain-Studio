# Parity quirks

Behaviours of the frozen TypeScript domain that look wrong but are **replicated** in Swift so the
parity tests (I1) hold. Fixing one is an owner decision: change Swift, drop the parity check for
that case, record it here as fixed.

| # | Module | Behaviour | Fixture | Status |
|---|---|---|---|---|
| Q1 | lexer | Blank lines before a title page: `startsWithTitlePage` skips them, but the first blank line closes the title page, so `Title: X` becomes action. | `title-late` | replicated |
| Q2 | lexer | Lines split on `\n` only; the regexps' `.` rejects `\r`, U+2028, U+2029. A title key containing U+2028 ends the title page; `# Section\rwith CR` falls through to action. | `title-edge`, `quirks-body` | replicated |
| Q3 | parse | Duplicate title-page key: first position kept, last value wins. | `title-edge` | replicated |
| Q4 | inline | `inlineForGroup` looks up the masked line in the unmasked source with `indexOf`; when a note was masked out of a dialogue line the span may fall back to `line.from` (offset off by the stripped indent). Suspected, not proven. | — | replicated |
| Q5 | parse | Location `mixed` counts only `INT` and `EXT`; `INT/EXT` scenes never set it. | — | replicated |
| Q6 | lexer | `==` lexes as a synopsis with text `=`; `#hashtag` lexes as a section. | `quirks-body` | replicated |
| Q7 | pagination | `wrapLine` finds the cut with `String.search` (a UTF-16 index) and then slices `Array.from(rest)` with it (a code point index): a line holding non-BMP characters is cut too late, by one position per astral character before the cut. | `pagination-edge` | replicated |
| Q8 | revision | Lettering reads a declared number with `Number(...)`: `1.0`, `0x10`, `1e3`, `007`, `  7 ` are integers (`1e3` pushes the following unnumbered scenes to 1001); `1_000`, `A5`, `Infinity` are not. | `numbering-edge` | replicated |
| Q9 | revision | Above 2^53 `highest++` no longer advances: unnumbered scenes after `#9007199254740993#` read `9007199254740992`, printed like `String(number)` (Swift: `jsNumberString`). | `numbering-edge` | replicated |
| Q10 | stats, repetition | Ties are broken with `String.localeCompare` (ICU, locale of the host that runs the oracle) and phrases are lower-cased with `toLocaleLowerCase`. Swift uses ICU collation in `en_US` (checked on 3 025 mixed pairs against Node 25 / ICU 77) and the default case mapping plus the final-sigma rule. An oracle host in another locale would change the goldens. | `repetition-edge` | replicated |
| Q11 | appdata | The analysis time `analyzedAt` is checked with `Number.isFinite` for the two global analyses but only `typeof === 'number'` for a character's voice analysis, so `1e999` reads as Infinity there. Serialised, Infinity is `null`: Swift reads it as absent for all three, which cannot be told apart from the file. | `electron-appdata-infinite-numbers` | replicated (equivalent) |
| Q12 | appdata | A voice-analysis entry named `__proto__` is assigned with `result.voiceConsistency[name] = ...`, which sets a prototype instead of a key: the entry is lost. `constructor`, `toString` are kept. | `electron-appdata-voices-proto` | replicated |
| Q13 | bible | `parseBible` adds an entry's id to the seen set before checking its kind and name: an invalid entry hides a later valid entry with the same id. | `electron-bible-duplicates` | replicated |
| Q14 | appdata | The 300-entry limit of `voiceConsistency` is applied to `Object.entries`, which lists integer-like keys first in numeric order whatever the file order: names such as `7` or `100000` push named characters out. `007` and `4294967295` are not indexes. | `electron-appdata-voices-numeric-order` | replicated |
| Q15 | appdata | `typeof x === 'object'` accepts arrays: `sidebar: []` is an empty section, `voiceConsistency: [a, b]` yields entries `0`, `1`. | `electron-appdata-not-objects`, `-voices-array` | replicated |
| Q16 | all sanitizers | `slice(0, n)` counts UTF-16 units and can cut a surrogate pair, leaving a lone surrogate in the string (and `\ud83d` in the JSON written). A Swift `String` cannot hold it: the cut reads back as U+FFFD. | — (no fixture cuts an astral character) | not replicated; documented limit |
| Q17 | rewrite contract | `PLAN RAPPROCH[ÉE]` is followed by `\b`, and `É` is not an ASCII word character: `Plan rapproché` at the end of a line or before a space is not seen as a camera line (`Plan rapprochée…` is). | `ai-response-rewrite-camera-rapproche-*`, `ai-contract` | replicated |
| Q18 | snapshots | `sanitizeSnapshotName` trims, then cuts to 120 units: a name cut after a space keeps that trailing space (the emptiness check also runs after the cut). | `electron-snapshots-names` | replicated |
| Q19 | snapshots | A version file name embeds the *local* time of the machine that wrote it (minute precision): the same version has another name in another zone, and a stamp inside a DST gap, an impossible date or a year below 100 is not a valid identity. `createdAtFromSnapshotStamp` accepts the first occurrence of a repeated hour. | `electron-snapshot-names` (4 zones), `electron-snapshots-dst` | replicated |

Unicode tables: Swift's runtime and Node (Unicode 16.0, ICU 77.1) disagree on 4 728 scalars for
case and diacritic predicates — 4 685 unassigned in Unicode 16, 43 property changes; none in
common Latin, Greek or Cyrillic text. Not covered by the goldens.
