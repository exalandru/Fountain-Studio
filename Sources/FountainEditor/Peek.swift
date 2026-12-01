import AppKit
import FountainCore

// Peek (plan step 5, P8): ⌘-click on a name shows a card. The editor knows nothing of sheets: the app gives it a resolver
// (offset -> the sheet named there and the range that names it) and is told when a peek is asked for; it then hands the
// editor the card's view, which the editor shows on the desk beside the line (the margin-card machinery of D13: a view of
// the notes layer, so it scrolls with the page) or, when the desk has no room (inspector open), in a popover anchored on
// the name. Dismissed by Esc, a click outside, or typing.

/// The decision of a click in the text: a peek, or the normal NSTextView behaviour. Pure.
///
/// NSTextView gives ⌘-click / ⌘-drag the discontiguous selection. A ⌘-click (⌘ and no other modifier, one click) on a
/// place that names a sheet is CONSUMED as a peek (the selection does not move or extend); anything else, including a
/// ⌘-click elsewhere and every ⌘-drag (it starts with a click that names nothing, or is a second click), passes through
/// unchanged. `mention` is evaluated only for a ⌘-click: a plain click costs nothing.
public enum PeekGesture {
    public enum Decision: Equatable, Sendable {
        case peek(String)
        case passThrough
    }

    public static func decide(
        modifiers: NSEvent.ModifierFlags, clickCount: Int, mention: @autoclosure () -> String?
    ) -> Decision {
        guard modifiers.intersection([.command, .shift, .option, .control]) == .command, clickCount == 1,
            let id = mention()
        else { return .passThrough }
        return .peek(id)
    }
}

/// Geometry of the card on the desk (`.pk-card`: 352 wide, 30 from the sheet, its top 30 above the named row; the desk
/// keeps 340 at the right of the page, `.win.pkmode .desk { padding-right: 340px }`).
enum PeekMetrics {
    static let width: CGFloat = 352
    static let gap: CGFloat = 30
    static let reserve: CGFloat = 340
    static let above: CGFloat = 30
}

/// The peek's state in the editor.
@MainActor
final class PeekPresenter: NSObject, NSPopoverDelegate {
    /// Offset of a click -> the sheet named there and the range that names it (nil: nothing, or a loose script).
    var resolver: ((Int) -> (id: String, range: NSRange)?)?
    /// A peek was asked for: sheet id, named range.
    var onPeek: ((String, NSRange) -> Void)?
    /// When the last ⌘-click that became a peek entered the editor (its cost is measured from there).
    var startedAt: ContinuousClock.Instant?
    var range: NSRange?
    var deskCard: NSView?
    var connector: PeekConnectorView?
    var popover: NSPopover?
    var monitor: Any?
    var onDismiss: (() -> Void)?

    var isShown: Bool { deskCard != nil || popover != nil }
    var onDesk: Bool { deskCard != nil }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        popover = nil
        range = nil
        removeMonitor()
        onDismiss?()
    }

    func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

extension FountainEditorController {
    /// Set by the app: which sheet an offset names, and the range that names it. Nil (a loose script): no peek.
    public var peekResolver: ((Int) -> (id: String, range: NSRange)?)? {
        get { peek.resolver }
        set { peek.resolver = newValue }
    }

    /// Called when a ⌘-click asks for the peek of a sheet (id, named range); the app answers with `showPeek`.
    public var onPeek: ((String, NSRange) -> Void)? {
        get { peek.onPeek }
        set { peek.onPeek = newValue }
    }

    /// Called when the shown peek goes away (Esc, a click outside, typing, another peek).
    public var onPeekDismissed: (() -> Void)? {
        get { peek.onDismiss }
        set { peek.onDismiss = newValue }
    }

    /// When the last peek's ⌘-click entered the editor.
    public var peekStartedAt: ContinuousClock.Instant? { peek.startedAt }
    public var peekIsShown: Bool { peek.isShown }
    /// The card is on the desk (else, when shown, it is in a popover).
    public var peekIsOnDesk: Bool { peek.onDesk }
    public var peekCardFrame: NSRect? { peek.deskCard?.frame }
    public var peekPopover: NSPopover? { peek.popover }

