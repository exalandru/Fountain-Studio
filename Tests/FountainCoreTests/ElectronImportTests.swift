import Foundation
import Testing

import FountainCore

// Step 2b, part B. The old (Electron) files are sanitised by the frozen TypeScript in the oracle;
// the Swift readers must produce the same model field by field (I1), and the pure importer then
// maps it to the companion folder (I6) — by explicit expectations.

// MARK: Old model -> golden shape

private func json(_ s: SidebarState) -> JValue {
    obj([
        ("visible", .bool(s.visible)), ("activeTab", .string(s.activeTab.rawValue)),
        ("width", num(s.width)), ("filter", .string(s.filter)), ("showSynopses", .bool(s.showSynopses)),
    ])
}

private func json(_ s: PreviewState) -> JValue {
    obj([
        ("visible", .bool(s.visible)), ("width", num(s.width)), ("syncScroll", .bool(s.syncScroll)),
        ("activeTab", .string(s.activeTab.rawValue)),
    ])
}

private func json(_ s: TimelineState) -> JValue {
    obj([
        ("visible", .bool(s.visible)), ("uniformWidth", .bool(s.uniformWidth)),
        ("colorMode", .string(s.colorMode.rawValue)), ("zoom", .number(s.zoom)),
    ])
}

private func json(_ s: CorkboardState) -> JValue {
    obj([
        ("visible", .bool(s.visible)), ("colorMode", .string(s.colorMode.rawValue)),
        ("cardWidth", num(s.cardWidth)),
    ])
}

func json(_ f: Finding) -> JValue {
    obj([
        ("id", .string(f.id)), ("type", .string(f.type.rawValue)), ("severity", .string(f.severity.rawValue)),
        ("description", .string(f.description)), ("suggestion", .string(f.suggestion)),
        ("status", .string(f.status.rawValue)),
        (
            "references",
            .array(
                f.references.map {
                    obj([
                        ("sceneNumber", .string($0.sceneNumber)), ("heading", .string($0.heading)),
                        ("quote", .string($0.quote)),
                    ])
                })
        ),
    ])
}

private func json(_ s: FindingsState) -> JValue {
    obj([("items", .array(s.items.map(json))), ("analyzedAt", optNum(s.analyzedAt))])
}

func json(_ old: ElectronAppData) -> JValue {
    obj([
        ("version", num(1)), ("sidebar", json(old.sidebar)), ("preview", json(old.preview)),
        ("timeline", json(old.timeline)), ("corkboard", json(old.corkboard)),
        (
            "revision",
            obj([
                ("snapshotId", optStr(old.revision.snapshotId)), ("lockedAt", optNum(old.revision.lockedAt)),
                ("colour", .string(old.revision.colour.rawValue)),
            ])
        ),
        (
            "rewrite",
            obj([("lastTone", .string(old.rewrite.lastTone.rawValue)), ("customStyle", .string(old.rewrite.customStyle))])
        ),
        ("inconsistencies", json(old.inconsistencies)),
        (
            "voiceConsistency",
            .object(
                old.voiceConsistency.entries.map { ($0.key, json($0.value)) }.sorted { utf16Less($0.0, $1.0) })
        ),
        ("repetitions", json(old.repetitions)),
    ])
}

func json(_ entry: BibleEntry) -> JValue {
    obj([
        ("id", .string(entry.id)), ("kind", .string(entry.kind.rawValue)), ("name", .string(entry.name)),
        ("aliases", .array(entry.aliases.map { .string($0) })), ("image", optStr(entry.image)),
        (
            "fields",
            .object(entry.fields.entries.map { ($0.key, JValue.string($0.value)) }.sorted { utf16Less($0.0, $1.0) })
        ),
        ("draftedAt", optNum(entry.draftedAt)), ("updatedAt", .number(entry.updatedAt)),
    ])
}

func json(_ bible: ElectronBible) -> JValue {
    bible.isValid ? obj([("version", num(1)), ("entries", .array(bible.entries.map(json)))]) : emptyBible
}

