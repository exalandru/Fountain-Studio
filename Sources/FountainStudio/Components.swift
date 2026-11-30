import FountainAppModel
import SwiftUI

/// Every clickable control shows the pointing hand (SwiftUI `pointerStyle`, which also wins over the cursor rects of
/// the text view under the floating bars) and, with `hover == .lift`, a hover state for controls that draw none of their
/// own (`.ib:hover` of the mockup: a lighter fill). One style for the whole app: call sites say `.buttonStyle(.hand)`.
struct HandButtonStyle: ButtonStyle {
    enum Hover { case none, lift }
    var hover: Hover = .none
    var radius: CGFloat = Theme.radius

    func makeBody(configuration: Configuration) -> some View {
        HandButtonBody(configuration: configuration, hover: hover, radius: radius)
    }
}

private struct HandButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let hover: HandButtonStyle.Hover
    let radius: CGFloat
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .fill(hover == .lift && hovering && enabled ? Theme.text.opacity(0.08) : .clear)
                    .allowsHitTesting(false))
            .onHover { hovering = $0 }
            .pointerStyle(enabled ? .link : nil)
    }
}

extension ButtonStyle where Self == HandButtonStyle {
    /// Pointing hand only: the control draws its own hover state.
    static var hand: HandButtonStyle { HandButtonStyle() }
    /// Pointing hand and a lighter fill on hover.
    static var handLift: HandButtonStyle { HandButtonStyle(hover: .lift) }
}

extension View {
    /// The pointing hand over a view that is clicked through a tap gesture instead of a `Button`.
    func handCursor() -> some View { pointerStyle(.link) }
}

/// Square control of the size system (L = 32). `on` = accent tint, `bare` = no border until hovered.
struct IconButton: View {
    let symbol: String
    var help: String = ""
    var on = false
    var bare = false
    var disabled = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .regular))
                .frame(width: Theme.hL, height: Theme.hL)
                .foregroundStyle(on ? Theme.accent : (hover && !disabled ? Theme.text : Theme.muted))
                // `.ib.bare` comes after `.ib.on` in the mockup's CSS: a bare button that is on keeps only the accent icon.
                .background(
                    RoundedRectangle(cornerRadius: Theme.radius)
                        .fill(bare ? (hover && !disabled ? Theme.raised : .clear) : (on ? Theme.accentTint : (hover && !disabled ? Theme.raised : Theme.sunken))))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radius)
                        .strokeBorder(bare ? .clear : (on ? Theme.accentLine : Theme.line), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
        }
        .buttonStyle(.hand)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// `.tag` of the mockup: 22 high pill.
struct Tag: View {
    enum Style { case plain, acc, live, warn, down }
    let text: String
    var style: Style = .plain
    var mono = false
    var dot: Color?
    /// An SF Symbol before the text (the lock of the revision tag).
    var symbol: String?
    var height: CGFloat = Theme.hTag
    /// Shrinks with a tail ellipsis instead of keeping its ideal width (a tag beside a fixed button in a
    /// fixed-width column: an ideal width wider than the column widens the whole column and clips it).
    var truncates = false
    /// A figure after the text, in the mono face (`INT <12>` of the Stats legends).
    var detail: String?

    private var fg: Color {
        switch style {
        case .plain: return Theme.muted
        case .acc: return Theme.accent
        case .live: return Theme.live
        case .warn: return Theme.warn
        case .down: return Theme.down
        }
    }
    private var bg: Color {
        switch style {
        case .plain: return Theme.raised
        case .acc: return Theme.accentTint
        case .live: return Theme.liveTint
        case .warn: return Theme.warnTint
        case .down: return Theme.downTint
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .medium)) }
            Text(text).font(mono ? Theme.mono(Theme.fontXSSize) : Theme.fontXS()).lineLimit(1).truncationMode(.tail)
            if let detail { Text(detail).font(Theme.mono(Theme.fontXSSize)).lineLimit(1).padding(.leading, -2) }
        }
        .padding(.horizontal, 9)
        .frame(height: height)
        .foregroundStyle(fg)
        .background(Capsule().fill(bg))
        .fixedSize(horizontal: !truncates, vertical: true)
    }
}

