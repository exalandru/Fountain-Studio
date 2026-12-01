import CoreGraphics
import FountainCore
import Foundation
import Testing

@testable import FountainAppModel

// Plan step 9: the pure part of the Ideas board. Every edit is a function of `ideas.json`, so that the project session can make
// it ONE undo step; a card is an idea, not script: "→ Scene" only RETURNS the one text edit.

@Suite struct IdeasModelTests {
    static func file(_ specs: [(String, IdeaKind)]) -> IdeasFile {
        var file = IdeasFile()
        for (n, spec) in specs.enumerated() { IdeaEdits.add(&file, kind: spec.1, text: "Card \(spec.0)", id: spec.0, at: Double(n + 1)) }
        return file
    }

    static func ids(_ file: IdeasFile, _ kind: IdeaKind) -> [String] { IdeasBoard.column(file, kind: kind).map(\.id) }

    // MARK: Columns, order, kind

    @Test func cardsLandAtTheEndOfTheirColumnAndTheColumnFollowsTheOrder() {
        var f = Self.file([("a", .idea), ("b", .whatIf), ("c", .idea), ("d", .question), ("e", .idea)])
        #expect(Self.ids(f, .idea) == ["a", "c", "e"] && Self.ids(f, .whatIf) == ["b"] && Self.ids(f, .question) == ["d"])
        // The order is the card's own field, not the file's.
        f.cards[0].order = 9
        #expect(Self.ids(f, .idea) == ["c", "e", "a"])
        #expect(IdeasBoard.count(f, filter: .all) == 5 && IdeasBoard.count(f, filter: .whatIf) == 1)
        #expect(IdeasBoard.count(Self.file([("a", .idea)]), filter: .question) == 0)
        // A full board takes no card.
        var full = IdeasFile(cards: (0..<IdeaEdits.maxCards).map { IdeaCard(id: "x\($0)", kind: .idea) })
        #expect(IdeaEdits.add(&full, kind: .idea, text: "one too many") == nil && full.cards.count == IdeaEdits.maxCards)
    }

    @Test func reorderingWithinAColumnRenumbersAndDoesNotTouchTheIdea() {
        var f = Self.file([("a", .idea), ("b", .idea), ("c", .idea)])
        let stamps = f.cards.map(\.updatedAt)
        #expect(IdeaEdits.move(&f, id: "c", to: .idea, slot: .before("a"), at: 99))
        #expect(Self.ids(f, .idea) == ["c", "a", "b"] && IdeasBoard.column(f, kind: .idea).map(\.order) == [0, 1, 2])
        #expect(f.cards.map(\.updatedAt) == stamps, "a reorder is not an edit of the idea (its sparring results stay fresh)")
        #expect(IdeaEdits.move(&f, id: "c", to: .idea, slot: .end))
        #expect(Self.ids(f, .idea) == ["a", "b", "c"])
        #expect(IdeaEdits.move(&f, id: "a", to: .idea, slot: .after("b")))
        #expect(Self.ids(f, .idea) == ["b", "a", "c"])
        // Nothing moves: the same place, an unknown card, an unknown anchor.
        let before = f
        #expect(!IdeaEdits.move(&f, id: "b", to: .idea, slot: .before("a")))
        #expect(!IdeaEdits.move(&f, id: "zz", to: .idea, slot: .end))
        #expect(!IdeaEdits.move(&f, id: "b", to: .idea, slot: .before("zz")))
        #expect(f == before)
    }

    @Test func movingToAnotherColumnChangesTheKindAndClosesTheGap() {
        var f = Self.file([("a", .idea), ("b", .idea), ("c", .idea), ("q", .question)])
        #expect(IdeaEdits.move(&f, id: "b", to: .question, slot: .before("q"), at: 500))
        let b = f.cards.first { $0.id == "b" }!
        #expect(b.kind == .question && b.updatedAt == 500, "the kind is part of the request: the card changed")
        #expect(Self.ids(f, .question) == ["b", "q"] && Self.ids(f, .idea) == ["a", "c"])
        #expect(IdeasBoard.column(f, kind: .idea).map(\.order) == [0, 1] && IdeasBoard.column(f, kind: .question).map(\.order) == [0, 1])
        #expect(IdeaEdits.move(&f, id: "a", to: .whatIf, slot: .end))
        #expect(Self.ids(f, .whatIf) == ["a"] && Self.ids(f, .idea) == ["c"])
    }