private let emptyBible = obj([("version", num(1)), ("entries", .array([]))])

func json(_ meta: ElectronSnapshotMeta) -> JValue {
    obj([
        ("id", .string(meta.id)), ("name", .string(meta.name)), ("createdAt", .number(meta.createdAt)),
        ("byteLength", .number(meta.byteLength)), ("lineCount", .number(meta.lineCount)),
        ("sceneCount", .number(meta.sceneCount)),
    ])
}

func json(_ index: ElectronSnapshotIndex) -> JValue {
    switch index {
    case .ok(let metas):
        return obj([
            ("status", .string("ok")),
            ("index", obj([("version", num(1)), ("snapshots", .array(metas.map(json)))])),
        ])
    case .unreadable: return obj([("status", .string("unreadable"))])
    case .invalidSchema: return obj([("status", .string("invalidSchema"))])
    }
}

// MARK: Parity

@Suite struct ElectronSanitizerParityTests {
    static let appdata = CompanionResources.names("json", in: "electron", "appdata")
    static let bible = CompanionResources.names("json", in: "electron", "bible")
    static let snapshots = CompanionResources.names("json", in: "electron", "snapshots")

    @Test(arguments: appdata) func appdataMatchesTypeScript(_ name: String) throws {
        let text = try CompanionResources.text("electron", "appdata", file: "\(name).json")
        let golden = try CompanionResources.golden("electron-appdata-\(name).sanitized")
        let parsed = ElectronAppData.parse(text)
        expectNoDifference(try #require(golden["model"]), parsed.map(json) ?? .null, "appdata/\(name)")
    }

    @Test(arguments: bible) func bibleMatchesTypeScript(_ name: String) throws {
        let text = try CompanionResources.text("electron", "bible", file: "\(name).json")
        let golden = try CompanionResources.golden("electron-bible-\(name).sanitized")
        expectNoDifference(try #require(golden["model"]), json(ElectronBible.parse(text)), "bible/\(name)")
    }

    @Test(arguments: snapshots) func snapshotIndexMatchesTypeScript(_ name: String) throws {
        let text = try CompanionResources.text("electron", "snapshots", file: "\(name).json")
        let golden = try CompanionResources.golden("electron-snapshots-\(name).sanitized")
        let interpreted = ElectronSnapshotIndex.interpret(text)
        expectNoDifference(try #require(golden["model"]), json(interpreted), "snapshots/\(name)")

        // The file name every snapshot has in each zone: this is what finds its file on import.
        guard case .ok(let metas) = interpreted else { return }
        let expected = try #require(golden["fileNames"])
        for identifier in ["UTC", "Europe/Paris", "America/New_York", "Pacific/Auckland"] {
            let naming = VersionNaming.electron(timeZone: TimeZoneBox.zone(identifier))
            let actual = JValue.array(
                metas.map { .string(naming.fileName(id: $0.id, name: $0.name, createdAt: $0.createdAt)) })
            expectNoDifference(try #require(expected[identifier]), actual, "snapshots/\(name) \(identifier)")
        }
    }

    /// File names: slugs, stamps (impossible dates, DST gap and fold), and the identity a name proves.
    @Test(arguments: ["UTC", "Europe/Paris", "America/New_York", "Pacific/Auckland"])
    func fileNamingMatchesTypeScript(_ identifier: String) throws {
        let golden = try CompanionResources.golden("electron-snapshot-names.names")
        let naming = VersionNaming.electron(timeZone: TimeZoneBox.zone(identifier))
        let zones = try #require(golden["zones"]?[identifier])

        for (index, entry) in try #require(zones["names"]?.arrayValue).enumerated() {
            let name = try #require(entry["name"]?.stringValue)
            #expect(naming.slug(name).utf16.elementsEqual(try #require(entry["slug"]?.stringValue).utf16), "slug of \(name)")
            #expect(
                sanitizeVersionName(.string(name), fallback: "Défaut").utf16.elementsEqual(
                    try #require(entry["sanitized"]?.stringValue).utf16), "sanitized \(name)")
            let fileName = naming.fileName(id: "snap-\(index)", name: name, createdAt: 1_770_000_000_000 + Double(index) * 86_400_000)
            #expect(fileName.utf16.elementsEqual(try #require(entry["fileName"]?.stringValue).utf16), "file name of \(name)")
        }
        for entry in try #require(zones["stamps"]?.arrayValue) {
            let stamp = try #require(entry["stamp"]?.stringValue)
            let expected = entry["createdAt"]?.numberValue
            #expect(naming.createdAt(fromStamp: stamp) == expected, "createdAt(fromStamp: \(stamp)) in \(identifier)")
        }
        for entry in try #require(zones["createdAts"]?.arrayValue) {
            let createdAt = try #require(entry["createdAt"]?.numberValue)
            #expect(naming.stamp(createdAt) == entry["stamp"]?.stringValue, "stamp(\(createdAt)) in \(identifier)")
        }
        for entry in try #require(golden["parsed"]?[identifier]?.arrayValue) {
            let fileName = try #require(entry["fileName"]?.stringValue)
            let parsed = naming.parse(fileName: fileName)
            let expected = try #require(entry["parsed"])
            let actual: JValue =
                parsed.map { obj([("id", .string($0.id)), ("name", .string($0.name)), ("createdAt", .number($0.createdAt))]) }
                ?? .null
            expectNoDifference(expected, actual, "parse(\(fileName)) in \(identifier)")
        }
    }

    @Test func fallbackSlugOfTheElectronBuildIsFrench() throws {
        let golden = try CompanionResources.golden("electron-snapshot-names.names")
        #expect(try #require(golden["slugFallback"]?.stringValue) == VersionNaming.electron().slug("???"))
        #expect(VersionNaming().slug("???") == "version")
    }
}

// MARK: Mapping

@Suite struct ElectronImportMappingTests {
    private let appdataText = """
        {"version":1,
         "sidebar":{"visible":false,"activeTab":"characters","width":300,"filter":"garage","showSynopses":false},
         "preview":{"visible":false,"width":400,"syncScroll":true,"activeTab":"syntax"},
         "timeline":{"visible":false,"uniformWidth":true,"colorMode":"timeOfDay","zoom":1.7},
         "corkboard":{"visible":true,"colorMode":"none","cardWidth":320},
         "revision":{"snapshotId":"snap-3","lockedAt":1700000000000,"colour":"pink"},
         "rewrite":{"lastTone":"custom","customStyle":"Sec"},
         "inconsistencies":{"analyzedAt":42,"items":[{"id":"f1","type":"continuity","severity":"minor","description":"d","suggestion":"s","status":"resolved","references":[{"sceneNumber":"2","heading":"INT. BAR - NUIT","quote":"q"}]}]},
         "voiceConsistency":{"ALICE":{"analyzedAt":12,"items":[{"id":"v1","type":"voice","severity":"major","description":"v","references":[]}]}},
         "repetitions":{"analyzedAt":7,"items":[{"id":"r1","type":"repetition","severity":"info","description":"r","status":"ignored"}]}}
        """

