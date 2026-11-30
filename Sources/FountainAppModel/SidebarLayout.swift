import CoreGraphics
import Foundation
import Observation

/// Widths of the navigator (left) and the inspector (right): resized by dragging their inner edge, stored app-wide in
/// `UserDefaults` (`layout.navigatorWidth`, `layout.inspectorWidth`), the same for every window. The mockup's widths
/// are the defaults; a double click on the edge brings them back.
@MainActor
@Observable
public final class SidebarLayout {
    public enum Side: Sendable { case navigator, inspector }

    public static let navigatorDefault: CGFloat = 272
    public static let inspectorDefault: CGFloat = 340
    /// Narrower and the rows / tags no longer read.
    public static let navigatorMin: CGFloat = 220
    public static let inspectorMin: CGFloat = 280
    public static let navigatorCap: CGFloat = 480
    public static let inspectorCap: CGFloat = 560
    /// The script column keeps at least this much room (the page is centred in what remains).
    public static let scriptMin: CGFloat = 360

    public static let shared = SidebarLayout()

    @ObservationIgnored private let defaults: UserDefaults
    public private(set) var navigator: CGFloat
    public private(set) var inspector: CGFloat

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        navigator = Self.stored(defaults, "layout.navigatorWidth", Self.navigatorDefault, Self.navigatorMin, Self.navigatorCap)
        inspector = Self.stored(defaults, "layout.inspectorWidth", Self.inspectorDefault, Self.inspectorMin, Self.inspectorCap)
    }

    private static func stored(_ d: UserDefaults, _ key: String, _ fallback: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        guard let v = d.object(forKey: key) as? Double, v.isFinite else { return fallback }
        return min(hi, max(lo, CGFloat(v)))
    }

    public func width(_ side: Side) -> CGFloat { side == .navigator ? navigator : inspector }

    public static func defaultWidth(_ side: Side) -> CGFloat { side == .navigator ? navigatorDefault : inspectorDefault }

    /// The widths `side` may take in a window `windowWidth` wide, the other sidebar being `other` wide.
    public static func range(_ side: Side, windowWidth: CGFloat, other: CGFloat) -> ClosedRange<CGFloat> {
        let lo = side == .navigator ? navigatorMin : inspectorMin
        let cap = side == .navigator ? navigatorCap : inspectorCap
        let room = windowWidth - other - scriptMin
        return lo...max(lo, min(cap, windowWidth * 0.4, room))
    }

    /// `side` takes `proposed` (clamped to its range in this window) and stores it.
    public func set(_ side: Side, _ proposed: CGFloat, windowWidth: CGFloat) {
        guard proposed.isFinite else { return }
        let r = Self.range(side, windowWidth: windowWidth, other: width(side == .navigator ? .inspector : .navigator))
        let value = min(r.upperBound, max(r.lowerBound, proposed)).rounded()
        switch side {
        case .navigator: navigator = value; defaults.set(Double(value), forKey: "layout.navigatorWidth")
        case .inspector: inspector = value; defaults.set(Double(value), forKey: "layout.inspectorWidth")
        }
    }

    public func reset(_ side: Side) {
        switch side {
        case .navigator: navigator = Self.navigatorDefault; defaults.removeObject(forKey: "layout.navigatorWidth")
        case .inspector: inspector = Self.inspectorDefault; defaults.removeObject(forKey: "layout.inspectorWidth")
        }
    }

    /// A stored width read again (another window changed it).
    public func reload() {
        navigator = Self.stored(defaults, "layout.navigatorWidth", Self.navigatorDefault, Self.navigatorMin, Self.navigatorCap)
        inspector = Self.stored(defaults, "layout.inspectorWidth", Self.inspectorDefault, Self.inspectorMin, Self.inspectorCap)
    }
}