    // MARK: Text, tags, collection, delete

    @Test func textTagsAndCollectionEditTheCardAndDateTheEdit() {
        var f = Self.file([("a", .idea)])
        #expect(IdeaEdits.setText(&f, id: "a", text: "New text", at: 10) && f.cards[0].text == "New text" && f.cards[0].updatedAt == 10)
        #expect(!IdeaEdits.setText(&f, id: "a", text: "New text", at: 11) && f.cards[0].updatedAt == 10)
        #expect(IdeaEdits.setText(&f, id: "a", text: String(repeating: "é", count: 5_000), at: 12) && f.cards[0].text.utf16.count == 4_000)
        #expect(IdeaEdits.toggleSheet(&f, id: "a", sheet: "b-mara", at: 20) && IdeaEdits.toggleSheet(&f, id: "a", sheet: "b-jonas", at: 21))
        #expect(f.cards[0].sheets == ["b-mara", "b-jonas"] && f.cards[0].updatedAt == 21)
        #expect(IdeaEdits.toggleSheet(&f, id: "a", sheet: "b-mara", at: 22) && f.cards[0].sheets == ["b-jonas"])
        #expect(IdeaEdits.setCollection(&f, id: "a", collection: "Spin-off", at: 30) && f.cards[0].collection == "Spin-off")
        #expect(!IdeaEdits.setCollection(&f, id: "a", collection: "Spin-off", at: 31) && f.cards[0].updatedAt == 30)
        #expect(IdeaEdits.setCollection(&f, id: "a", collection: nil, at: 32) && f.cards[0].collection == nil)
        #expect(IdeasBoard.column(f, kind: .idea, collection: "Spin-off").isEmpty)
        #expect(!IdeaEdits.toggleSheet(&f, id: "zz", sheet: "x") && !IdeaEdits.delete(&f, id: "zz"))
        #expect(IdeaEdits.delete(&f, id: "a") && f.cards.isEmpty)
    }

    @Test func theCollectionFilterKeepsTheTaggedCards() {
        var f = Self.file([("a", .idea), ("b", .idea), ("c", .idea)])
        IdeaEdits.setCollection(&f, id: "a", collection: "Main")
        IdeaEdits.setCollection(&f, id: "c", collection: "Spin-off")
        #expect(IdeasBoard.column(f, kind: .idea, collection: "Spin-off").map(\.id) == ["c"])
        #expect(IdeasBoard.count(f, filter: .all, collection: "Main") == 1 && IdeasBoard.count(f, filter: .all) == 3)
        #expect(IdeaKindFilter.all.kinds == IdeaKind.allCases && IdeaKindFilter.whatIf.kinds == [.whatIf])
    }

    // MARK: Dropping a card

    @Test func aDropFindsTheColumnThenTheSlot() {
        let columns: [IdeaKind: CGRect] = [
            .idea: CGRect(x: 0, y: 0, width: 300, height: 600), .whatIf: CGRect(x: 316, y: 0, width: 300, height: 600),
            .question: CGRect(x: 632, y: 0, width: 300, height: 600),
        ]
        let cards: [IdeaKind: [(id: String, rect: CGRect)]] = [
            .idea: [("a", CGRect(x: 0, y: 0, width: 300, height: 100)), ("b", CGRect(x: 0, y: 116, width: 300, height: 100))],
            .whatIf: [], .question: [("q", CGRect(x: 632, y: 0, width: 300, height: 100))],
        ]
        func drop(_ x: CGFloat, _ y: CGFloat, _ id: String = "z") -> String {
            guard let hit = IdeasBoard.dropTarget(at: CGPoint(x: x, y: y), columns: columns, cards: cards, dragging: id) else { return "none" }
            return "\(hit.kind.rawValue):\(hit.slot)"
        }
        #expect(drop(10, 20) == "idea:before(\"a\")")
        #expect(drop(10, 90) == "idea:after(\"a\")")
        #expect(drop(10, 180) == "idea:after(\"b\")")
        #expect(drop(10, 400) == "idea:end", "under the last card")
        #expect(drop(400, 300) == "whatIf:end", "an empty column")
        #expect(drop(900, 10) == "question:before(\"q\")")
        #expect(drop(2_000, 10) == "question:before(\"q\")", "the nearest column wins")
        #expect(drop(10, 20, "a") == "idea:before(\"b\")", "the dragged card is not its own anchor")
        #expect(IdeasBoard.dropTarget(at: .zero, columns: [:], cards: [:], dragging: "a") == nil)
    }