    private let bibleText = """
        {"version":1,"entries":[
          {"id":"bib-a","kind":"character","name":"ALICE","aliases":["LA FILLE"],"image":"bib-a.webp","fields":{"role":"Lead","wants":"Out"},"draftedAt":5,"updatedAt":9},
          {"id":"bib-b","kind":"location","name":"MÉGALOPOLE","aliases":[],"image":null,"fields":{"history":"Old"},"draftedAt":null,"updatedAt":1}]}
        """

    private let snapshotsText = """
        {"version":1,"snapshots":[
          {"id":"snap-3","name":"Version producteur","createdAt":1785000000000,"byteLength":2048,"lineCount":80,"sceneCount":6},
          {"id":"snap-1","name":"Avant l’acte III","createdAt":1770000000000,"byteLength":1024,"lineCount":42,"sceneCount":3}]}
        """

    private func naming(_ zone: String = "UTC") -> VersionNaming { .electron(timeZone: TimeZoneBox.zone(zone)) }

    @Test func everyAppdataFieldHasADestinationAndNothingIsReported() throws {
        let result = ElectronImport.run(ElectronCompanions(appdata: appdataText, snapshotsIndex: snapshotsText, versionFiles: filesOf(snapshotsText), timeZone: TimeZoneBox.zone("UTC")))
        let project = try #require(result.project)
        #expect(project.view.sidebar.visible == false)
        #expect(project.view.sidebar.activeTab == .characters)
        #expect(project.view.sidebar.width == 300)
        #expect(project.view.sidebar.filter == "garage")
        #expect(project.view.sidebar.showSynopses == false)
        #expect(project.view.preview.visible == false)
        #expect(project.view.preview.width == 400)
        #expect(project.view.preview.syncScroll == true)
        #expect(project.view.preview.activeTab == .syntax)
        #expect(project.view.timeline.visible == false)
        #expect(project.view.timeline.uniformWidth == true)
        #expect(project.view.timeline.colorMode == .timeOfDay)
        #expect(project.view.timeline.zoom == 1.7)
        #expect(project.view.corkboard.visible == true)
        #expect(project.view.corkboard.colorMode == .none)
        #expect(project.view.corkboard.cardWidth == 320)
        #expect(project.revision.versionId == "snap-3")
        #expect(project.revision.lockedAt == 1_700_000_000_000)
        #expect(project.revision.colour == .pink)
        #expect(project.assistant.rewrite.lastTone == .custom)
        #expect(project.assistant.rewrite.customStyle == "Sec")
        #expect(project.assistant.inconsistencies.analyzedAt == 42)
        #expect(project.assistant.inconsistencies.items.map(\.id) == ["f1"])
        #expect(project.assistant.inconsistencies.items[0].status == .resolved)
        #expect(project.assistant.inconsistencies.items[0].references == [FindingReference(sceneNumber: "2", heading: "INT. BAR - NUIT", quote: "q")])
        #expect(project.assistant.voiceConsistency["ALICE"]?.analyzedAt == 12)
        #expect(project.assistant.voiceConsistency["ALICE"]?.items.first?.type == .voice)
        #expect(project.assistant.repetitions.analyzedAt == 7)
        #expect(project.assistant.repetitions.items.first?.status == .ignored)
        #expect(result.report.isEmpty, "report: \(result.report.items)")
    }

