# Goldens

Reference outputs of the frozen TypeScript domain (`src/shared`), consumed by the Swift parity
tests (invariant I1).

- Generated, from the repository root: `npx tsx scripts/oracle/dump.ts`. The script also
  rewrites `../Fixtures/*.fountain`.
- File name: `<fixture>.<module>.json` (`lexer`, `parse`, `inline`, more as modules are ported).
- Deterministic: sorted keys, no timestamps; two runs give identical bytes.
- Encoding: `Map` → `{"$map": [[key, value], …]}` in insertion order, `Set` → sorted `{"$set": […]}`.
  Offsets are UTF-16 code units (JavaScript string indices).
- **Never edited by hand.** A difference with the Swift output is fixed in Swift, or reported as a
  suspected TypeScript bug (`native/docs/PARITY-QUIRKS.md`) — never by changing a golden.
- Fixtures and goldens are byte-exact (`.gitattributes`: `-text`); CRLF and BOM are intentional.
