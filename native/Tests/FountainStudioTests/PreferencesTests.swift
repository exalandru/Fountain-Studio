import AppKit
import FountainAppModel
import FountainCore
import FountainEditor
import Foundation
import Testing

@testable import FountainStudio

/// Step 10: the Settings window's stored values. Each test owns a throw-away defaults suite; the app's own
/// preferences are never touched (the language test checks the SUITE's `AppleLanguages`).
@MainActor
@Suite(.serialized) struct PreferencesTests {
    static func suite() -> (UserDefaults, String) {
        let name = "fs-test-prefs-" + UUID().uuidString
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return (d, name)
    }

    @Test func defaultsMatchTheElectronBuild() {
        let (d, name) = Self.suite()
        defer { d.removePersistentDomain(forName: name) }
        let p = Preferences(defaults: d)
        #expect(p.language == .system)
        #expect(p.spelling == SpellingChoice.auto)
        #expect(p.autosaveSeconds == 30)
        #expect(p.backupCount == 3)
        #expect(p.minutesPerPage == 1)
        #expect(p.lineBar)
    }

    @Test func displayOptionsAreTheValuesTheViewMenuStores() {
        let (d, name) = Self.suite()
        defer { d.removePersistentDomain(forName: name) }
        let p = Preferences(defaults: d)
        p.editOptions { $0.paper = .white; $0.typewriter = true; $0.showSections = true; $0.showSynopses = true; $0.showBoneyard = true }
        // The keys DisplayDefaults (the View menu, the Display popover) reads.
        var o = EditorOptions()
        DisplayDefaults.load(into: &o, from: d)
        #expect(o.paper == .white)
        #expect(o.typewriter)
        #expect(o.showSections && o.showSynopses && o.showBoneyard)
        // And the other way: a store by the View menu path shows in Settings after the notification.
        var fromMenu = o
        fromMenu.showSceneNumbers = false
        DisplayDefaults.save(fromMenu, to: d)
        p.reload()
        #expect(p.options.showSceneNumbers == false)
    }

    @Test func languageIsAppliedThroughAppleLanguagesAtNextLaunch() {
        let (d, name) = Self.suite()
        defer { d.removePersistentDomain(forName: name) }
        let p = Preferences(defaults: d)
        p.setLanguage(.fr)
        #expect(d.persistentDomain(forName: name)?["AppleLanguages"] as? [String] == ["fr"])
        #expect(d.string(forKey: "appLanguage") == "fr")
        p.setLanguage(.system)
        // The suite falls back to the global domain: look at its own.
        #expect(d.persistentDomain(forName: name)?["AppleLanguages"] == nil)
        #expect(Preferences(defaults: d).language == .system)
    }

    @Test func numbersAreClamped() {
        let (d, name) = Self.suite()
        defer { d.removePersistentDomain(forName: name) }
        let p = Preferences(defaults: d)
        p.setBackupCount(99)
        #expect(p.backupCount == 20)
        p.setBackupCount(-4)
        #expect(p.backupCount == 0)
        p.setMinutesPerPage(0)
        #expect(p.minutesPerPage == 0.1)
        p.setMinutesPerPage(99)
        #expect(p.minutesPerPage == 10)
        p.setMinutesPerPage(1.26)
        #expect(p.minutesPerPage == 1.3)
        p.setAutosave(7)
        #expect(p.autosaveSeconds == 30)  // not one of the offered choices
        p.setAutosave(0)
        #expect(Preferences(defaults: d).autosaveSeconds == 0)
    }

    @Test func backupCountIsStoredUnderItsKey() throws {
        let (d, name) = Self.suite()
        defer { d.removePersistentDomain(forName: name) }
        Preferences(defaults: d).setBackupCount(5)
        #expect(d.integer(forKey: "backupCount") == 5)
    }

    @Test func spellingChoicesSetTheTextView() {
        let tv = NSTextView()
        SpellingChoice.apply(SpellingChoice.off, to: tv, text: "")
        #expect(!tv.isContinuousSpellCheckingEnabled)
        SpellingChoice.apply(SpellingChoice.auto, to: tv, text: "")
        #expect(tv.isContinuousSpellCheckingEnabled)
        #expect(NSSpellChecker.shared.automaticallyIdentifiesLanguages)
        SpellingChoice.apply(SpellingChoice.off, to: tv, text: "")
        #expect(!tv.isContinuousSpellCheckingEnabled)
    }

    @Test func automaticSpellingFollowsTheLanguageOfTheScript() {
        let french = "Le hall sent la moquette humide. Une affiche jaunie pend au mur. Julie s’assoit seule au milieu des fauteuils rouges."
        let english = "The hall smells of damp carpet. A yellowed poster hangs on the wall. Julie sits alone among the red seats."
        #expect(SpellingChoice.language(of: french, available: ["en", "en_GB", "fr"]) == "fr")
        #expect(SpellingChoice.language(of: english, available: ["fr", "en_GB"]) == "en_GB")
        #expect(SpellingChoice.language(of: french, available: ["en"]) == nil)
        #expect(SpellingChoice.language(of: "INT. RUE", available: ["en", "fr"]) == nil)  // too short to tell
    }

    @Test func minutesPerPageScalesTheRuntime() throws {
        let text = String(repeating: "INT. ROOM - DAY\n\nAn action line that goes on for a while and on again.\n\n", count: 120)
        let one = ScriptAnalysis(text: text, minutesPerPage: 1).stats
        let two = ScriptAnalysis(text: text, minutesPerPage: 2).stats
        #expect(one.pages == two.pages)
        #expect(one.minutes > 0)
        #expect(abs(two.minutes - 2 * one.minutes) <= 1)
    }
}
