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

Unicode tables: Swift's runtime and Node (Unicode 16.0, ICU 77.1) disagree on 4 728 scalars for
case and diacritic predicates — 4 685 unassigned in Unicode 16, 43 property changes; none in
common Latin, Greek or Cyrillic text. Not covered by the goldens.
