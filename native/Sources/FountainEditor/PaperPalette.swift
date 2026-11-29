import AppKit

/// Paper colours of the script page: the single definition of the tokens `--paper`, `--paper-ink`,
/// `--paper-faint`, `--paper-edge`, `--paper-sel` of `.hermes/mockups/fs-main.html` (`body` and
/// `body.white`). The SwiftUI `Theme` of the app builds its `Paper` values from these.
public enum PaperKind: String, Sendable, CaseIterable {
    case night
    case white
}

public struct PaperPalette: Sendable, Equatable {
    public struct RGBA: Sendable, Equatable {
        public let hex: UInt32
        public let alpha: Double
        public init(_ hex: UInt32, alpha: Double = 1) {
            self.hex = hex
            self.alpha = alpha
        }
        public var nsColor: NSColor {
            NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
        }
    }

    public let paper: RGBA
    public let ink: RGBA
    public let faint: RGBA
    public let edge: RGBA
    public let selection: RGBA

    public static let night = PaperPalette(
        paper: .init(0x161c25), ink: .init(0xdfe5ee), faint: .init(0x5f6d80), edge: .init(0x232c3a),
        selection: .init(0x5eb8ff, alpha: 0.28))
    public static let white = PaperPalette(
        paper: .init(0xfbfaf7), ink: .init(0x1b1d21), faint: .init(0x9aa3af), edge: .init(0xd9d6cf),
        selection: .init(0x1d6fb8, alpha: 0.22))

    public static func palette(_ kind: PaperKind) -> PaperPalette {
        kind == .night ? .night : .white
    }
}

/// Desk and accent tokens the editor draws itself (`--bg`, `--accent`, `--warn`, shadows). They
/// duplicate nothing in the SwiftUI `Theme` except by value: the editor library cannot import
/// the app target, so these three are mirrored here (kept next to the paper tokens).
enum DeskTokens {
    static let bg = PaperPalette.RGBA(0x0d1117)
    static let accent = PaperPalette.RGBA(0x5eb8ff)
    static let warn = PaperPalette.RGBA(0xfbbf24)
    static let muted = PaperPalette.RGBA(0x93a1b5)
}
