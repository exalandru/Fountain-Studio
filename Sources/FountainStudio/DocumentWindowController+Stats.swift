import AppKit
import FountainAppModel
import FountainCore
import UniformTypeIdentifiers

/// Actions of the inspector's Stats tab.
extension DocumentWindowController {
    /// "Change…" next to the runtime tag: the minutes-per-page setting lives in Settings › General.
    func openGeneralSettings() { SettingsWindowController.shared.show(.general) }

    /// A character of the ranking: its Bible sheet (the sheet that covers the name, aliases included). With no sheet yet the
    /// Bible opens on the Characters tab filtered to the name, where its suggestion card is.
    func openBible(character name: String) {
        let key = BibleModel.key(name)
        let sheet = session.bible.entries.first { $0.kind == .character && BibleModel.covered($0).contains(key) }
        session.bibleTab = .characters
        if let sheet {
            session.bibleSearch = ""
            session.bibleSelection = sheet.id
            session.showSheetInspector = true
        } else {
            session.bibleSearch = name
        }
        session.view = .bible
    }

    /// Export CSV / JSON: the Core statistics of the current analysis (the same figures the tab shows), written where the
    /// author chooses.
    func exportStatistics(csv: Bool) {
        guard let window, let statistics = session.analysis.statistics else { return }
        let panel = NSSavePanel()
        panel.message = Loc.string("stats.export.message")
        panel.allowedContentTypes = [csv ? .commaSeparatedText : .json]
        let base = (session.documentName as NSString).deletingPathExtension
        panel.nameFieldStringValue = (base.isEmpty ? "script" : base) + " – " + Loc.string("stats.export.suffix") + (csv ? ".csv" : ".json")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let text = csv ? statisticsToCsv(statistics) : statisticsToJson(statistics)
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
            } catch {
                MainActor.assumeIsolated { self?.session.statusMessage = Loc.string("stats.export.failed") }
            }
        }
    }
}
