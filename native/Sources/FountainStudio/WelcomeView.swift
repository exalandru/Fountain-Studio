import AppKit
import FountainAppModel
import SwiftUI

struct RecentEntry: Identifiable, Equatable {
    var url: URL
    var pages: Int?
    var modified: Date?
    var id: URL { url }
    var title: String { url.deletingPathExtension().lastPathComponent }
    var path: String { (url.path as NSString).abbreviatingWithTildeInPath }
}

@MainActor
@Observable
final class RecentsModel {
    var entries: [RecentEntry] = []

    func reload() {
        entries = NSDocumentController.shared.recentDocumentURLs.map { url in
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return RecentEntry(url: url, pages: nil, modified: date)
        }
        for entry in entries {
            Task { [weak self] in
                let pages: Int? = await Task.detached(priority: .utility) {
                    guard let data = try? Data(contentsOf: entry.url) else { return nil }
                    return ScriptAnalysis(text: String(decoding: data, as: UTF8.self)).stats.pages
                }.value
                guard let self, let i = self.entries.firstIndex(where: { $0.url == entry.url }) else { return }
                self.entries[i].pages = pages
            }
        }
    }
}

/// Welcome window (mockup state `welcome`): New, Open, recents with page count and last edit.
struct WelcomeView: View {
    let model: RecentsModel
    let onNew: () -> Void
    let onOpen: () -> Void
    let onOpenRecent: (URL) -> Void
    @State private var search = ""
    @FocusState private var searchFocus: Bool

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private var shown: [RecentEntry] {
        let f = search.trimmingCharacters(in: .whitespaces)
        return f.isEmpty ? model.entries : model.entries.filter { $0.title.localizedCaseInsensitiveContains(f) || $0.path.localizedCaseInsensitiveContains(f) }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: Theme.s2) {
                Spacer()
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 112, height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: 26)).shadow(Theme.shadow)
                Text("Fountain Studio").font(.system(size: 22, weight: .semibold)).tracking(-0.22).foregroundStyle(Theme.text).padding(.top, Theme.s2)
                Text(Loc.format("welcome.version", version)).font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.faint)
                Spacer()
                VStack(spacing: Theme.s2) {
                    WelcomeButton(symbol: "plus", title: Loc.string("welcome.newScreenplay"), primary: true, action: onNew)
                    WelcomeButton(symbol: "folder", title: Loc.string("welcome.open"), primary: false, action: onOpen)
                }
            }
            .padding(Theme.s3)
            .frame(width: 320)
            .background(Theme.panel)
            .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1) }

            VStack(spacing: 0) {
                HStack(spacing: Theme.s2) {
                    SmallCaps(text: Loc.string("welcome.recent"))
                    Spacer()
                    FilterField(placeholder: Loc.string("welcome.search"), text: $search, hint: nil, focus: $searchFocus).frame(width: 200)
                }
                .padding(.horizontal, 8).padding(.bottom, Theme.s2)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(shown) { entry in RecentRow(entry: entry) { onOpenRecent(entry.url) } }
                        if shown.isEmpty {
                            Text(Loc.string("welcome.noRecents")).font(Theme.fontSM()).foregroundStyle(Theme.faint).padding(.top, Theme.s4)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .padding(.horizontal, Theme.s3).padding(.top, Theme.s4).padding(.bottom, Theme.s3)
            .frame(maxWidth: .infinity)
        }
        .frame(width: 860, height: 520)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
    }
}

private struct WelcomeButton: View {
    let symbol: String
    let title: String
    let primary: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: Theme.iconL - 2, weight: .medium))
                Text(title).font(Theme.fontMD(primary ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).frame(height: Theme.hL)
            .foregroundStyle(primary ? Color(hex: 0x06121f) : Theme.text)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(primary ? (hover ? Color(hex: 0x7cc6ff) : Theme.accent) : (hover ? Theme.raised : Theme.sunken)))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(primary ? Theme.accent : Theme.line))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

private struct RecentRow: View {
    let entry: RecentEntry
    let action: () -> Void
    @State private var hover = false

    private static let stripes: [Color] = [0xa78bfa, 0x5eb8ff, 0xf87171, 0x4ade80, 0xfbbf24].map { Color(hex: $0) }
    private var stripe: Color { Self.stripes[entry.title.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.stripes.count] }

    private var when: String {
        guard let d = entry.modified else { return "" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 4).fill(Color(hex: 0x161c25))
                    .frame(width: 40, height: 52)
                    .overlay(alignment: .top) { Rectangle().fill(stripe).frame(height: 3) }
                    .overlay {
                        VStack(spacing: 3.5) { ForEach(0..<6, id: \.self) { _ in Rectangle().fill(Theme.text.opacity(0.25)).frame(height: 1.5) } }
                            .padding(.horizontal, 8).padding(.top, 2)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(entry.path).font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if let p = entry.pages { Tag(text: Loc.count("stats.pages", p), mono: true) }
                    if !when.isEmpty { Tag(text: when) }
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(hover ? Theme.raised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

@MainActor
final class WelcomeWindowController: NSWindowController {
    let model = RecentsModel()

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0x0d / 255, green: 0x11 / 255, blue: 0x17 / 255, alpha: 1)
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        super.init(window: window)
        let hosting = NSHostingView(rootView: WelcomeView(
            model: model,
            onNew: { NSDocumentController.shared.newDocument(nil) },
            onOpen: { NSDocumentController.shared.openDocument(nil) },
            onOpenRecent: { url in
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                    if let error { NSApp.presentError(error) }
                }
            }))
        hosting.sizingOptions = []
        window.contentView = hosting
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func present() {
        model.reload()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
