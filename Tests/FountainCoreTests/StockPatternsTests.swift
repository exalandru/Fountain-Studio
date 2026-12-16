import FountainCore
import Testing

struct StockPatternsTests {
    @Test func dropsStockFirstNamesWhateverTheirCaseOrAccents() {
        let kept = dropStockAndUsedNames(
            ["ELIAS", "élara Quinn", "Thomas Roy", "Mira-Belle", "Marabel", "Elisabeth", "Odile Faure"], existingNames: [], currentName: "")
        #expect(kept == ["Marabel", "Elisabeth", "Odile Faure"])
    }

    @Test func dropsTheNamesInUseByFirstNameAndTheCurrentOne() {
        let kept = dropStockAndUsedNames(["Jonas Weber", "Julie", "Ada Lind", "Bérénice"], existingNames: ["JONAS", "ADA LIND"], currentName: "JULIE")
        #expect(kept == ["Bérénice"])
    }

    @Test func aSpreadIsThreeDistinctInitialsFromThePool() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let initials = drawNameSpreadInitials(using: &generator)
            #expect(initials.count == 3 && Set(initials).count == 3)
            #expect(initials.allSatisfy(nameSpreadInitialPool.contains))
        }
    }

    @Test func theSpreadNamesNoStockWord() {
        // Naming a stock word in a prompt primes it: the instruction says what to do, never what to avoid by name.
        let text = buildNameSpreadInstruction(initials: ["B", "K", "T"]).lowercased()
        #expect(text.contains("letters: b, k, t"))
        for name in stockGeneratedFirstNames { #expect(!text.contains(name), "\(name)") }
    }

    @Test func theOpenSparringRunsCarryTheAnchorAndContradictionsDoNot() {
        for kind in [SparringKind.questions, .options] {
            #expect(sparringSystemPrompt(kind).contains("would fit any other project is not made"))
        }
        #expect(!sparringSystemPrompt(.contradictions).contains("would fit any other project"))
    }
}
