import FountainAppModel
import SwiftUI

/// ⌘K: floating 640 panel, light dim without blur, scenes + characters + commands.
struct PaletteView: View {
    let session: SessionModel
    let actions: DocumentWindowController
    private var query: String { session.paletteQuery }
    @State private var selected = 0
    @FocusState private var focused: Bool

    private var sections: [PaletteSection] {
        session.paletteSections(query: query) { actions.isEnabled($0) }
    }
    private var runnable: [PaletteItem] { sections.flatMap(\.items).filter(\.enabled) }

    var body: some View {
        @Bindable var model = session
        let sections = self.sections
        let runnable = sections.flatMap(\.items).filter(\.enabled)
        ZStack(alignment: .top) {
            Color(red: 5 / 255, green: 7 / 255, blue: 10 / 255).opacity(0.32)
                .contentShape(Rectangle())
                .onTapGesture { session.paletteOpen = false }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").font(.system(size: 17)).foregroundStyle(Theme.faint)
                    TextField("", text: $model.paletteQuery, prompt: Text(Loc.string("palette.placeholder")).foregroundStyle(Theme.faint))
                        .textFieldStyle(.plain).font(Theme.fontLG()).foregroundStyle(Theme.text)
                        .focused($focused)
                        .onSubmit { run(runnable) }
                    kbd("esc")
                }
                .padding(.horizontal, Theme.s3).frame(height: 52)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(sections) { section in
                                SmallCaps(text: Loc.string(section.kind.titleKey))
                                    .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
                                ForEach(section.items) { item in
                                    let on = runnable.indices.contains(selected) && runnable[selected].id == item.id
                                    PaletteRow(item: item, selected: on) { choose(item) }.id(item.id)
                                }
                            }
                            if sections.isEmpty {
                                Text(Loc.string("palette.empty")).font(Theme.fontSM()).foregroundStyle(Theme.faint)
                                    .frame(maxWidth: .infinity).padding(.vertical, Theme.s4)
                            }
                        }
                        .padding(.horizontal, 6).padding(.top, 0).padding(.bottom, 8)
                    }
                    .scrollIndicators(.hidden)
                    .frame(maxHeight: 460)
                    .onChange(of: selected) { _, n in if runnable.indices.contains(n) { proxy.scrollTo(runnable[n].id) } }
                }

                HStack(spacing: Theme.s3) {
                    Text("↑↓ " + Loc.string("palette.move")); Text("↩ " + Loc.string("palette.open"))
                    Spacer()
                    Text("⌘K")
                }
                .font(Theme.fontXS()).foregroundStyle(Theme.faint)
                .padding(.horizontal, Theme.s3).frame(height: 36)
                .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
            }
            .frame(width: 640)
            .background(ZStack { Blur(material: .hudWindow); Theme.panel.opacity(0.9) })
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusXl))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusXl).strokeBorder(Theme.line, lineWidth: 1))
            .shadow(Theme.shadowLg)
            .padding(.top, 120)
            .onKeyPress(.downArrow) { selected = min(selected + 1, max(runnable.count - 1, 0)); return .handled }
            .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
            .onKeyPress(.escape) { session.paletteOpen = false; return .handled }
        }
        .onAppear { focused = true; selected = 0 }
        .onChange(of: query) { _, _ in selected = 0 }
    }

    private func run(_ items: [PaletteItem]) {
        guard items.indices.contains(selected) else { return }
        choose(items[selected])
    }

    private func choose(_ item: PaletteItem) {
        guard item.enabled else { return }
        session.paletteOpen = false
        switch item.action {
        case .goTo(let offset): actions.goTo(offset: offset)
        case .run(let cmd): actions.perform(cmd)
        case .ask(let question): actions.askUniverse(question)
        case .none: break
        }
    }

    private func kbd(_ s: String) -> some View {
        Text(s).font(Theme.mono(11)).foregroundStyle(Theme.faint)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.lineSoft))
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    private var title: Text {
        let ns = item.title as NSString
        var out = Text("")
        var pos = 0
        for r in item.matched {
            if r.lowerBound > pos { out = Text("\(out)\(Text(ns.substring(with: NSRange(location: pos, length: r.lowerBound - pos))))") }
            out = Text("\(out)\(Text(ns.substring(with: NSRange(location: r.lowerBound, length: r.count))).foregroundColor(Theme.accent).fontWeight(.semibold))")
            pos = r.upperBound
        }
        if pos < ns.length { out = Text("\(out)\(Text(ns.substring(from: pos)))") }
        return out
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                leading.frame(width: 22)
                HStack(spacing: 8) {
                    title.font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                    if !item.detail.isEmpty { Text(item.detail).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1) }
                    Spacer(minLength: 0)
                }
                if let s = item.shortcut { key(s) } else if selected && item.enabled { key("↩") }
            }
            .padding(.horizontal, 10).frame(height: 44)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(selected ? Theme.accentTint : (hover && item.enabled ? Theme.raised : .clear)))
            .opacity(item.enabled ? 1 : 0.55)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
    }

    @ViewBuilder private var leading: some View {
        switch item.kind {
        case .scene:
            RoundedRectangle(cornerRadius: 3).fill(Theme.sceneColour(item.colour ?? .other)).frame(width: 3, height: 20)
        case .character:
            Text(Theme.initials(item.title)).font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.bg)
                .frame(width: 22, height: 22).background(Circle().fill(Theme.avatarColour(item.title)))
        case .command:
            Image(systemName: item.action.symbol).font(.system(size: Theme.iconS)).foregroundStyle(Theme.muted)
        case .assistant:
            Image(systemName: "sparkles").font(.system(size: Theme.iconS)).foregroundStyle(Theme.muted)
        }
    }

    private func key(_ s: String) -> some View {
        Text(s).font(Theme.mono(11)).foregroundStyle(Theme.faint)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.lineSoft))
    }
}

private extension PaletteAction {
    var symbol: String {
        if case .run(let c) = self { return c.symbol }
        return "circle"
    }
}