    @Test func importedProjectSurvivesTheNewFormat() throws {
        let project = try #require(ElectronImport.run(ElectronCompanions(appdata: appdataText)).project)
        #expect(try ProjectFile(decoding: project.encoded()) == project)
    }

    @Test func bibleSheetsKeepEveryFieldAndPicturesKeepTheirName() throws {
        let result = ElectronImport.run(ElectronCompanions(bible: bibleText, bibleImageFiles: ["bib-a.webp"]))
        let bible = try #require(result.bible)
        #expect(bible.entries.count == 2)
        let alice = bible.entries[0]
        #expect(alice.id == "bib-a" && alice.kind == .character && alice.name == "ALICE")
        #expect(alice.aliases == ["LA FILLE"])
        #expect(alice.image == "bib-a.webp")
        #expect(alice.fields["role"] == "Lead" && alice.fields["wants"] == "Out")
        #expect(alice.draftedAt == 5 && alice.updatedAt == 9)
        #expect(bible.entries[1].fields["history"] == "Old")
        #expect(bible.entries[1].image == nil)
        #expect(result.copies == [ImportFileCopy(kind: .biblePicture, from: "bib-a.webp", to: "bib-a.webp")])
        #expect(result.report.isEmpty, "report: \(result.report.items)")
        #expect(try BibleFile(decoding: bible.encoded()) == bible)
    }

