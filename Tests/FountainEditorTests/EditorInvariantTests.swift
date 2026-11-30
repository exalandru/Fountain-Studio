import AppKit
import FountainCore
import FountainEditor
import Testing

/// SplitMix64: deterministic random numbers for the edit scripts.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@MainActor
func makeEditor(_ text: String, _ configure: (inout EditorOptions) -> Void = { _ in }) -> FountainEditorController {
    EditorFixtures.registerFonts()
    var options = EditorOptions()
    configure(&options)
    let c = FountainEditorController(text: text, options: options)
    c.undoManager.groupsByEvent = false
    return c
}

@MainActor
func undoAll(_ c: FountainEditorController) {
    while c.undoManager.canUndo { c.undoManager.undo() }
}

/// I2 on the real feature: the text storage always holds exactly the file text.
@MainActor @Suite struct EditorRoundTripTests {
    @Test(arguments: EditorFixtures.names)
    func loadHoldsExactBytes(_ name: String) throws {
        let bytes = try EditorFixtures.bytes(name)
        let original = decodeFountainText(bytes)
        let c = makeEditor(original)
        #expect(c.text.utf16.elementsEqual(original.utf16), "\(name): storage differs from the file text")
        #expect(c.encodedBytes() == bytes, "\(name): encoded bytes differ")
        #expect(c.lex.text.utf16.elementsEqual(original.utf16))
    }

    @Test(arguments: EditorFixtures.names)
    func unmodifiedSaveWritesIdenticalBytes(_ name: String) throws {
        let bytes = try EditorFixtures.bytes(name)
        let c = makeEditor(decodeFountainText(bytes))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editor-save-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("\(name).fountain")
        try c.save(to: url)
        #expect(Array(try Data(contentsOf: url)) == bytes, "\(name): saved bytes differ")
    }

    @Test(arguments: EditorFixtures.names)
    func togglingEveryDisplayOptionKeepsTheText(_ name: String) throws {
        let bytes = try EditorFixtures.bytes(name)
        let original = decodeFountainText(bytes)
        let c = makeEditor(original)
        let steps: [(inout EditorOptions) -> Void] = [
            { $0.showNotes.toggle() }, { $0.showBoneyard.toggle() }, { $0.showSynopses.toggle() },
            { $0.showSections.toggle() }, { $0.formatted.toggle() }, { $0.focus.toggle() },
            { $0.typewriter.toggle() }, { $0.paper = .white }, { $0.format = .a4 },
        ]
        for step in steps {
            step(&c.options)
            #expect(c.text.utf16.elementsEqual(original.utf16), "\(name): text changed by an option")
        }
        // Hide everything, then show everything again.
        c.options.showNotes = false
        c.options.showBoneyard = false
        c.options.showNotes = true
        c.options.showBoneyard = true
        #expect(c.encodedBytes() == bytes)
        #expect(c.lex.lines == LexDocument(text: original).lines)
    }

    @Test(arguments: EditorFixtures.names)
    func cyclingElementsThenUndoRestoresTheText(_ name: String) throws {
        let original = decodeFountainText(try EditorFixtures.bytes(name))
        let c = makeEditor(original)
        var rng = SeededRandom(state: 42)
        var cycles = 0
        for _ in 0..<12 {
            let lines = c.lex.lines
            guard !lines.isEmpty else { break }
            let line = lines[Int(rng.next() % UInt64(lines.count))]
            c.setSelection(NSRange(location: line.to, length: 0))
            for _ in 0..<Int(rng.next() % 4) + 1 {
                if c.cycleElement() { cycles += 1 }
            }
            // One in three: continue the line with ↩.
            if rng.next() % 3 == 0 { c.openNextElement() }
        }
        #expect(c.lex.lines == LexDocument(text: c.text).lines, "\(name): lexer out of step after cycling")
        undoAll(c)
        #expect(c.text.utf16.elementsEqual(original.utf16), "\(name): undo did not restore the text (\(cycles) cycles)")
    }

    @Test(arguments: EditorFixtures.names)
    func randomEditsThenUndoRestoreTheText(_ name: String) throws {
        let original = decodeFountainText(try EditorFixtures.bytes(name))
        let c = makeEditor(original)
        var rng = SeededRandom(state: 7)
        let snippets = ["a", "é", "\n", " ", "[[", "]]", "/*", "*/", "**", "_", "\u{1F3AC}", "INT. ", "\n\n", ".", "@", "(", ")", "#1#", "="]
        for _ in 0..<40 {
            let length = c.text.utf16.count
            var loc = length == 0 ? 0 : Int(rng.next() % UInt64(length + 1))
            // Never split a surrogate pair.
            let ns = c.text as NSString
            if loc > 0, loc < length, UTF16.isTrailSurrogate(ns.character(at: loc)) { loc -= 1 }
            var len = length - loc > 0 ? Int(rng.next() % UInt64(min(4, length - loc) + 1)) : 0
            if len > 0, loc + len < length, UTF16.isTrailSurrogate(ns.character(at: loc + len)) { len += 1 }
            c.setSelection(NSRange(location: loc, length: len))
            c.type(snippets[Int(rng.next() % UInt64(snippets.count))])
        }
        // The incremental lexer equals a full lex of the text the storage holds.
        #expect(c.lex.text.utf16.elementsEqual(c.text.utf16))
        #expect(c.lex.lines == LexDocument(text: c.text).lines, "\(name): incremental lex differs from a full lex")
        #expect(c.lex.annotations == LexDocument(text: c.text).annotations)
        undoAll(c)
        #expect(c.text.utf16.elementsEqual(original.utf16), "\(name): undo did not restore the text")
        #expect(c.counters.fullLexes == 1, "\(name): the controller had to resync from scratch")
    }

    @Test func hidingKeepsEveryCharacterAndAttributesOnly() throws {
        let original = decodeFountainText(try EditorFixtures.bytes("complet"))
        let c = makeEditor(original)
        c.options.showNotes = false
        c.options.showBoneyard = false
        #expect(c.hasHiddenText)
        #expect(c.textStorage.string.utf16.elementsEqual(original.utf16))
        c.options.showNotes = true
        c.options.showBoneyard = true
        #expect(!c.hasHiddenText || c.options.showSections == false)
        #expect(c.encodedBytes() == Array(original.utf8))
    }
}
