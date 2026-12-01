import Foundation
import Testing

import FountainCore

// Companion format 2 (plan step 2): `script.json` is `project.json` renamed, same schema. Format 1 still
// reads, everything is written as 2, the bible keeps its own major.

@Suite struct CompanionFormat2Tests {
    @Test func versionNumbers() {
        #expect(companionFormatVersion == 2)
        #expect(bibleFormatVersion == 1)
    }

    @Test func scriptFileReadsFormat1And2AndWritesFormat2() throws {
        let v1 = try ScriptFile(decoding: "{\"format\":1,\"view\":{\"sidebar\":{\"width\":333}},\"futureRoot\":true}")
        let v2 = try ScriptFile(decoding: "{\"format\":2,\"view\":{\"sidebar\":{\"width\":333}},\"futureRoot\":true}")
        #expect(v1 == v2 && v1.view.sidebar.width == 333)
        #expect(v1.encoded().contains("\"format\": 2") && v1.encoded().contains("futureRoot"))
        #expect(try ScriptFile(decoding: v1.encoded()) == v1)
        #expect(throws: CompanionError.newerFormat(3)) { try ScriptFile(decoding: "{\"format\":3}") }
    }

    @Test func versionsIndexReadsFormat1AndWritesFormat2() throws {
        let v1 = try VersionsIndex(decoding: "{\"format\":1,\"versions\":[]}")
        #expect(v1.encoded().contains("\"format\": 2"))
        #expect(try VersionsIndex(decoding: "{\"format\":2,\"versions\":[]}") == v1)
        #expect(throws: CompanionError.newerFormat(3)) { try VersionsIndex(decoding: "{\"format\":3,\"versions\":[]}") }
    }

    @Test func theBibleStaysAtFormat1() throws {
        #expect(BibleFile().encoded().contains("\"format\": 1"))
        #expect(throws: CompanionError.newerFormat(2)) { try BibleFile(decoding: "{\"format\":2,\"entries\":[]}") }
    }
}
