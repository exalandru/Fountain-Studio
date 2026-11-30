import AppKit
import FountainAI
import FountainAppModel
import FountainCore
import SwiftUI

/// The popover of the selection tools (mockup state `sel`): 380 wide, anchored under the selection, repeating the
/// source phrase. Dragging its header takes it out of the page into a floating panel; the pin keeps it there.
struct ToolPopoverCard: View {
    let tool: ToolSession
    let owner: AssistantController
    var inPanel = false
    @FocusState private var askFocused: Bool
    @State private var origin: CGRect = .zero

    private var title: String { Loc.string("assistant.\(tool.kind.rawValue).title") }

    var body: some View {
        VStack(spacing: 0) {
            header
            source
            content
            footer
        }
        .frame(width: 380)
        .background(ZStack { Blur(material: .hudWindow); Theme.panel.opacity(0.94) })
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusLg))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.line, lineWidth: 1))
        .shadow(inPanel ? Theme.shadowSm : Theme.shadow)
        .background(GeometryReader { g in Color.clear.onAppear { origin = g.frame(in: .global) }.onChange(of: g.frame(in: .global)) { _, f in origin = f } })
        .onExitCommand { owner.closeTool() }
        .onAppear { if tool.kind == .ask { askFocused = true } }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 6) {
            Text(title).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text)
            Spacer(minLength: 0)
            smallButton("pin", help: Loc.string("assistant.pin"), on: tool.pinned) { tool.pinned.toggle(); if tool.pinned && !tool.detached { detach() } }
            smallButton("xmark", help: Loc.string("assistant.close")) { owner.closeTool() }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .contentShape(Rectangle())
        // A drag of the header takes the card out of the page.
        .gesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .global).onChanged { _ in if !tool.detached { detach() } })
        .help(Loc.string("assistant.dragToDetach"))
    }

    private func detach() {
        guard let window = owner.window.window, let content = window.contentView else { owner.detachTool(); return }
        let rect = NSRect(x: origin.minX, y: content.bounds.height - origin.maxY, width: origin.width, height: origin.height)
        owner.detachTool(at: window.convertToScreen(rect).origin)
    }

    private func smallButton(_ symbol: String, help: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: Theme.iconS - 2))
                .frame(width: Theme.hS, height: Theme.hS)
                .foregroundStyle(on ? Theme.accent : Theme.muted)
                .background(RoundedRectangle(cornerRadius: Theme.radius).fill(on ? Theme.accentTint : Theme.sunken))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(on ? Theme.accentLine : Theme.line))
        }
        .buttonStyle(.plain).help(help)
    }

    /// The phrase in its sentence: the part of the line before and after, cut with an ellipsis, the selection marked.
    private var source: some View {
        let before = Self.tail(tool.lineBefore, 90), after = Self.head(tool.lineAfter, 90)
        return (Text(before) + Text(tool.text).foregroundColor(Theme.accent).bold() + Text(after))
            .font(Theme.mono(12)).foregroundStyle(Theme.muted).lineLimit(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.lineSoft))
            .padding(.horizontal, 14).padding(.bottom, 10)
    }

    static func tail(_ s: String, _ n: Int) -> String { s.count <= n ? s : "…" + s.suffix(n).drop(while: { !$0.isWhitespace }).description }
    static func head(_ s: String, _ n: Int) -> String { s.count <= n ? s : s.prefix(n).description + "…" }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch tool.kind {
            case .synonyms: synonymsBody
            case .rewrite: rewriteBody
            case .ask: askBody
            }
            if let error = tool.error {
                Text(error).font(Theme.fontXS()).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.bottom, 10)
    }

    private var status: some View {
        HStack(spacing: 8) {
            ProgressDot()
            Text(Loc.string(tool.phase == .reasoning ? "assistant.reasoning" : "assistant.generating")).font(Theme.fontXS()).foregroundStyle(Theme.muted)
        }
    }

    private var synonymsBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            if tool.busy { status }
            FlowLayout(spacing: 8) {
                ForEach(tool.results, id: \.self) { word in
                    Chip(text: word) { owner.replace(with: word, actionName: Loc.string("assistant.synonyms.undo")) }
                }
            }
        }
    }

    private var rewriteBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(RewriteTone.allCases, id: \.self) { t in
                        Button(Loc.string("assistant.tone." + t.rawValue)) { tool.tone = t; owner.saveTone(t, custom: tool.customStyle) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(Loc.string("assistant.tone")).foregroundStyle(Theme.faint)
                        Text(Loc.string("assistant.tone." + tool.tone.rawValue)).foregroundStyle(Theme.text)
                        Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Theme.faint)
                    }
                    .font(Theme.fontXS()).padding(.horizontal, 10).frame(height: Theme.hS)
                    .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                Spacer(minLength: 0)
                SheetButton(title: Loc.string("assistant.regenerate"), symbol: "arrow.clockwise", kind: .ghost, disabled: tool.busy) { tool.run() }
            }
            if tool.tone == .custom {
                TextField(Loc.string("assistant.tone.customPlaceholder"), text: Binding(get: { tool.customStyle }, set: { tool.customStyle = String($0.prefix(500)) }))
                    .textFieldStyle(.plain).font(Theme.fontSM()).padding(.horizontal, 10).frame(height: Theme.hS)
                    .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
                    .onSubmit { owner.saveTone(tool.tone, custom: tool.customStyle) }
            }
            if tool.busy { status }
            // The proposal: streamed while it is written, then the chosen variant.
            if !tool.preview.isEmpty || tool.busy {
                ScrollView {
                    Text(tool.results.isEmpty ? tool.preview : tool.results[min(tool.chosen, tool.results.count - 1)])
                        .font(Theme.mono(12.5)).foregroundStyle(Theme.text).lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 150)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.accentLine.opacity(0.6)))
            }
            if tool.results.count > 1 {
                HStack(spacing: 6) {
                    ForEach(Array(tool.results.enumerated()), id: \.offset) { i, _ in
                        Button { tool.chosen = i } label: {
                            Text("\(i + 1)").font(Theme.mono(12))
                                .frame(width: Theme.hS, height: Theme.hS)
                                .foregroundStyle(i == tool.chosen ? Theme.accent : Theme.muted)
                                .background(RoundedRectangle(cornerRadius: Theme.radius).fill(i == tool.chosen ? Theme.accentTint : Theme.sunken))
                                .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(i == tool.chosen ? Theme.accentLine : Theme.line))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                    SheetButton(title: Loc.string("assistant.reject"), kind: .ghost) { owner.closeTool() }
                    SheetButton(title: Loc.string("assistant.accept"), kind: .primary) {
                        owner.replace(with: tool.results[min(tool.chosen, tool.results.count - 1)], actionName: Loc.string("assistant.rewrite.undo"))
                    }
                }
            }
        }
    }

    private var askBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField(Loc.string("assistant.ask.placeholder"), text: Binding(get: { tool.question }, set: { tool.question = $0 }))
                    .textFieldStyle(.plain).font(Theme.fontSM()).focused($askFocused)
                    .padding(.horizontal, 10).frame(height: Theme.hL)
                    .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(askFocused ? Theme.accentLine : Theme.line))
                    .onSubmit(send)
                SheetButton(title: Loc.string("assistant.ask.send"), kind: .primary, disabled: tool.busy || tool.question.trimmingCharacters(in: .whitespaces).isEmpty, action: send)
            }
            if tool.busy { status }
            if !tool.preview.isEmpty {
                ScrollView {
                    Text(tool.preview).font(Theme.fontSM()).foregroundStyle(Theme.text).lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 200)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.raised))
                HStack {
                    Spacer()
                    SheetButton(title: Loc.string("assistant.copy"), symbol: "doc.on.doc", kind: .ghost) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(tool.preview, forType: .string)
                    }
                }
            }
        }
    }

    private func send() {
        guard !tool.busy, !tool.question.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        tool.run()
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(Loc.string("assistant.\(tool.kind.rawValue).hint")).font(.system(size: 11)).foregroundStyle(Theme.faint)
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Tag(text: footerTag, mono: true).layoutPriority(1)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
    }

    private var footerTag: String {
        let model = owner.profile.model
        guard let t = tool.elapsed else { return model }
        return model + " · " + String(format: "%.1f s", t)
    }
}

