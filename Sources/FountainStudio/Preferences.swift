import AppKit
import FountainCore
import FountainEditor
import FountainAppModel
import FountainStore
import NaturalLanguage
import Observation

extension Notification.Name {
    /// Settings changed a stored preference: open documents re-read their display options.
    static let preferencesChanged = Notification.Name("FountainStudio.preferencesChanged")
    /// The View menu or the Display popover stored the display options: Settings re-reads them.
    static let displayDefaultsSaved = Notification.Name("FountainStudio.displayDefaultsSaved")
}

/// Interface language. Applied by AppKit at the next launch (`AppleLanguages`), never live.
enum AppLanguage: String, CaseIterable {
    case system, en, fr
}

/// Spell checking of the script. `off`, `auto` (the default: the language of the script, found from its text),
/// `system` (the macOS language) or a language code the system checker offers (`en`, `fr`, `en_GB`…).
enum SpellingChoice {
    static let off = "off", system = "system", auto = "auto"
    static let defaultChoice = auto

    /// Languages offered besides the three modes (what `NSSpellChecker` can check).
    @MainActor static var languages: [String] { NSSpellChecker.shared.availableLanguages }

    /// The choices of the Settings picker and of the status-bar menu: the three modes, then every language.
    /// `separatorBefore` marks the first language.
    @MainActor static func choices() -> [(id: String, title: String, separatorBefore: Bool)] {
        var items: [(id: String, title: String, separatorBefore: Bool)] = [
            (off, Loc.string("settings.spelling.off"), false),
            (system, Loc.string("settings.spelling.system"), false),
            (auto, Loc.string("settings.spelling.auto"), false),
        ]
        for (i, code) in languages.enumerated() { items.append((code, name(of: code), i == 0)) }
        return items
    }

    /// The status-bar tag: the language actually in use ("Français · auto" under Automatic), or "off".
    static func statusTitle(choice: String, checkerLanguage: String) -> String {
        if choice == off { return Loc.string("status.spelling.off") }
        let name = name(of: checkerLanguage)
        return choice == auto ? Loc.format("status.spelling.auto", name) : name
    }

    static func name(of code: String) -> String {
        let n = Locale.current.localizedString(forIdentifier: code) ?? code
        return n.prefix(1).uppercased() + n.dropFirst()
    }

    /// What the language recognizer reads: the prose of the script (action, dialogue, lyrics, synopses), without
    /// sluglines, cues, transitions, title keys, notes or emphasis marks. A French script keeps English sluglines,
    /// cues and transitions, which outweigh its prose when the whole text is read.
    static func prose(of script: String) -> String {
        var out = [String]()
        var size = 0
        for line in LexDocument(text: script).lines {
            switch line.kind {
            case .action, .dialogue, .lyrics, .synopsis: break
            default: continue
            }
            let words = line.text.filter { $0 != "*" && $0 != "_" }
            guard !words.isEmpty else { continue }
            out.append(words)
            size += words.count + 1
            if size >= 20_000 { break }
        }
        return out.joined(separator: "\n")
    }

    /// The checker language that fits the prose of `text` best, among `available`: the dominant language of the
    /// prose, as the checker names it ("fr" → "fr", "en" → "en_GB" if that is all it offers). Nil when there is too
    /// little prose to tell.
    static func language(of text: String, available: [String]) -> String? {
        let sample = prose(of: text)
        guard sample.count >= 40 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let dominant = recognizer.dominantLanguage, (recognizer.languageHypotheses(withMaximum: 1)[dominant] ?? 0) > 0.5 else { return nil }
        let code = dominant.rawValue
        return available.first { $0 == code } ?? available.first { $0.hasPrefix(code + "_") || $0.hasPrefix(code + "-") }
    }

    /// Puts the choice on a text view. The checker's language is one per app: a window applies its own when it comes
    /// to the front (and when the text or the choice changes).
    @MainActor static func apply(_ choice: String, to textView: NSTextView, text: String, checker: NSSpellChecker = .shared) {
        switch choice {
        case off:
            textView.isContinuousSpellCheckingEnabled = false
        case auto:
            textView.isContinuousSpellCheckingEnabled = true
            if let match = language(of: text, available: checker.availableLanguages) {
                checker.automaticallyIdentifiesLanguages = false
                checker.setLanguage(match)
            } else {
                checker.automaticallyIdentifiesLanguages = true
            }
        case system:
            textView.isContinuousSpellCheckingEnabled = true
            checker.automaticallyIdentifiesLanguages = false
            if let first = NSLocale.preferredLanguages.first,
               let match = checker.availableLanguages.first(where: { $0 == first || first.hasPrefix($0 + "-") || first.hasPrefix($0 + "_") }) {
                checker.setLanguage(match)
            }
        default:
            textView.isContinuousSpellCheckingEnabled = true
            checker.automaticallyIdentifiesLanguages = false
            let match = checker.availableLanguages.first { $0 == choice } ?? checker.availableLanguages.first { $0.hasPrefix(choice) }
            if let match { checker.setLanguage(match) }
        }
    }
}

