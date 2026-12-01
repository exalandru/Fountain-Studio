import AppKit
import FountainAppModel
import FountainCore
import FountainStore
import SwiftUI

struct RecentEntry: Identifiable, Equatable {
    var url: URL
    var pages: Int?
    var modified: Date?
    var id: URL { url }
    var title: String { url.deletingPathExtension().lastPathComponent }
    var path: String { (url.path as NSString).abbreviatingWithTildeInPath }
}

/// What the Welcome window knows about the recents: every recent script as a row (the loose ones), and the projects
/// they belong to (plan step 4). Resolving a recent to its project reads folders (the locator walks up from the script,
/// the project's scripts are listed): that never runs on the main actor and never before the window shows. The window
/// paints its recents first; the projects move into place when the answer arrives.
@MainActor
@Observable
final class RecentsModel {
    var entries: [RecentEntry] = []
    /// Projects, in the order of their most recent script. A row is there as soon as the locator found the project; its
    /// collections and counts follow when its folder has been listed (`WelcomeProject.loaded`).
    private(set) var projects: [WelcomeProject] = []
    /// The recents that belong to a project: they are not listed again as loose scripts.
    private(set) var memberURLs: Set<URL> = []
    /// True once every recent has been resolved and every project listed.
    private(set) var resolved = false
    /// Milliseconds from `reload()` until the locator's answer, and until every project was listed (measured on the clock
    /// of the resolution itself).
    private(set) var locatedMilliseconds: Double?
    private(set) var loadedMilliseconds: Double?

    /// Where the recents come from. A test / capture seam (the capture states must not read the owner's recents).
    var source: @MainActor () -> [URL] = { NSDocumentController.shared.recentDocumentURLs }
    /// The two steps of the resolution, both run off the main actor. Test seams.
    var locator: @Sendable ([URL]) -> WelcomeListing.Grouped = { RecentsResolver.locate($0) }
    var loader: @Sendable (WelcomeProject) -> WelcomeProject = { RecentsResolver.load($0) }

    private var generation = 0
    private var resolution: Task<Void, Never>?

    var looseEntries: [RecentEntry] { entries.filter { !memberURLs.contains($0.url) } }

    func reload() {
        generation += 1
        resolution?.cancel()
        let urls = source()
        entries = urls.map { url in
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return RecentEntry(url: url, pages: nil, modified: date)
        }
        projects = []
        memberURLs = []
        resolved = false
        locatedMilliseconds = nil
        loadedMilliseconds = nil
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
        let (mine, locate, load) = (generation, locator, loader)
        resolution = Task.detached(priority: .utility) { [weak self] in
            let start = DispatchTime.now().uptimeNanoseconds
            func since() -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
            let grouped = locate(urls)
            let located = since()
            await self?.applyLocated(grouped, generation: mine, milliseconds: located)
            for project in grouped.projects {
                if Task.isCancelled { return }
                let loaded = load(project)
                await self?.applyLoaded(loaded, generation: mine)
            }
            await self?.finish(generation: mine, milliseconds: since())
        }
    }

    private func applyLocated(_ grouped: WelcomeListing.Grouped, generation mine: Int, milliseconds: Double) {
        guard mine == generation else { return }
        projects = grouped.projects
        memberURLs = Set(grouped.projects.flatMap(\.recents))
        locatedMilliseconds = milliseconds
        if grouped.projects.isEmpty { resolved = true; loadedMilliseconds = milliseconds }
    }

    private func applyLoaded(_ project: WelcomeProject, generation mine: Int) {
        guard mine == generation, let i = projects.firstIndex(where: { $0.id == project.id }) else { return }
        projects[i] = project
    }

    private func finish(generation mine: Int, milliseconds: Double) {
        guard mine == generation else { return }
        resolved = true
        loadedMilliseconds = milliseconds
    }
}

/// The resolution of recents to projects, on real folders. Called off the main actor.
enum RecentsResolver {
    /// Step 1: which recent belongs to which project (`ProjectLocator.find`, one walk up from each script), and each
    /// project's name (its manifest's, else its folder's). Reads no script and lists no project.
    nonisolated static func locate(_ urls: [URL]) -> WelcomeListing.Grouped {
        WelcomeListing.group(
            recents: urls,
            locate: { url in
                guard case .project(let root, let folderName) = ProjectLocator.find(forScript: url) else { return nil }
                return WelcomeListing.Located(root: root, folderName: folderName)
            },
            name: { found in
                let layout = ProjectLayout(root: found.root, folderName: found.folderName)
                if let data = try? Data(contentsOf: layout.manifestFile),
                    let manifest = try? ManifestFile(decoding: String(decoding: data, as: UTF8.self)), !manifest.name.isEmpty
                {
                    return manifest.name
                }
                return WelcomeListing.folderTitle(found.folderName)
            })
    }

