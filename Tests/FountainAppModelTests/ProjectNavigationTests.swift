import FountainCore
import Foundation
import Testing
@testable import FountainAppModel

/// Plan step 4, the pure parts: collection colours, the project popover model, the names of a new script / collection,
/// the window title, the Welcome grouping.
@Suite struct ProjectNavigationTests {
    // MARK: Collection colours

    @Test func theRootHasTheMainColourAndCollectionsTakeThePaletteInOrder() {
        #expect(CollectionPalette.main == 0xA78BFA)
        #expect(!CollectionPalette.palette.contains(CollectionPalette.main))
        #expect(CollectionPalette.palette.first == 0x2DD4BF, "the palette starts with --col-spin (teal)")
        let order = ["Spin-off", "Season 1", "Épisodes"]
        #expect(CollectionPalette.rgb(of: nil, in: order) == CollectionPalette.main)
        #expect(order.map { CollectionPalette.rgb(of: $0, in: order) } == Array(CollectionPalette.palette.prefix(3)))
        #expect(CollectionPalette.rgb(of: "Spin-off", in: order) == 0x2DD4BF, "the first collection is teal")
        #expect(CollectionPalette.rgb(of: "Not a member", in: order) == CollectionPalette.main)
    }

    @Test func noTwoCollectionsShareAColourUntilThePaletteIsUsedUpThenItWraps() {
        let names = (1...(CollectionPalette.palette.count * 2 + 1)).map { "Season \($0)" }
        let colours = names.map { CollectionPalette.rgb(of: $0, in: names) }
        #expect(Set(colours.prefix(CollectionPalette.palette.count)).count == CollectionPalette.palette.count)
        for (i, colour) in colours.enumerated() { #expect(colour == CollectionPalette.palette[i % CollectionPalette.palette.count]) }
        #expect(colours[CollectionPalette.palette.count] == colours[0], "wraps")
        #expect(CollectionPalette.rgb(at: 0) == CollectionPalette.palette[0] && CollectionPalette.rgb(at: -1) == CollectionPalette.palette.last)
    }

    @Test func theOrderIsTheFirstAppearanceOfEachCollectionAndTheRootIsNotOne() {
        let members: [String?] = [nil, "B", "B", "A", nil, "C", "A"]
        #expect(CollectionPalette.order(of: members) == ["B", "A", "C"])
        #expect(CollectionPalette.order(of: [String?]()) == [])
    }

        // MARK: Popover model

    static func script(_ path: String, pages: Int, text: String = "") -> ProjectIndexScript {
        var analysis = ScriptAnalysis(text: text)
        analysis.stats.pages = pages
        analysis.stats.minutes = pages
        return ProjectIndexScript(
            path: path, name: ProjectIndex.displayName(of: path), collection: ProjectPopoverModel.collection(ofPath: path), analysis: analysis)
    }

    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static var index: ProjectIndex {
        ProjectIndex(scripts: [
            script("The Last Signal.fountain", pages: 8),
            script("Spin-off/Static — Ep. 1.fountain", pages: 9),
            script("Spin-off/Static — Ep. 2.fountain", pages: 7),
            script("Spin-off/Static — Ep. 3.fountain", pages: 1),
        ])
    }

    @Test func theScriptsAreGroupedByCollectionRootFirstWithTheirFigures() {
        let current = "Spin-off/Static — Ep. 1.fountain"
        let model = ProjectPopoverModel(
            index: Self.index, projectName: "The Last Signal", currentPath: current,
            openPaths: [current],
            modified: [
                "The Last Signal.fountain": Self.now.addingTimeInterval(-2 * 3600),
                current: Self.now.addingTimeInterval(-5),
                "Spin-off/Static — Ep. 2.fountain": Self.now.addingTimeInterval(-26 * 3600),
            ],
            now: Self.now, locale: Locale(identifier: "en_US"))
        #expect(model.groups.map(\.collection) == [nil, "Spin-off"])
        #expect(model.groups.map(\.title) == [Loc.string("project.root.name"), "Spin-off"])
        #expect(model.groups.map(\.rows.count) == [1, 3])
        #expect(model.groups[0].colour == CollectionPalette.main)
        #expect(model.groups[1].colour == CollectionPalette.palette[0])
        #expect(model.groups[1].rows.map(\.name) == ["Static — Ep. 1", "Static — Ep. 2", "Static — Ep. 3"], "the index's order is kept")
        #expect(model.groups[1].rows.map(\.isCurrent) == [true, false, false])
        #expect(model.groups[1].rows.map(\.isOpen) == [true, false, false])
        #expect(model.groups[1].rows.map(\.pages) == [9, 7, 1])
        #expect(model.groups[1].rows.map(\.minutes) == [9, 7, 1])
        #expect(model.groups[1].rows.allSatisfy { $0.colour == model.groups[1].colour })
        #expect(model.groups[0].countText == Loc.count("project.popover.scripts", 1))
        #expect(model.groups[1].countText == Loc.count("project.popover.scripts", 3))
        // Status lines: open now + edited just now / yesterday / hours ago / unknown date.
        let ep1 = model.groups[1].rows[0], ep2 = model.groups[1].rows[1], ep3 = model.groups[1].rows[2]
        #expect(ep1.statusLine == Loc.string("project.popover.open") + " · " + Loc.format("project.popover.edited", Loc.string("project.popover.justNow")))
        #expect(ep2.editedText == "yesterday" && ep2.statusLine == Loc.format("project.popover.edited", "yesterday"))
        #expect(model.groups[0].rows[0].editedText == Loc.format("date.hoursAgo", 2))
        #expect(model.collectionOrder == ["Spin-off"])
        #expect(ep3.edited == nil && ep3.statusLine == "", "nothing known, nothing shown")
        #expect(model.targetCollection == "Spin-off" && model.targetTitle == "Spin-off")
    }

    @Test func aRootScriptTargetsTheRootAndTheDraftLineJoinsTheStatus() {
        let withDraft = Self.script("Main.fountain", pages: 3, text: "Title: Main\nDraft date: 1\nRevision: Draft 2\n\nINT. A - DAY\n\nHi.\n")
        let model = ProjectPopoverModel(
            index: ProjectIndex(scripts: [withDraft]), projectName: "P", currentPath: "Main.fountain", openPaths: [],
            modified: ["Main.fountain": Self.now.addingTimeInterval(-3 * 86_400)], now: Self.now, locale: Locale(identifier: "en_US"))
        #expect(model.targetCollection == nil && model.targetTitle == Loc.string("project.root.name"))
        let row = model.groups[0].rows[0]
        #expect(row.isCurrent && !row.isOpen)
        #expect(row.statusLine == (row.draft.isEmpty ? "" : row.draft + " · ") + Loc.format("project.popover.edited", row.editedText ?? ""))
    }

    @Test func aPathsCollectionIsItsFirstFolder() {
        #expect(ProjectPopoverModel.collection(ofPath: "a.fountain") == nil)
        #expect(ProjectPopoverModel.collection(ofPath: "Spin-off/a.fountain") == "Spin-off")
        #expect(ProjectPopoverModel.collection(ofPath: "Spin-off/deeper/a.fountain") == "Spin-off")
    }

    @Test func twoCollectionsInAProjectGetTwoColoursInTheMembershipOrder() {
        let index = ProjectIndex(scripts: [
            Self.script("Root.fountain", pages: 1), Self.script("Alpha/a.fountain", pages: 1), Self.script("Zeta/z.fountain", pages: 1)])
        let model = ProjectPopoverModel(index: index, projectName: "P", currentPath: nil, openPaths: [], modified: [:])
        #expect(model.groups.map(\.colour) == [CollectionPalette.main, CollectionPalette.palette[0], CollectionPalette.palette[1]])
        let welcome = WelcomeProject(root: URL(fileURLWithPath: "/w/P"), folderName: "P.fountainproject", name: "P", recents: [])
            .withMembers(members: index.scripts.map { ProjectMember(relativePath: $0.path, collection: $0.collection) }, modified: [:], rootTitle: "Main")
        #expect(welcome.collections.map(\.colour) == model.groups.map(\.colour), "the Welcome and the popover use the same function")
    }

    @MainActor @Test func theNavigatorBlocksColourIsTheOneOfThePopoverForThatScript() {
        let s = SessionModel()
        s.projectName = "P"
        s.projectIndex = ProjectIndex(scripts: [
            Self.script("Root.fountain", pages: 1), Self.script("Alpha/a.fountain", pages: 1), Self.script("Zeta/z.fountain", pages: 1)])
        s.projectScriptPath = "Root.fountain"
        #expect(s.projectCollectionColour == CollectionPalette.main)
        s.projectScriptPath = "Alpha/a.fountain"
        #expect(s.projectCollectionColour == CollectionPalette.palette[0])
        s.projectScriptPath = "Zeta/z.fountain"
        #expect(s.projectCollectionColour == CollectionPalette.palette[1])
    }

    // MARK: Relative dates

    static func relative(_ seconds: Double, _ id: String) -> String {
        RelativeDates.text(for: now.addingTimeInterval(-seconds), now: now, locale: Locale(identifier: id), calendar: Self.calendar)
    }
    static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    @Test func relativeDatesReadLikeTheMockup() {
        #expect(Self.relative(5, "en_US") == Loc.string("project.popover.justNow"))
        #expect(Self.relative(5 * 60, "en_US") == Loc.format("date.minutesAgo", 5))
        #expect(Self.relative(2 * 3600 + 10, "en_US") == Loc.format("date.hoursAgo", 2))
        #expect(Self.relative(26 * 3600, "en_US") == "yesterday")
        #expect(Self.relative(3 * 86_400, "en_US") == "3 days ago")
        #expect(Self.relative(7 * 86_400, "en_US") == "last week")
        #expect(Self.relative(20 * 86_400, "en_US") == "2 weeks ago")
        #expect(Self.relative(26 * 86_400, "fr_FR") == "il y a 3 semaines")
        #expect(Self.relative(3 * 86_400, "fr_FR") == "il y a 3 jours")
        #expect(Self.relative(26 * 3600, "fr_FR") == "hier")
    }

    /// Records what Foundation gives for each unit style (why the wording is mixed: none of them yields "2 h ago" AND "3 days ago").
    @Test func foundationsUnitStylesDoNotGiveTheMockupsWording() {
        let en = Locale(identifier: "en_US"), fr = Locale(identifier: "fr_FR")
        func text(_ style: RelativeDateTimeFormatter.UnitsStyle, _ locale: Locale, _ seconds: Double) -> String {
            let f = RelativeDateTimeFormatter()
            f.locale = locale; f.unitsStyle = style; f.dateTimeStyle = .named
            return f.localizedString(for: Self.now.addingTimeInterval(-seconds), relativeTo: Self.now)
        }
        #expect(text(.abbreviated, en, 7200) == "2h ago" && text(.short, en, 7200) == "2 hr. ago")
        #expect(text(.full, en, 3 * 86_400) == "3 days ago" && text(.full, en, 7 * 86_400) == "last week")
        #expect(text(.short, fr, 7200) == "il y a 2\u{a0}h" && text(.abbreviated, fr, 7200) == "-2 h")
    }

    @Test func olderThanFourWeeksNamesTheMonthAndTheYearWhenItIsNotThisOne() {
        // `now` is 2027-01-15 (UTC).
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cal = Self.calendar
        func at(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }
        #expect(cal.component(.year, from: now) == 2027)
        #expect(RelativeDates.text(for: at(2026, 12, 25), now: now, locale: Locale(identifier: "en_US"), calendar: cal) == "2 weeks ago")
        #expect(RelativeDates.text(for: at(2026, 10, 3), now: now, locale: Locale(identifier: "en_US"), calendar: cal) == "October 2026")
        #expect(RelativeDates.text(for: at(2026, 10, 3), now: now, locale: Locale(identifier: "fr_FR"), calendar: cal) == "octobre 2026")
        let march = at(2027, 3, 20)
        #expect(RelativeDates.text(for: at(2027, 1, 5), now: march, locale: Locale(identifier: "en_US"), calendar: cal) == "January")
        #expect(RelativeDates.text(for: at(2027, 1, 5), now: march, locale: Locale(identifier: "fr_FR"), calendar: cal) == "janvier")
    }

    // MARK: Titles

    @Test func theWindowTitleIsScriptDashProject() {
        #expect(ProjectTitles.windowTitle(script: "Static — Ep. 1", project: "The Last Signal") == "Static — Ep. 1 — The Last Signal")
        #expect(ProjectTitles.windowTitle(script: "complet", project: nil) == "complet")
        #expect(ProjectTitles.windowTitle(script: "complet", project: "") == "complet")
    }

    @MainActor @Test func theToolbarSubtitleLeadsWithTheCollectionOfAMember() {
        let s = SessionModel()
        let loose = s.subtitle
        #expect(loose == Loc.string("toolbar.saved"))
        s.projectName = "The Last Signal"
        s.projectScriptPath = "Spin-off/Ep. 1.fountain"
        #expect(s.projectCollection == "Spin-off")
        #expect(s.subtitle == "Spin-off · " + Loc.string("toolbar.saved"))
        s.projectScriptPath = "Root.fountain"
        #expect(s.projectCollection == nil && s.subtitle == loose)
    }

    // MARK: New script / collection names

    @Test func aScriptNameIsTrimmedAndKeepsItsOwnExtension() {
        #expect(ProjectNaming.scriptName("  Pilot  ", existing: []) == .success("Pilot"))
        #expect(ProjectNaming.scriptName("Pilot.fountain", existing: []) == .success("Pilot"))
        #expect(ProjectNaming.scriptName("Static — Ep. 4", existing: ["Static — Ep. 1.fountain"]) == .success("Static — Ep. 4"))
        #expect(ProjectNaming.scriptName("Ep. 1.v2", existing: []) == .success("Ep. 1.v2"))
    }

    @Test func aScriptNameThatIsEmptyInvalidOrTakenIsRefused() {
        #expect(ProjectNaming.scriptName("   ", existing: []) == .failure(.empty))
        #expect(ProjectNaming.scriptName(".fountain", existing: []) == .failure(.empty))
        for bad in ["a/b", "a:b", ".hidden", "a\\b", "a\u{0}b", "a\nb", String(repeating: "x", count: 300)] {
            #expect(ProjectNaming.scriptName(bad, existing: []) == .failure(.invalid), "\(bad.debugDescription)")
        }
        #expect(ProjectNaming.scriptName("Pilot", existing: ["Pilot.fountain"]) == .failure(.exists))
        #expect(ProjectNaming.scriptName("pilot", existing: ["Pilot.fountain"]) == .failure(.exists), "the volume ignores case")
        #expect(ProjectNaming.scriptName("Épisode", existing: ["E\u{301}pisode.fountain"]) == .failure(.exists), "and the spelling of accents")
        #expect(ProjectNaming.scriptName("Pilot", existing: ["Pilot.fountainstudio", "Pilot.txt"]) == .success("Pilot"))
    }

    @Test func aCollectionNameMustBeAFolderNameTheProjectWillSee() {
        #expect(ProjectNaming.collectionName(" Spin-off ", existing: ["Main"]) == .success("Spin-off"))
        #expect(ProjectNaming.collectionName("", existing: []) == .failure(.empty))
        for bad in ["a/b", "a:b", ".hidden", "a\u{0}b", String(repeating: "é", count: 300), "Notes.fountainstudio", "X.FountainProject", "a\\b"] {
            #expect(ProjectNaming.collectionName(bad, existing: []) == .failure(.invalid), "\(bad.debugDescription)")
        }
        #expect(ProjectNaming.collectionName("Spin-off", existing: ["spin-off"]) == .failure(.exists))
        for name in ["Spin-off", "Season 1", "Épisodes"] { #expect(isCollectionFolderName(name)) }
        for e in [ProjectNameError.empty, .invalid, .exists] { #expect(!e.message.isEmpty) }
    }

    // MARK: Welcome grouping

    @Test func twoRecentsOfOneProjectAreOneRowAndTheOrderIsTheMostRecentFirst() {
        let a1 = URL(fileURLWithPath: "/w/A/Main/one.fountain"), a2 = URL(fileURLWithPath: "/w/A/Spin/two.fountain")
        let b1 = URL(fileURLWithPath: "/w/B/b.fountain"), loose = URL(fileURLWithPath: "/w/loose.fountain")
        let grouped = WelcomeListing.group(
            recents: [b1, loose, a1, a2],
            locate: { url in
                if url.path.hasPrefix("/w/A/") { return .init(root: URL(fileURLWithPath: "/w/A"), folderName: "A.fountainproject") }
                if url.path.hasPrefix("/w/B/") { return .init(root: URL(fileURLWithPath: "/w/B"), folderName: "B.fountainproject") }
                return nil
            },
            name: { WelcomeListing.folderTitle($0.folderName) })
        #expect(grouped.projects.map(\.name) == ["B", "A"])
        #expect(grouped.projects[1].recents == [a1, a2])
        #expect(grouped.projects[1].opens == a1, "before its folder is listed a click opens the most recent script")
        #expect(grouped.loose == [loose])
        #expect(WelcomeListing.folderTitle("The Last Signal.fountainproject") == "The Last Signal")
        #expect(WelcomeListing.folderTitle("Odd") == "Odd")
    }

    @Test func aListedProjectKnowsItsCollectionsCountsAndLastEditAndWhatAClickOpens() {
        let root = URL(fileURLWithPath: "/w/A")
        let members = [
            ProjectMember(relativePath: "Root.fountain", collection: nil),
            ProjectMember(relativePath: "Spin/one.fountain", collection: "Spin"),
            ProjectMember(relativePath: "Spin/two.fountain", collection: "Spin"),
        ]
        let early = Date(timeIntervalSince1970: 100), late = Date(timeIntervalSince1970: 900)
        let modified = ["Root.fountain": early, "Spin/one.fountain": late, "Spin/two.fountain": early]
        // A recent that is a member wins (the most recent first).
        var project = WelcomeProject(root: root, folderName: "A.fountainproject", name: "A", recents: [root.appendingPathComponent("Spin/two.fountain")])
        var listed = project.withMembers(members: members, modified: modified, rootTitle: "Main story")
        #expect(listed.loaded && listed.scriptCount == 3 && listed.lastEdited == late)
        #expect(listed.collections.map(\.title) == ["Main story", "Spin"] && listed.collections.map(\.count) == [1, 2])
        #expect(listed.collections[0].colour == CollectionPalette.main && listed.colour == CollectionPalette.main)
        #expect(listed.opens == root.appendingPathComponent("Spin/two.fountain"))
        // A recent that is no longer a member (moved / deleted): the first script of the membership order.
        project.recents = [root.appendingPathComponent("Gone/ghost.fountain")]
        listed = project.withMembers(members: members, modified: modified, rootTitle: "Main story")
        #expect(listed.opens == root.appendingPathComponent("Root.fountain"))
        // An empty project: nothing to open.
        #expect(project.withMembers(members: [], modified: [:], rootTitle: "x").opens == nil)
    }
}