/// A synonym chip: a plain pill that lifts on hover.
struct Chip: View {
    let text: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(text).font(Theme.fontSM()).foregroundStyle(Theme.text)
                .padding(.horizontal, 12).frame(height: Theme.hS)
                .background(Capsule().fill(hover ? Theme.accentTint : Theme.raised))
                .overlay(Capsule().strokeBorder(hover ? Theme.accentLine : .clear))
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

/// The small pulsing dot of a running request.
struct ProgressDot: View {
    @State private var on = false
    var body: some View {
        Circle().fill(Theme.accent).frame(width: 7, height: 7).opacity(on ? 1 : 0.3)
            .onAppear { withAnimation(.easeInOut(duration: 0.7).repeatForever()) { on = true } }
    }
}

/// The popover taken out of the page: a floating panel that follows the author across windows, closed by its ×.
@MainActor
final class ToolPanel: NSPanel {
    init(session: ToolSession, owner: AssistantController, near: NSPoint?) {
        let size = NSSize(width: 380, height: session.kind == .synonyms ? 340 : 460)
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: ToolPopoverCard(tool: session, owner: owner, inPanel: true).frame(maxHeight: .infinity, alignment: .top).padding(.bottom, 6))
        host.sizingOptions = []
        contentView = host
        if let near { setFrameOrigin(near) } else { center() }
    }

    override var canBecomeKey: Bool { true }
}
