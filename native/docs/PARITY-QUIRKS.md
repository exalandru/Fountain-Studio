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

Unicode tables: Swift's runtime and Node (Unicode 16.0, ICU 77.1) disagree on 4 728 scalars for
case and diacritic predicates — 4 685 unassigned in Unicode 16, 43 property changes; none in
common Latin, Greek or Cyrillic text. Not covered by the goldens.
