import CoreGraphics

/// Where a tool popover (Synonyms / Rewrite / Ask…) sits in the script area. Tool popovers are movable (ADR 0001 of the
/// Electron build: settings sheets stay fixed, tool popovers move) and always stay inside the window:
/// - a popover opens under the selection (above the selection bar when there is no room below);
/// - once dragged, its position is kept for the window's session and the next popover opens there;
/// - containment dominates: the kept position is clamped into the area at every layout (shrinking the window pulls the
///   popover in, enlarging it again lets it go back), using the popover's measured size, never a presumed height.
public enum ToolPlacement {
    public static let margin: CGFloat = 8
    /// Space kept at the top of the area (the selection bar's row) and at the bottom (the line bar).
    public static let top: CGFloat = 60
    public static let bottomReserve: CGFloat = 56

    /// `origin` (top left) moved inside `area` for a popover of `size`.
    public static func clamp(_ origin: CGPoint, size: CGSize, in area: CGSize) -> CGPoint {
        let maxX = max(margin, area.width - size.width - margin)
        let maxY = max(top, area.height - size.height - margin)
        return CGPoint(x: min(max(margin, origin.x), maxX), y: min(max(top, origin.y), maxY))
    }

    /// The opening position: left edge a little before the selection's, under it, or above the selection bar when the
    /// popover does not fit below.
    public static func anchored(selection: CGRect, size: CGSize, in area: CGSize) -> CGPoint {
        let below = selection.minY + 30
        let room = area.height - bottomReserve
        let y = below + size.height <= room ? below : selection.minY - 52 - size.height
        return clamp(CGPoint(x: selection.minX - 30, y: y), size: size, in: area)
    }

    /// Where the popover is drawn: the kept position if there is one, else the anchored one; always inside `area`.
    public static func resolve(kept: CGPoint?, selection: CGRect, size: CGSize, in area: CGSize) -> CGPoint {
        if let kept { return clamp(kept, size: size, in: area) }
        return anchored(selection: selection, size: size, in: area)
    }
}
