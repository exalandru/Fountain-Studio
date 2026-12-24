import AppKit
import FountainAppModel
import FountainCore
import FountainEditor
import SwiftUI

/// Peek (plan step 5): the editor asks which sheet a ⌘-click names (`SheetMention` over the lexed text on screen and the
/// project's bible) and, when it names one, the window builds the card synchronously from the index already in memory
/// (`PeekModel`; no Task, no spinner) and hands the editor its view. A loose script has no bible (Q2): the resolver answers
/// nothing, so a ⌘-click there is AppKit's own and nothing is said.
extension DocumentWindowController {
    func installPeek() {
        controller.peekResolver = { [weak self] offset in
            guard let self, self.session.isProjectMember else { return nil }
            let bible = self.session.bible
            let lex = self.controller.lex
            guard let id = SheetMention.sheet(at: offset, in: lex, bible: bible),
                let range = SheetMention.range(at: offset, in: lex, bible: bible)
            else { return nil }
            return (id, range)
        }
        controller.onPeek = { [weak self] id, range in
            guard let self else { return }
            self.showPeek(sheet: id, range: range, startedAt: self.controller.peekStartedAt ?? .now)
        }
    }

    /// Builds the card of sheet `id` and shows it for the name at `range` (on the desk with the inspector hidden, else in a
    /// popover on the name). The time from the ⌘-click (`startedAt`) to the card's model is kept in `lastPeekModelTime`.
    @discardableResult
    func showPeek(sheet id: String, range: NSRange, startedAt start: ContinuousClock.Instant) -> Bool {
        guard let card = PeekModel.card(for: id, bible: session.bible, index: session.bibleIndex) else { return false }
        lastPeekModelTime = ContinuousClock.now - start
        let onDesk = controller.peekFitsOnDeskNow
        let host = NSHostingView(rootView: peekCardView(card, inPopover: !onDesk))
        host.sizingOptions = []
        let size = NSSize(width: PeekCardView.width, height: max(host.fittingSize.height, 80))
        if onDesk {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
            shadow.shadowBlurRadius = 12
            shadow.shadowOffset = NSSize(width: 0, height: -8)
            host.shadow = shadow
        }
        controller.showPeek(host, size: size, range: range)
        return true
    }

    /// The peek of what `offset` names, as a ⌘-click there would show it (captures; the same resolver and card).
    @discardableResult
    func peek(at offset: Int) -> Bool {
        let start = ContinuousClock.now
        guard let hit = controller.peekResolver?(offset) else { return false }
        return showPeek(sheet: hit.id, range: hit.range, startedAt: start)
    }

    /// "Open in Bible": the Bible view on the sheet's tab with the sheet selected.
    func openBibleSheet(_ id: String) {
        controller.dismissPeek()
        guard let entry = session.bible.entries.first(where: { $0.id == id }) else { return }
        session.bibleTab = BibleTab(kind: entry.kind)
        session.bibleSearch = ""
        session.bibleSelection = id
        session.showSheetInspector = true
        session.view = .bible
    }
}