    // MARK: → Bible note

    @Test func aBibleNoteIsAConceptSheetNamedAfterTheFirstLineAndTheCardGoes() {
        var ideas = Self.file([("a", .idea), ("b", .idea)])
        IdeaEdits.setText(&ideas, id: "a", text: "  The tag   system \nJonas keeps a tag on every dead radio.\nThe name of whoever last listened.")
        var bible = BibleFile(entries: [BibleEntry(id: "b-x", kind: .character, name: "X")])
        let card = ideas.cards[0]
        #expect(IdeaEdits.noteName(of: card) == "The tag system")
        let made = IdeaEdits.makeBibleNote(&ideas, &bible, card: "a", id: "bib-new", at: 7)
        #expect(made == "bib-new" && ideas.cards.map(\.id) == ["b"], "one home: the text lives in the sheet now")
        let sheet = bible.entries.last!
        #expect(sheet.kind == .concept && sheet.name == "The tag system" && sheet.updatedAt == 7)
        #expect(sheet.fields["definition"] == card.text.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(bible.entries.count == 2)
        // A concept of that name that exists takes the text after its own (a name is never two sheets).
        var again = Self.file([("c", .idea)])
        IdeaEdits.setText(&again, id: "c", text: "The tag system\nSecond thought.")
        #expect(IdeaEdits.makeBibleNote(&again, &bible, card: "c", id: "bib-other") == "bib-new")
        #expect(bible.entries.count == 2 && bible.entries.last!.fields["definition"]!.hasSuffix("\n\nThe tag system\nSecond thought."))
        #expect(again.cards.isEmpty)
    }

    @Test func aLongFirstLineIsCutToTheSheetNameLimitAndAnEmptyCardMakesNoNote() {
        var ideas = Self.file([("a", .idea), ("b", .idea)])
        IdeaEdits.setText(&ideas, id: "a", text: String(repeating: "word ", count: 80))
        let name = IdeaEdits.noteName(of: ideas.cards[0])
        #expect(name.utf16.count == maxBibleNameLength && !name.isEmpty)
        IdeaEdits.setText(&ideas, id: "b", text: "x")
        ideas.cards[1].text = "\n  \n"
        var bible = BibleFile()
        let before = ideas
        #expect(IdeaEdits.makeBibleNote(&ideas, &bible, card: "b") == nil && IdeaEdits.makeBibleNote(&ideas, &bible, card: "zz") == nil)
        #expect(ideas == before && bible.entries.isEmpty)
        // A full bible takes nothing and the card stays.
        var full = BibleFile(entries: (0..<maxBibleEntries).map { BibleEntry(id: "e\($0)", kind: .character, name: "N\($0)") })
        #expect(IdeaEdits.makeBibleNote(&ideas, &full, card: "a") == nil && ideas.cards.count == 2)
    }

    // MARK: → Scene

    static let script = "# ACT ONE\n\nINT. A - DAY\n\n= Synopsis A.\n\nAction A.\n\nINT. B - DAY\n\nAction B.\n\n# ACT TWO\n\nEXT. C - NIGHT\n\nAction C.\n"

    static func apply(_ stub: IdeaSceneStub, to text: String) -> String {
        let ns = text as NSString
        return ns.replacingCharacters(in: NSRange(location: stub.edit.range.lowerBound, length: stub.edit.range.count), with: stub.edit.replacement)
    }

    @Test func theStubIsOneInsertionAfterTheSceneThatHoldsTheCaret() throws {
        let text = Self.script
        let caret = (text as NSString).range(of: "Action A.").location + 3
        let stub = try #require(IdeaScene.stub(cardText: "  What if the pattern changes?\nSecond line.", in: text, caret: caret))
        #expect(stub.edit.range.isEmpty, "an insertion: nothing of the script is replaced")
        let after = Self.apply(stub, to: text)
        #expect(after == "# ACT ONE\n\nINT. A - DAY\n\n= Synopsis A.\n\nAction A.\n\nINT. \n= What if the pattern changes?\n\nINT. B - DAY\n\nAction B.\n\n# ACT TWO\n\nEXT. C - NIGHT\n\nAction C.\n")
        #expect(stub.caret == (after as NSString).range(of: "INT. \n= What").location + 5, "the caret is after INT. ")
    }