    // MARK: Routing (FountainTextView.mouseDown)

    /// The routing of a mouse-down: a ⌘-click on a name shows its peek and is consumed (true); anything else is left to
    /// the text view (false). Called by `FountainTextView.mouseDown` before anything else; tests call it directly (never by
    /// synthesising events into AppKit's tracking loop).
    public func routePeek(_ event: NSEvent) -> Bool {
        let start = ContinuousClock.now
        let point = textView.convert(event.locationInWindow, from: nil)
        var hit: (id: String, range: NSRange)?
        let decision = PeekGesture.decide(
            modifiers: event.modifierFlags, clickCount: event.clickCount,
            mention: { () -> String? in
                hit = self.peekMention(at: point)
                return hit?.id
            }())
        guard case .peek(let id) = decision, let hit else { return false }
        peek.startedAt = start
        onPeek?(id, hit.range)
        return true
    }

    /// What a click at `point` (text view space) names: only when the point lies on the named words themselves (a
    /// ⌘-click in the margin beside a line names nothing).
    func peekMention(at point: NSPoint) -> (id: String, range: NSRange)? {
        guard let resolver = peek.resolver, !lex.lines.isEmpty else { return nil }
        let layoutPoint = unshiftedPoint(point)
        let offset = textView.characterIndexForInsertion(at: layoutPoint)
        guard offset != NSNotFound, let hit = resolver(min(offset, lex.utf16Count)) else { return nil }
        let rects = segmentRects(hit.range)
        guard rects.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(layoutPoint) }) else { return nil }
        return hit
    }

    /// A point on a line the fragment drew below a sheet gap, moved back to where TextKit laid the line out (the hit
    /// testing of `mouseDown` does the same).
    func unshiftedPoint(_ p: NSPoint) -> NSPoint {
        let origin = textView.textContainerOrigin
        let container = CGPoint(x: p.x - origin.x, y: p.y - origin.y)
        guard let fragment = layoutManager.textLayoutFragment(for: container) as? PagedFragment else { return p }
        return NSPoint(x: p.x, y: fragment.unshifted(drawnY: container.y) + origin.y)
    }

    /// The rectangles (text view space, as laid out) of the text of `range`.
    func segmentRects(_ range: NSRange) -> [NSRect] {
        let start = contentStorage.documentRange.location
        guard let from = contentStorage.location(start, offsetBy: range.location),
            let to = contentStorage.location(from, offsetBy: range.length),
            let textRange = NSTextRange(location: from, end: to)
        else { return [] }
        let origin = textView.textContainerOrigin
        var out: [NSRect] = []
        layoutManager.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            out.append(frame.offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return out
    }

    // MARK: Showing

    /// The card fits on the desk: the shell has the inspector hidden, there is no Focus, and the desk is wide enough for the
    /// page moved left by half the reserve and the card beside it ((w - page - reserve) / 2 + page + gap + card <= w).
    func peekFitsOnDesk(width: CGFloat) -> Bool {
        notesLayer.besidePage && !options.focus
            && width >= metrics.pageWidth + 2 * (PeekMetrics.gap + PeekMetrics.width) - PeekMetrics.reserve
    }

    /// Whether a peek shown now goes on the desk (else into a popover).
    public var peekFitsOnDeskNow: Bool { peekFitsOnDesk(width: textView.bounds.width) }

    /// Shows `content` (the app's card, `size` points) for the name at `range`: on the desk beside its line when there is
    /// room, else in a popover anchored on the name. Replaces a peek already shown.
    public func showPeek(_ content: NSView, size: NSSize, range: NSRange) {
        dismissPeek(notify: false)
        peek.range = range
        if peekFitsOnDesk(width: textView.bounds.width) {
            content.frame = NSRect(origin: .zero, size: size)
            peek.deskCard = content
            let connector = PeekConnectorView()
            peek.connector = connector
            // The page makes room for the card (the note cards step aside, `.win.pkmode .mnote { display: none }`).
            notesDisplayChanged()
            columnMoved()
            notesLayer.attach(to: textView)
            notesLayer.addSubview(connector)
            notesLayer.addSubview(content)
            placePeekCard()
        } else {
            let holder = NSViewController()
            content.frame = NSRect(origin: .zero, size: size)
            holder.view = content
            let p = NSPopover()
            p.behavior = .transient
            p.animates = false
            p.contentViewController = holder
            p.contentSize = size
            p.appearance = NSAppearance(named: .darkAqua)
            p.delegate = peek
            peek.popover = p
            let rects = segmentRects(range)
            let anchor = rects.first.map { rects.dropFirst().reduce($0) { $0.union($1) } } ?? textView.visibleRect
            p.show(relativeTo: anchor, of: textView, preferredEdge: .maxX)
        }
        installPeekMonitor()
    }

    /// Puts the desk card beside the line of its name: 30 from the sheet, its top 30 above the row (the mockup's
    /// `top: row - 30`), with the connector from the sheet's edge.
    func placePeekCard() {
        guard let card = peek.deskCard, let range = peek.range, let row = segmentRects(NSRange(location: range.location, length: 0)).first ?? segmentRects(range).first
        else { return }
        let pageRight = pageLeft(width: textView.bounds.width) + metrics.pageWidth
        let frame = NSRect(x: pageRight + PeekMetrics.gap, y: max(0, row.minY - PeekMetrics.above), width: card.frame.width, height: card.frame.height)
        if card.frame != frame { card.frame = frame }
        let link = NSRect(x: pageRight - 2, y: frame.minY + PeekMetrics.above, width: PeekMetrics.gap, height: 1)
        if peek.connector?.frame != link { peek.connector?.frame = link }
    }

    /// The card's height changed (its content was laid out).
    public func peekContentResized(_ size: NSSize) {
        if let card = peek.deskCard {
            card.setFrameSize(size)
            placePeekCard()
        } else if let popover = peek.popover {
            popover.contentSize = size
        }
    }

    /// Takes the peek away (Esc, a click outside, typing, the view changes). True when one was shown.
    @discardableResult
    public func dismissPeek() -> Bool { dismissPeek(notify: true) }

    @discardableResult
    func dismissPeek(notify: Bool) -> Bool {
        guard peek.isShown else { return false }
        peek.removeMonitor()
        let wasOnDesk = peek.onDesk
        peek.deskCard?.removeFromSuperview()
        peek.connector?.removeFromSuperview()
        peek.deskCard = nil
        peek.connector = nil
        if let popover = peek.popover {
            peek.popover = nil
            popover.close()
        }
        peek.range = nil
        if wasOnDesk {
            notesDisplayChanged()
            columnMoved()
        }
        if notify { peek.onDismiss?() }
        return true
    }

    /// A click anywhere outside the editor's area and outside the card closes the peek (a click in the text is decided by
    /// `FountainTextView.mouseDown`: a ⌘-click on another name replaces the card, any other click closes it after AppKit
    /// has placed the caret where the author clicked, before the page moves back).
    private func installPeekMonitor() {
        peek.removeMonitor()
        peek.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.peek.isShown, event.window === self.textView.window else { return }
                if let card = self.peek.deskCard, card.bounds.contains(card.convert(event.locationInWindow, from: nil)) { return }
                if self.scrollView.bounds.contains(self.scrollView.convert(event.locationInWindow, from: nil)) { return }
                self.dismissPeek()
            }
            return event
        }
    }
}

/// The thin accent line from the sheet's edge to the card (`.pk-card::before`).
@MainActor
final class PeekConnectorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        DeskTokens.accent.nsColor.withAlphaComponent(0.55).setFill()
        bounds.fill()
    }
}