/// Every preference the Settings window edits, over one `UserDefaults`. The display options are the SAME stored
/// values as the View menu and the Display popover (`display.*`): this model re-reads them when those change.
@MainActor
@Observable
final class Preferences {
    static let shared = Preferences()

    static let autosaveChoices = [0, 30, 60, 300]
    /// Without a timed autosave the document is still written when it closes or the app quits.
    static let offAutosaveDelay: TimeInterval = 24 * 3600

    @ObservationIgnored private let defaults: UserDefaults

    private(set) var options = EditorOptions()
    private(set) var lineBar = true
    private(set) var language = AppLanguage.system
    private(set) var spelling = SpellingChoice.defaultChoice
    private(set) var autosaveSeconds = 30
    private(set) var backupCount = BackupChain.defaultCount
    private(set) var minutesPerPage = 1.0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
        NotificationCenter.default.addObserver(forName: .displayDefaultsSaved, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    /// Re-reads the stored values (the View menu may have changed them).
    func reload() {
        var o = EditorOptions()
        DisplayDefaults.load(into: &o, from: defaults)
        if o != options { options = o }
        lineBar = DisplayDefaults.loadLineBar(from: defaults)
        language = defaults.string(forKey: "appLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .system
        spelling = defaults.string(forKey: "spellingLanguage") ?? SpellingChoice.defaultChoice
        autosaveSeconds = Self.clampAutosave(defaults.object(forKey: "autosaveSeconds") as? Int ?? 30)
        backupCount = BackupChain.clamp(defaults.object(forKey: "backupCount") as? Int ?? BackupChain.defaultCount)
        minutesPerPage = Self.clampMinutes(defaults.object(forKey: "minutesPerPage") as? Double ?? 1)
    }

    static func clampAutosave(_ s: Int) -> Int { autosaveChoices.contains(s) ? s : 30 }
    static func clampMinutes(_ m: Double) -> Double { (min(10, max(0.1, m)) * 10).rounded() / 10 }

    // MARK: Setters (each stores, then tells the open documents)

    func setLanguage(_ value: AppLanguage) {
        language = value
        defaults.set(value.rawValue, forKey: "appLanguage")
        // AppKit picks the interface language at launch from `AppleLanguages`; "system" removes the override.
        if value == .system { defaults.removeObject(forKey: "AppleLanguages") } else { defaults.set([value.rawValue], forKey: "AppleLanguages") }
        changed()
    }

    func setSpelling(_ value: String) { spelling = value; defaults.set(value, forKey: "spellingLanguage"); changed() }

    func setAutosave(_ seconds: Int) {
        autosaveSeconds = Self.clampAutosave(seconds)
        defaults.set(autosaveSeconds, forKey: "autosaveSeconds")
        changed()
    }

    func setBackupCount(_ n: Int) { backupCount = BackupChain.clamp(n); defaults.set(backupCount, forKey: "backupCount"); changed() }

    func setMinutesPerPage(_ m: Double) { minutesPerPage = Self.clampMinutes(m); defaults.set(minutesPerPage, forKey: "minutesPerPage"); changed() }

    func setLineBar(_ on: Bool) { lineBar = on; defaults.set(on, forKey: DisplayDefaults.lineBarKey); changed() }

    /// Edits the display options (the same keys as the View menu) through `change`.
    func editOptions(_ change: (inout EditorOptions) -> Void) {
        var o = options
        change(&o)
        options = o
        DisplayDefaults.save(o, to: defaults)
        changed()
    }

    private func changed() { NotificationCenter.default.post(name: .preferencesChanged, object: defaults) }

    /// What a new window starts with: the timed autosave of the document controller.
    func applyAutosave() {
        NSDocumentController.shared.autosavingDelay = autosaveSeconds == 0 ? Self.offAutosaveDelay : TimeInterval(autosaveSeconds)
    }
}