/// `.seg`: segmented control, 32 high, selected segment raised.
struct Segmented<Value: Hashable>: View {
    struct Item { let value: Value; let title: String; var symbol: String?; var disabled = false; var help = ""; var count: Int? }
    let items: [Item]
    @Binding var selection: Value
    var full = false
    var height: CGFloat = Theme.hL
    @State private var hovered: Value?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.value) { item in
                let on = item.value == selection
                Button {
                    if !item.disabled { selection = item.value }
                } label: {
                    HStack(spacing: 7) {
                        if let symbol = item.symbol { Image(systemName: symbol).font(.system(size: Theme.iconS - 1)) }
                        Text(item.title).font(Theme.fontSM()).lineLimit(1).fixedSize()
                        if let count = item.count { Text("\(count)").font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.faint) }
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: full ? .infinity : nil)
                    .frame(height: height - 6)
                    .foregroundStyle(on ? Theme.text : (hovered == item.value && !item.disabled ? Theme.text : Theme.muted))
                    .background(
                        RoundedRectangle(cornerRadius: 6).fill(on ? Theme.raised : .clear)
                            .shadow(color: on ? Theme.shadowSm.color : .clear, radius: Theme.shadowSm.radius, y: Theme.shadowSm.y))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.hand)
                .opacity(item.disabled ? 0.4 : 1)
                .onHover { hovered = $0 ? item.value : nil }
                .help(item.help)
            }
        }
        .padding(2)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line, lineWidth: 1))
        .fixedSize(horizontal: !full, vertical: true)
    }
}

/// `.fld`: 32 high search field with an optional key hint.
struct FilterField: View {
    let placeholder: String
    @Binding var text: String
    var hint: String?
    var focus: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: Theme.iconS - 1)).foregroundStyle(Theme.faint)
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.faint))
                .textFieldStyle(.plain)
                .font(Theme.fontSM())
                .foregroundStyle(Theme.text)
                .focused(focus)
            if let hint, text.isEmpty { Text(hint).font(Theme.mono(11)).foregroundStyle(Theme.faint) }
        }
        .padding(.horizontal, 10)
        .frame(height: Theme.hL)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// `.h`: uppercase section label.
struct SmallCaps: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(Theme.fontXS(.semibold)).tracking(0.96).foregroundStyle(Theme.faint)
    }
}

/// Wrapping row of views (the mockup's `.tags`).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = arrange(width: bounds.width, subviews)
        for (i, f) in r.frames.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: .unspecified)
        }
    }
    private func arrange(width: CGFloat, _ subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        var frames: [CGRect] = []
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (CGSize(width: maxX, height: y + rowH), frames)
    }
}

/// Blurred translucent surface (floating line bar, palette).
struct Blur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .withinWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

extension View {
    func shadow(_ s: Theme.Shadow) -> some View { shadow(color: s.color, radius: s.radius, y: s.y) }
}

/// A column of full-width children, `spacing` apart. A custom layout instead of `VStack(alignment: .leading)`:
/// SwiftUI answers the explicit-alignment questions of nested stacks by laying the children out again at every
/// level, and a deep inspector (stacks in stacks in stacks) then stops responding. Nothing here asks.
struct Column: Layout {
    var spacing: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        var height: CGFloat = 0
        for (i, s) in subviews.enumerated() {
            if i > 0 { height += spacing }
            height += s.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for s in subviews {
            let h = s.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            s.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: h))
            y += h + spacing
        }
    }
}

/// A label column of fixed width and a value that takes the rest (the mockup's `.kv` row), tops aligned.
struct KeyValueRow: Layout {
    var labelWidth: CGFloat = 96
    var gap: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? 300
        let value = subviews[1].sizeThatFits(ProposedViewSize(width: max(width - labelWidth - gap, 1), height: nil))
        let label = subviews[0].sizeThatFits(ProposedViewSize(width: labelWidth, height: nil))
        return CGSize(width: width, height: max(value.height, label.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let valueWidth = max(bounds.width - labelWidth - gap, 1)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: labelWidth, height: nil))
        subviews[1].place(
            at: CGPoint(x: bounds.minX + labelWidth + gap, y: bounds.minY), anchor: .topLeading,
            proposal: ProposedViewSize(width: valueWidth, height: nil))
    }
}
