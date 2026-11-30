import FountainEditor
import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255, opacity: opacity)
    }
    /// `#rrggbb`.
    init(hexString: String) {
        let v = UInt32(hexString.drop(while: { $0 == "#" }), radix: 16) ?? 0
        self.init(hex: v)
    }
}

/// Tokens copied from the :root block (and `body.white`) of .hermes/mockups/fs-main.html.
/// Nothing here is invented: every value has a counterpart in that block.
enum Theme {
    // Colours: --bg … --down
    static let bg = Color(hex: 0x0d1117)
    static let panel = Color(hex: 0x151b24)
    static let raised = Color(hex: 0x1c242f)
    static let sunken = Color(hex: 0x10151c)
    static let line = Color(hex: 0x232c3a)
    static let lineSoft = Color(hex: 0x1a212b)
    static let fieldset = Color(hex: 0x1b2330)
    static let text = Color(hex: 0xe8edf5)
    static let muted = Color(hex: 0x93a1b5)
    static let faint = Color(hex: 0x5f6d80)
    static let accent = Color(hex: 0x5eb8ff)
    static let accentLine = Color(hex: 0x1d6fb8)
    static let live = Color(hex: 0x4ade80)
    static let warn = Color(hex: 0xfbbf24)
    static let down = Color(hex: 0xf87171)
    // Tints: --live-tint … --accent-tint
    static let liveTint = Color(hex: 0x4ade80, opacity: 0.15)
    static let warnTint = Color(hex: 0xfacc15, opacity: 0.15)
    static let downTint = Color(hex: 0xf87171, opacity: 0.15)
    static let accentTint = Color(hex: 0x5eb8ff, opacity: 0.16)
    static let violet = Color(hex: 0xa78bfa)

    // Spacing: --s1 … --s5
    static let s1: CGFloat = 6, s2: CGFloat = 10, s3: CGFloat = 16, s4: CGFloat = 24, s5: CGFloat = 36
    // Radii: --radius, --radius-lg, --radius-xl, --radius-pill
    static let radius: CGFloat = 8, radiusLg: CGFloat = 12, radiusXl: CGFloat = 18, radiusPill: CGFloat = 999

    // Font sizes: --font-xs … --font-lg
    static let fontXSSize: CGFloat = 12, fontSMSize: CGFloat = 13, fontMDSize: CGFloat = 14, fontLGSize: CGFloat = 17
    static func fontXS(_ w: Font.Weight = .regular) -> Font { .system(size: fontXSSize, weight: w) }
    static func fontSM(_ w: Font.Weight = .regular) -> Font { .system(size: fontSMSize, weight: w) }
    static func fontMD(_ w: Font.Weight = .regular) -> Font { .system(size: fontMDSize, weight: w) }
    static func fontLG(_ w: Font.Weight = .regular) -> Font { .system(size: fontLGSize, weight: w) }
    /// --mono: ui-monospace, "SF Mono", Menlo, monospace
    static func mono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }

    // Size system: --h-l, --h-s, --h-tag, --ico-l, --ico-s
    static let hL: CGFloat = 32, hS: CGFloat = 28, hTag: CGFloat = 22
    static let iconL: CGFloat = 16, iconS: CGFloat = 14

    // Layout: --toolbar-h, --status-h, --sidebar-w, --ins-w, --row-h
    static let toolbarH: CGFloat = 52, statusH: CGFloat = 30
    static let sidebarW: CGFloat = 272, inspectorW: CGFloat = 340, rowH: CGFloat = 52

    // Paper: --page-fs
    static let pageFontSize: CGFloat = 14.5

    /// --shadow-sm / --shadow / --shadow-lg. CSS gives a blur and a spread; SwiftUI's
    /// `shadow(radius:)` takes about half the CSS blur and has no spread, so the radius is
    /// blur / 2 and the negative spread is dropped (the mockup uses it only to tuck the edge in).
    struct Shadow: Sendable { let color: Color, radius: CGFloat, y: CGFloat }
    static let shadowSm = Shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)    // 0 1px 3px
    static let shadow = Shadow(color: .black.opacity(0.6), radius: 12, y: 8)       // 0 8px 24px -6px
    static let shadowLg = Shadow(color: .black.opacity(0.75), radius: 32, y: 24)   // 0 24px 64px -12px

    /// Paper colours: Night is the default, White the A/B (`body.white`). The values live in ONE
    /// place, `PaperPalette` in FountainEditor (the editor draws the sheets); these are views of it.
    struct Paper: Sendable {
        let paper: Color, ink: Color, faint: Color, edge: Color, selection: Color
        init(_ p: PaperPalette) {
            func c(_ v: PaperPalette.RGBA) -> Color { Color(hex: v.hex, opacity: v.alpha) }
            paper = c(p.paper)
            ink = c(p.ink)
            faint = c(p.faint)
            edge = c(p.edge)
            selection = c(p.selection)
        }
    }
    static let paperNight = Paper(.night)
    static let paperWhite = Paper(.white)
}

import FountainAppModel

extension Theme {
    /// SCENE_COLOUR of the mockup, per colour class (D16).
    static func sceneColour(_ kind: SceneColourKind) -> Color {
        switch kind {
        case .interior: return accent
        case .exterior: return live
        case .mixed: return violet
        case .day: return warn
        case .night: return violet
        case .other: return faint
        case .plain: return line
        }
    }

    /// AVC of the mockup: a stable colour per name.
    static let avatarColours: [Color] = [0x5eb8ff, 0xa78bfa, 0x4ade80, 0xfbbf24, 0xf472b6, 0x2dd4bf, 0xf87171].map { Color(hex: $0) }
    static func avatarColour(_ name: String) -> Color {
        avatarColours[name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % avatarColours.count]
    }
    static func initials(_ name: String) -> String {
        var n = name
        for p in ["THE ", "A "] where n.hasPrefix(p) { n = String(n.dropFirst(p.count)) }
        return String(n.split(separator: " ").compactMap(\.first).prefix(2))
    }
}

extension Theme {
    private static let avatarHexes: [UInt32] = [0x5eb8ff, 0xa78bfa, 0x4ade80, 0xfbbf24, 0xf472b6, 0x2dd4bf, 0xf87171]

    /// `c` over the window background: the dark, desaturated stops of the mockup's portrait placeholders
    /// (`linear-gradient(160deg, #14273f, #1d3a5c 45%, #2a2035)` for THE TRAVELLER).
    private static func shade(_ hex: UInt32, _ amount: Double) -> Color {
        let bg: (Double, Double, Double) = (0x0d, 0x11, 0x17)
        func mix(_ shift: UInt32, _ base: Double) -> Double { base + (Double((hex >> shift) & 0xff) - base) * amount }
        return Color(.sRGB, red: mix(16, bg.0) / 255, green: mix(8, bg.1) / 255, blue: mix(0, bg.2) / 255, opacity: 1)
    }

    /// The placeholder behind the initials until a portrait is dropped: a stable colour per name.
    static func portraitGradient(_ name: String) -> LinearGradient {
        let i = name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % avatarHexes.count
        let c = avatarHexes[i], tail = avatarHexes[(i + 1) % avatarHexes.count]
        return LinearGradient(
            stops: [.init(color: shade(c, 0.2), location: 0), .init(color: shade(c, 0.36), location: 0.45), .init(color: shade(tail, 0.16), location: 1)],
            startPoint: UnitPoint(x: 0.32, y: 0), endPoint: UnitPoint(x: 0.68, y: 1))
    }
}