    @Test func theStubHandlesTheLastSceneTheEndOfTextWithoutNewlineCRLFAndNoScene() throws {
        // The last scene: appended at the end, a blank line first.
        let last = try #require(IdeaScene.stub(cardText: "Idea", in: Self.script, caret: Self.script.utf16.count - 2))
        #expect(Self.apply(last, to: Self.script) == Self.script + "\nINT. \n= Idea\n")
        // No trailing newline at all.
        let bare = "INT. A - DAY\n\nAction A."
        let s2 = try #require(IdeaScene.stub(cardText: "Idea", in: bare, caret: 3))
        #expect(Self.apply(s2, to: bare) == "INT. A - DAY\n\nAction A.\n\nINT. \n= Idea\n")
        // CRLF documents keep their line ends.
        let crlf = "INT. A - DAY\r\n\r\nAction A.\r\n\r\nINT. B - DAY\r\n\r\nAction B.\r\n"
        let s3 = try #require(IdeaScene.stub(cardText: "Idea", in: crlf, caret: 3))
        #expect(Self.apply(s3, to: crlf) == "INT. A - DAY\r\n\r\nAction A.\r\n\r\nINT. \r\n= Idea\r\n\r\nINT. B - DAY\r\n\r\nAction B.\r\n")
        // A caret before the first heading, or a script without scene: at the end of the text.
        let title = "Title: T\n\nINT. A - DAY\n\nAction A.\n"
        let s4 = try #require(IdeaScene.stub(cardText: "Idea", in: title, caret: 0))
        #expect(Self.apply(s4, to: title) == title + "\nINT. \n= Idea\n")
        let s5 = try #require(IdeaScene.stub(cardText: "Idea", in: "", caret: 0))
        #expect(Self.apply(s5, to: "") == "INT. \n= Idea\n" && s5.caret == 5)
        // A card without text makes no stub.
        #expect(IdeaScene.stub(cardText: " \n ", in: Self.script, caret: 10) == nil)
    }

    // MARK: Staleness and the view switcher

    @Test func fiveViewsAndTheFifthIsIdeasOnCommandFive() {
        #expect(ShellView.allCases.map(\.rawValue) == ["script", "board", "timeline", "bible", "ideas"])
        #expect(ShellView.ideas.symbol == "lightbulb" && AppCommand.showView(.ideas).shortcut == "⌘5")
        #expect(AppCommand.palette.contains(.showView(.ideas)))
    }

    // MARK: The Canon segment's search

    @Test func theCanonSearchMatchesTheStatementAndTheSheetNameFolded() {
        let bible = BibleFile(entries: [BibleEntry(id: "b-jonas", kind: .character, name: "JONAS"), BibleEntry(id: "b-shop", kind: .location, name: "Boutique Éclair")])
        let source = SourceRef(script: "a.fountain", scene: "INT. A - DAY", quote: "q")
        let canon = CanonFile(proposals: CanonProposals(items: [
            CanonProposal(id: "p1", sheetName: "JONAS", field: "role", text: "Repairs radios.", sources: [source]),
            CanonProposal(id: "p2", sheetName: "Boutique Éclair", field: "atmosphere", text: "Smells of solder.", sources: [source]),
            CanonProposal(id: "p3", sheetName: "Nobody", field: "role", text: "Appears once.", sources: [source]),
        ]))
        let rows = CanonReview.rows(canon: canon, bible: bible)
        func found(_ q: String) -> [String] { CanonReview.searched(rows, q).map(\.id) }
        #expect(found("") == ["p1", "p2", "p3"] && found("   ") == ["p1", "p2", "p3"])
        #expect(found("radio") == ["p1"], "the statement")
        #expect(found("jonas") == ["p1"], "the sheet's name, case folded")
        #expect(found("ECLAIR") == ["p2"], "accents folded")
        #expect(found("nobody") == ["p3"], "the name a proposal gives to a sheet that does not exist")
        #expect(found("zzz").isEmpty)
    }
}
