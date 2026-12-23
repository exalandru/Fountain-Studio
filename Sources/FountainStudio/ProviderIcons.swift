import AppKit
import FountainAI
import SwiftUI

/// The logos of the providers (Lobe Icons, MIT, see THIRD-PARTY-NOTICES.md), one colour, 16 pt.
@MainActor
enum ProviderIcons {
    /// The file of a provider's logo in the bundle; nil for a server of the author's own, which has no brand.
    static func file(_ kind: ProviderKind) -> String? {
        switch kind {
        case .openai: "openai"
        case .anthropic: "anthropic"
        case .google: "gemini"
        case .mistral: "mistral"
        case .ollama: "ollama"
        case .local: nil
        }
    }

    private static var cache: [String: NSImage] = [:]

    static func image(named name: String) -> NSImage? {
        if let image = cache[name] { return image }
        guard let url = Bundle.module.url(forResource: name, withExtension: "svg", subdirectory: "Providers"),
            let image = NSImage(contentsOf: url)
        else { return nil }
        image.size = NSSize(width: Theme.iconL, height: Theme.iconL)
        image.isTemplate = true
        cache[name] = image
        return image
    }
}

struct ProviderIcon: View {
    let kind: ProviderKind

    var body: some View {
        Group {
            if let name = ProviderIcons.file(kind), let image = ProviderIcons.image(named: name) {
                Image(nsImage: image).renderingMode(.template).resizable().scaledToFit()
            } else {
                Image(systemName: "server.rack").resizable().scaledToFit()
            }
        }
        .foregroundStyle(Theme.text)
        .frame(width: Theme.iconL, height: Theme.iconL)
        .accessibilityHidden(true)
    }
}