    /// Step 2: the project's scripts (`ProjectScanner`, I-P2) with their modification dates.
    nonisolated static func load(_ project: WelcomeProject) -> WelcomeProject {
        let membership = ProjectScanner.scan(root: project.root)
        var modified: [String: Date] = [:]
        for member in membership.members {
            let url = project.root.appendingPathComponent(member.relativePath)
            modified[member.relativePath] = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        return project.withMembers(members: membership.members, modified: modified, rootTitle: Loc.string("project.root.name"))
    }
}

/// Welcome window (mockup state `welcome`): New Project, New, Open, then the recents: projects first (name, collections
/// and script counts, last edit), then the loose scripts (page count, last edit).
struct WelcomeView: View {
    let model: RecentsModel
    let onNewProject: () -> Void
    let onNew: () -> Void
    let onOpen: () -> Void
    let onOpenRecent: (URL) -> Void
    @State private var search = ""
    @FocusState private var searchFocus: Bool

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private var query: String { search.trimmingCharacters(in: .whitespaces) }

    private var shownProjects: [WelcomeProject] {
        let f = query
        guard !f.isEmpty else { return model.projects }
        return model.projects.filter { $0.name.localizedCaseInsensitiveContains(f) || $0.root.path.localizedCaseInsensitiveContains(f) }
    }

    private var shownLoose: [RecentEntry] {
        let f = query
        let all = model.looseEntries
        return f.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(f) || $0.path.localizedCaseInsensitiveContains(f) }
    }

    var body: some View {
        let projects = shownProjects, loose = shownLoose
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
                    WelcomeButton(symbol: "plus", title: Loc.string("welcome.newProject"), primary: true, action: onNewProject)
                    WelcomeButton(symbol: "doc.text", title: Loc.string("welcome.newScreenplay"), primary: false, action: onNew)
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
                        if !projects.isEmpty {
                            ListHeader(text: Loc.string("welcome.section.projects"), first: true)
                            ForEach(projects) { project in
                                ProjectRow(project: project) { if let url = project.opens { onOpenRecent(url) } }
                            }
                        }
                        if !projects.isEmpty && !loose.isEmpty { ListHeader(text: Loc.string("welcome.section.scripts"), first: false) }
                        ForEach(loose) { entry in RecentRow(entry: entry) { onOpenRecent(entry.url) } }
                        if projects.isEmpty && loose.isEmpty {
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

/// `.wel-r .list .h`: a small-caps heading inside the list (14 above, 4 below; 2 above the first).
private struct ListHeader: View {
    let text: String
    let first: Bool
    var body: some View {
        SmallCaps(text: text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.top, first ? 2 : 14).padding(.bottom, 4)
    }
}

/// The relative date of a row ("2 h ago", "yesterday", "October"): the app's one wording (`RelativeDates`).
private func welcomeWhen(_ date: Date?) -> String {
    guard let date else { return "" }
    return RelativeDates.text(for: date)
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
        .buttonStyle(.hand)
        .onHover { hover = $0 }
    }
}

/// A project (`.rec` with `.pj-stack`): the stack of pages with the colour strip, the name, one dot + "collection · count"
/// per collection, the script count and the last edit.
private struct ProjectRow: View {
    let project: WelcomeProject
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Stack(colour: Color(hex: project.colour))
                VStack(alignment: .leading, spacing: 0) {
                    Text(project.name).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    if project.loaded {
                        HStack(spacing: 10) {
                            ForEach(Array(project.collections.enumerated()), id: \.offset) { _, c in
                                HStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 3).fill(Color(hex: c.colour)).frame(width: 3, height: 10)
                                    Text("\(c.title) · \(c.count)").lineLimit(1)
                                }
                            }
                        }
                        .font(Theme.fontXS()).foregroundStyle(Theme.faint).padding(.top, 3)
                    } else {
                        Text((project.root.path as NSString).abbreviatingWithTildeInPath)
                            .font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle).padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if project.loaded { Tag(text: WelcomeListing.scriptsText(project.scriptCount), mono: true) }
                    let when = welcomeWhen(project.lastEdited)
                    if !when.isEmpty { Tag(text: when) }
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(hover ? Theme.raised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
    }

    /// `.pj-stack`: three pages, the top one with the strip.
    private struct Stack: View {
        let colour: Color
        private func page(_ opacity: Double, strip: Bool) -> some View {
            RoundedRectangle(cornerRadius: 4).fill(Color(hex: 0x161c25))
                .frame(width: 34, height: 46)
                .overlay(alignment: .top) { if strip { Rectangle().fill(colour).frame(height: 3) } }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line))
                .opacity(opacity)
        }
        var body: some View {
            ZStack(alignment: .topLeading) {
                page(0.55, strip: false).offset(x: 6, y: 6)
                page(0.8, strip: false).offset(x: 3, y: 3)
                page(1, strip: true)
            }
            .frame(width: 40, height: 52, alignment: .topLeading)
        }
    }
}

private struct RecentRow: View {
    let entry: RecentEntry
    let action: () -> Void
    @State private var hover = false

    private static let stripes: [Color] = [0xa78bfa, 0x5eb8ff, 0xf87171, 0x4ade80, 0xfbbf24].map { Color(hex: $0) }
    private var stripe: Color { Self.stripes[entry.title.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.stripes.count] }

    private var when: String { welcomeWhen(entry.modified) }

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
        .buttonStyle(.hand)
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
            onNewProject: { ProjectCreation.newProject() },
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