    @Test func versionsKeepTheirFilesNamesDatesAndStats() throws {
        let zone = TimeZoneBox.zone("Europe/Paris")
        let names = [
            "20260725-1920-version-producteur-snap-3.fountain",
            "20260202-0340-avant-l-acte-iii-snap-1.fountain",
        ]
        let result = ElectronImport.run(
            ElectronCompanions(snapshotsIndex: snapshotsText, versionFiles: names + ["index.json"], timeZone: zone))
        let index = try #require(result.versions)
        #expect(index.versions.map(\.file) == names)
        #expect(index.versions.map(\.id) == ["snap-3", "snap-1"])
        #expect(index.versions.map(\.name) == ["Version producteur", "Avant l’acte III"])
        #expect(index.versions.map(\.date) == [1_785_000_000_000, 1_770_000_000_000])
        #expect(index.versions[0].stats == VersionStats(bytes: 2048, lines: 80, scenes: 6))
        #expect(index.versions[1].stats == VersionStats(bytes: 1024, lines: 42, scenes: 3))
        #expect(result.copies.map(\.from) == names)
        #expect(result.copies.allSatisfy { $0.kind == .versionFile && $0.from == $0.to })
        #expect(result.report.isEmpty, "report: \(result.report.items)")
        #expect(try VersionsIndex(decoding: index.encoded()) == index)
    }

    private func filesOf(_ text: String) -> [String] {
        guard case .ok(let metas) = ElectronSnapshotIndex.interpret(text) else { return [] }
        return metas.map { naming().fileName(id: $0.id, name: $0.name, createdAt: $0.createdAt) }
    }

    @Test func fileNamesFollowTheZoneOfTheElectronBuild() throws {
        let utc = ElectronImport.versions(from: try oneMeta(), timeZone: TimeZoneBox.zone("UTC"))
        let paris = ElectronImport.versions(from: try oneMeta(), timeZone: TimeZoneBox.zone("Europe/Paris"))
        #expect(utc.versions[0].file == "20261231-2359-fin-d-annee-snap-1.fountain")
        #expect(paris.versions[0].file == "20270101-0059-fin-d-annee-snap-1.fountain")
    }

    private func oneMeta() throws -> [ElectronSnapshotMeta] {
        [ElectronSnapshotMeta(id: "snap-1", name: "Fin d’année", createdAt: 1_798_761_540_000, byteLength: 1, lineCount: 2, sceneCount: 3)]
    }

    // MARK: Report

    @Test func whatIsNotCarriedOverIsListed() throws {
        let appdata = """
            {"version":1,"theme":"dark","sidebar":{"width":300,"mood":1},
             "revision":{"snapshotId":"snap-9","lockedAt":5,"colour":"blue","note":"x"},
             "inconsistencies":{"items":[{"id":"x","type":"bogus"},"junk"],"cursor":3},
             "voiceConsistency":{"BOB":{"items":[],"tag":"t"},"JOE":"nope"}}
            """
        let result = ElectronImport.run(ElectronCompanions(appdata: appdata, snapshotsIndex: snapshotsText))
        let report = result.report.items
        func has(_ kind: ImportReport.Kind, _ path: String, count: Int = 1) -> Bool {
            report.contains { $0.kind == kind && $0.path == path && $0.count == count }
        }
        #expect(has(.unknownField, "theme"))
        #expect(has(.unknownField, "sidebar.mood"))
        #expect(has(.unknownField, "revision.note"))
        #expect(has(.unknownField, "inconsistencies.cursor"))
        #expect(has(.unknownField, "voiceConsistency.BOB.tag"))
        #expect(has(.droppedEntries, "inconsistencies", count: 2))
        #expect(has(.droppedEntries, "voiceConsistency", count: 1))
        #expect(has(.danglingRevisionLock, "snap-9"))
        // The sanitised data is still imported.
        #expect(result.project?.view.sidebar.width == 300)
    }

    @Test func unreadableFilesAreReportedNotImported() {
        let result = ElectronImport.run(
            ElectronCompanions(appdata: "{", bible: "{\"version\":2,\"entries\":[]}", snapshotsIndex: "not json"))
        #expect(result.project == nil && result.bible == nil && result.versions == nil)
        #expect(result.report.items.map(\.kind) == [.unreadableFile, .unreadableFile, .unreadableFile])
        #expect(result.report.items.map(\.source) == [.appdata, .bible, .snapshots])
    }

