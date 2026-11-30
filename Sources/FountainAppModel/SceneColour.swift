import FountainCore

/// How a scene is coloured (D16: automatic only, never chosen per scene).
/// One definition for the navigator, the board and the timeline.
public enum SceneColourMode: String, Sendable, CaseIterable {
    case intExt
    case timeOfDay
    case none
}

/// A colour class, as in `src/renderer/scene-color.ts`. The app maps each case to a Theme token.
public enum SceneColourKind: String, Sendable, Equatable {
    case interior, exterior, mixed, day, night, other
    /// "None" mode: the row keeps a bar, drawn in the neutral line colour.
    case plain
}

public func sceneColourKind(intExt: IntExt?, timeOfDay: String?, mode: SceneColourMode) -> SceneColourKind {
    switch mode {
    case .none:
        return .plain
    case .timeOfDay:
        switch classifyTimeOfDay(timeOfDay) {
        case .day: return .day
        case .night: return .night
        case .other: return .other
        }
    case .intExt:
        switch intExt {
        case .int: return .interior
        case .ext, .est: return .exterior
        case .intExt: return .mixed
        case nil: return .other
        }
    }
}
