import Foundation
import Testing

import FountainCore

/// Invariant I1: the Swift domain equals the frozen TypeScript, field by field. The goldens
/// are produced by `npx tsx scripts/oracle/dump.ts`; a missing golden throws and fails.
@Suite struct GoldenParityTests {
    static let fixtures = Resources.fixtureNames

    private func check(_ fixture: String, _ module: String, _ actual: (String) -> JValue) throws {
        let source = try Resources.fixtureText(fixture)
        let expected = try Resources.golden(fixture, module)
        if let difference = firstDifference(expected, actual(source)) {
            Issue.record("\(fixture).\(module): first difference at \(difference)")
        }
    }

    @Test(arguments: fixtures) func lexerMatchesGolden(_ fixture: String) throws {
        try check(fixture, "lexer", lexerGolden)
    }

    @Test(arguments: fixtures) func parseMatchesGolden(_ fixture: String) throws {
        try check(fixture, "parse") { json(parseScreenplay($0)) }
    }

    @Test(arguments: fixtures) func inlineMatchesGolden(_ fixture: String) throws {
        try check(fixture, "inline", inlineGolden)
    }

    /// The comparison itself must be able to fail: a perturbed golden is reported with a path.
    @Test func comparisonDetectsADifference() throws {
        let expected = try Resources.golden("complet", "parse")
        guard case .object(var fields) = expected,
            let i = fields.firstIndex(where: { $0.0 == "scenes" })
        else {
            Issue.record("unexpected golden shape")
            return
        }
        fields[i].1 = .array([])
        let difference = firstDifference(expected, .object(fields))
        #expect(difference?.contains("$.scenes") == true)
    }

    /// NFC and NFD forms of the same text are different JSON strings for the comparison
    /// (Swift `==` would call them equal).
    @Test func comparisonIsCodeUnitExact() {
        let nfc = "\u{E9}"
        let nfd = "e\u{301}"
        #expect(nfc == nfd, "premise: Swift String equality is canonical equivalence")
        #expect(firstDifference(.string(nfc), .string(nfd)) != nil)
    }
}