    @Test func absentFilesAreNotAnError() {
        let result = ElectronImport.run(ElectronCompanions())
        #expect(result.project == nil && result.bible == nil && result.versions == nil)
        #expect(result.report.isEmpty && result.copies.isEmpty)
    }

    @Test func bibleDamageIsListed() throws {
        let text = """
            {"version":1,"surprise":1,"entries":[
              {"id":"bib-1","kind":"character","name":"A","image":"bib-1.webp","aliases":["A","B","B",3],"fields":{"role":"r","mood":"m"},"mood":"x"},
              {"id":"bib-2","kind":"character","name":"B","image":"bib-9.webp"},
              {"id":"bib-3","kind":"nonsense","name":"C"},
              {"id":"bib-4","kind":"object","name":"D","image":"bib-4.webp"}]}
            """
        let result = ElectronImport.run(ElectronCompanions(bible: text, bibleImageFiles: ["bib-1.webp", "stray.webp"]))
        let bible = try #require(result.bible)
        #expect(bible.entries.map(\.id) == ["bib-1", "bib-2", "bib-4"])
        #expect(bible.entries[0].aliases == ["B"])
        let report = result.report.items
        func has(_ kind: ImportReport.Kind, _ path: String, count: Int = 1) -> Bool {
            report.contains { $0.kind == kind && $0.path == path && $0.count == count }
        }
        #expect(has(.unknownField, "surprise"))
        #expect(has(.unknownField, "entries[0].mood"))
        #expect(has(.unknownField, "entries[0].fields.mood"))
        #expect(has(.droppedAliases, "bib-1", count: 3))
        #expect(has(.ignoredImage, "bib-2: bib-9.webp"))
        #expect(has(.droppedEntries, "entries"))
        #expect(has(.missingImage, "bib-4.webp"))
        #expect(has(.orphanImage, "stray.webp"))
        #expect(bible.entries[2].image == nil, "a picture that is not there is not referenced")
        #expect(result.copies == [ImportFileCopy(kind: .biblePicture, from: "bib-1.webp", to: "bib-1.webp")])
    }

    @Test func versionFilesMissingOrUnlistedAreReported() throws {
        let present = ["20260202-0340-avant-l-acte-iii-snap-1.fountain", "20260101-0000-stray-snap-77.fountain", "index.json", ".hidden.fountain"]
        let result = ElectronImport.run(
            ElectronCompanions(appdata: "{\"version\":1,\"revision\":{\"snapshotId\":\"snap-3\",\"colour\":\"blue\"}}", snapshotsIndex: snapshotsText, versionFiles: present, timeZone: TimeZoneBox.zone("Europe/Paris")))
        let index = try #require(result.versions)
        #expect(index.versions.map(\.id) == ["snap-1"])
        let report = result.report.items.map { "\($0.kind.rawValue):\($0.path)" }.sorted()
        #expect(
            report == [
                "danglingRevisionLock:snap-3", "missingVersionFile:20260725-1920-version-producteur-snap-3.fountain",
                "orphanVersionFile:20260101-0000-stray-snap-77.fountain",
            ])
    }

    @Test func aDamagedIndexStillListsTheFilesItLeavesBehind() {
        let result = ElectronImport.run(
            ElectronCompanions(snapshotsIndex: "{", versionFiles: ["20260101-0000-a-snap-1.fountain", "notes.txt"]))
        #expect(result.versions == nil)
        #expect(result.report.items.map(\.kind) == [.unreadableFile, .orphanVersionFile])
    }
}

/// Time zones by identifier, failing the test loudly when the host lacks one.
enum TimeZoneBox {
    static func zone(_ identifier: String) -> TimeZone {
        guard let zone = TimeZone(identifier: identifier) else { fatalError("no time zone \(identifier)") }
        return zone
    }
}
