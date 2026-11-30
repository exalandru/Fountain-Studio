import FountainAppModel
import SwiftUI

/// The inspector's Stats tab (mockup state `stats`, `.st-*`): every figure is `session.analysis.digest`, the Core statistics
/// of the production pagination computed with the analysis off the main actor; this view only draws them.
struct StatsTab: View {
    let session: SessionModel
    let actions: DocumentWindowController

    var body: some View {
        let d = session.analysis.digest
        VStack(alignment: .leading, spacing: Theme.s3) {
            Summary(digest: d)
            runtime(d)
            actionDialogue(d)
            scenes(d)
            if d.sceneCount > 0 {
                SceneLengths(digest: d, current: session.currentSceneIndex) { actions.goTo(offset: $0) }
            }
            if !d.cast.isEmpty {
                CastRanking(cast: d.cast) { actions.openBible(character: $0.name) }
            }
            footer
        }
    }

    private func header(_ key: String, tag: String? = nil) -> some View {
        HStack(spacing: 8) {
            SmallCaps(text: Loc.string(key))
            Spacer(minLength: 0)
            if let tag { Tag(text: tag, mono: true) }
        }
    }

    private func ratio(_ minutes: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale.current
        f.maximumFractionDigits = 1
        f.minimumFractionDigits = 0
        return Loc.format("stats.runtime.ratio", f.string(from: NSNumber(value: minutes)) ?? String(minutes))
    }

    private func runtime(_ d: StatsDigest) -> some View {
        HStack(spacing: 8) {
            SmallCaps(text: Loc.string("stats.runtime"))
            Spacer(minLength: 0)
            Tag(text: ratio(d.minutesPerPage), mono: true)
            SheetButton(title: Loc.string("stats.runtime.change"), kind: .ghost, small: true) { actions.openGeneralSettings() }
                .help(Loc.string("stats.runtime.change.help"))
        }
    }

    private func percent(_ n: Int) -> String { Loc.format("stats.percent", n) }

    private func actionDialogue(_ d: StatsDigest) -> some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            header("stats.actionDialogue")
            SplitBar(parts: [(Theme.accent, d.actionPercent), (Theme.violet, d.dialoguePercent)])
            FlowLayout(spacing: 6) {
                Tag(text: Loc.string("stats.action"), dot: Theme.accent, detail: percent(d.actionPercent))
                Tag(text: Loc.string("stats.dialogue"), dot: Theme.violet, detail: percent(d.dialoguePercent))
            }
        }
    }

    private func label(_ kind: SceneColourKind, mixedLabel: Bool) -> String {
        switch kind {
        case .interior: return Loc.string("stats.int")
        case .exterior: return Loc.string("stats.ext")
        case .mixed: return Loc.string("stats.intExt")
        case .day: return Loc.string("stats.day")
        case .night: return Loc.string("stats.night")
        case .other, .plain: return Loc.string("stats.other")
        }
    }

    private func scenes(_ d: StatsDigest) -> some View {
        // The mockup shows INT / EXT / INT-EXT; scenes whose heading has none of them are counted apart, only when there are some.
        let intExt = d.intExt.filter { $0.kind != .other || $0.count > 0 }
        return VStack(alignment: .leading, spacing: Theme.s2) {
            header("stats.h.scenes")
            SplitBar(parts: intExt.map { (Theme.sceneColour($0.kind), $0.count) })
            FlowLayout(spacing: 6) {
                ForEach(intExt, id: \.kind) { Tag(text: label($0.kind, mixedLabel: true), dot: Theme.sceneColour($0.kind), detail: "\($0.count)") }
            }
            SplitBar(parts: d.timeOfDay.map { (Theme.sceneColour($0.kind), $0.count) })
            FlowLayout(spacing: 6) {
                ForEach(d.timeOfDay, id: \.kind) { Tag(text: label($0.kind, mixedLabel: false), dot: Theme.sceneColour($0.kind), detail: "\($0.count)") }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            SheetButton(title: "CSV", symbol: "square.and.arrow.up", small: true) { actions.exportStatistics(csv: true) }
                .help(Loc.string("stats.export.csv.help"))
            SheetButton(title: "JSON", symbol: "square.and.arrow.up", small: true) { actions.exportStatistics(csv: false) }
                .help(Loc.string("stats.export.json.help"))
        }
        .padding(.top, 4)
    }
}

// MARK: Key figures

private struct Summary: View {
    let digest: StatsDigest

    private func cell(_ value: String, _ key: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Theme.mono(20).weight(.semibold)).tracking(-0.4).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.7)
            Text(Loc.string(key)).font(Theme.fontXS()).foregroundStyle(Theme.muted).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                cell(StatsSummary.grouped(digest.pages), "stats.k.pages")
                cell("≈ " + StatsSummary.grouped(digest.minutes), "stats.k.minutes")
                cell(StatsSummary.grouped(digest.scenes), "stats.k.scenes")
            }
            HStack(spacing: 8) {
                cell(StatsSummary.grouped(digest.words), "stats.k.words")
                cell(StatsSummary.grouped(digest.characters), "stats.k.characters")
                cell(StatsSummary.grouped(digest.locations), "stats.k.locations")
            }
            HStack(spacing: 10) {
                Text(StatsSummary.grouped(digest.dialogueLines)).font(Theme.mono(15).weight(.semibold)).tracking(-0.3).foregroundStyle(Theme.text)
                Text(Loc.string("stats.k.dialogueLines")).font(Theme.fontXS()).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail)
                    .layoutPriority(-1)
                Spacer(minLength: 0)
                Tag(text: Loc.format("stats.avgScene", digest.averageScene), mono: true)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
        }
    }
}

// MARK: Split bar

/// `.st-split`: 10 high capsule, parts in proportion to their value, 2 pt apart; parts of 0 are left out.
private struct SplitBar: View {
    let parts: [(Color, Int)]

    var body: some View {
        GeometryReader { proxy in
            let shown = parts.filter { $0.1 > 0 }
            let total = shown.reduce(0) { $0 + $1.1 }
            let room = max(0, proxy.size.width - 2 * CGFloat(max(0, shown.count - 1)))
            HStack(spacing: 2) {
                ForEach(shown.indices, id: \.self) { i in
                    Rectangle().fill(shown[i].0).frame(width: total > 0 ? room * CGFloat(shown[i].1) / CGFloat(total) : 0)
                }
            }
            .frame(width: proxy.size.width, height: 10, alignment: .leading)
            .background(Theme.sunken)
            .clipShape(Capsule())
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }
}

// MARK: Scene lengths

private struct SceneLengths: View {
    let digest: StatsDigest
    let current: Int?
    let go: (Int) -> Void
    @State private var hovered: Int?
    private let height: CGFloat = 96

    private var columns: [StatsDigest.Column] { digest.acts.flatMap(\.columns) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(spacing: 8) {
                SmallCaps(text: Loc.string("stats.lengths")).lineLimit(1)
                Spacer(minLength: 0)
                Tag(text: Loc.format("stats.longest", digest.longest), mono: true)
            }
            GeometryReader { proxy in
                chart(width: proxy.size.width)
            }
            .frame(height: height + (digest.hasActs ? 20 : 0))
        }
    }

    private func chart(width: CGFloat) -> some View {
        let layout = StatsChartLayout.layout(actSizes: digest.acts.map { $0.columns.count }, width: Double(width))
        let cols = columns
        let maxE = Double(digest.maxEighths)
        let slots = layout.slots
        return VStack(alignment: .leading, spacing: 4) {
            Canvas { context, size in
                let base = size.height - 0.5
                context.fill(Path(CGRect(x: 0, y: base, width: size.width, height: 1)), with: .color(Theme.line))
                for x in layout.separators {
                    context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: base)), with: .color(Theme.line))
                }
                for (i, slot) in slots.enumerated() where i < cols.count {
                    let col = cols[i]
                    let h = max(4, (0.12 + Double(col.eighths) / maxE * 0.84) * Double(base))
                    let rect = CGRect(x: slot.x, y: Double(base) - h, width: slot.width, height: h)
                    let path = Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(topLeading: 3, bottomLeading: 0, bottomTrailing: 0, topTrailing: 3))
                    let isCurrent = col.sceneIndex == current
                    context.fill(path, with: .color(Theme.sceneColour(col.colour).opacity(i == hovered || isCurrent ? 1 : 0.85)))
                    if isCurrent {
                        context.stroke(Path(roundedRect: rect.insetBy(dx: -1, dy: -1), cornerRadius: 3), with: .color(Theme.accent), lineWidth: 2)
                    } else if i == hovered {
                        context.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3), with: .color(Theme.text), lineWidth: 1)
                    }
                }
            }
            .frame(height: height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hovered = StatsChartLayout.index(at: Double(p.x), in: slots)
                case .ended: hovered = nil
                }
            }
            .pointerStyle(hovered != nil ? .link : nil)
            .onTapGesture { location in
                if let i = StatsChartLayout.index(at: Double(location.x), in: slots), i < cols.count { go(cols[i].offset) }
            }
            .overlay(alignment: .topLeading) { tooltip(slots: slots, cols: cols, width: width) }
            .accessibilityElement()
            .accessibilityLabel(Loc.string("stats.chart.label"))
            if digest.hasActs {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(layout.actSpans.enumerated()), id: \.offset) { i, span in
                        Text(digest.acts.filter { !$0.columns.isEmpty }[i].label ?? "")
                            .font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                            .frame(width: max(0, CGFloat(span.width)), alignment: .leading)
                            .offset(x: CGFloat(span.x))
                    }
                }
                .frame(height: 16, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder
    private func tooltip(slots: [StatsChartLayout.Slot], cols: [StatsDigest.Column], width: CGFloat) -> some View {
        if let i = hovered, i < cols.count, i < slots.count {
            let c = cols[i]
            let text = Loc.format("stats.tip", c.number, c.title, c.length)
            // Centred over the column, kept inside the chart (the width of the text is estimated: 6.3 pt a character).
            let estimated = CGFloat(text.count) * 6.3 + 18
            let centre = CGFloat(slots[i].x + slots[i].width / 2)
            let left = min(max(0, centre - estimated / 2), max(0, width - estimated))
            Text(text).font(Theme.fontXS()).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
                .shadow(Theme.shadow)
                .offset(x: left, y: -28)
                .allowsHitTesting(false)
        }
    }
}

// MARK: Characters

private struct CastRanking: View {
    let cast: [StatsDigest.Cast]
    let open: (StatsDigest.Cast) -> Void
    @State private var expanded = false
    private let top = 8

    var body: some View {
        let shown = expanded ? cast : Array(cast.prefix(top))
        let maxLines = max(1, cast.map(\.lines).max() ?? 1)
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(spacing: 8) {
                SmallCaps(text: Loc.string("stats.h.characters"))
                Spacer(minLength: 0)
                Tag(text: Loc.string("stats.byLines"), mono: true)
            }
            LazyVStack(spacing: 0) {
                ForEach(shown) { c in CastRow(cast: c, maxLines: maxLines) { open(c) } }
            }
            if cast.count > top {
                SheetButton(
                    title: expanded ? Loc.string("stats.showLess") : Loc.format("stats.showAll", cast.count), kind: .ghost, small: true
                ) { expanded.toggle() }
            }
        }
    }
}

private struct CastRow: View {
    let cast: StatsDigest.Cast
    let maxLines: Int
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(cast.name).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Text("\(cast.lines)").font(Theme.mono(Theme.fontXSSize)).foregroundStyle(Theme.text)
                }
                GeometryReader { proxy in
                    Capsule().fill(Theme.sunken)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Theme.accent.opacity(0.75)).frame(width: proxy.size.width * CGFloat(cast.lines) / CGFloat(maxLines))
                        }
                }
                .frame(height: 6)
                Text(Loc.count("stats.cast.words", cast.words) + " · " + Loc.count("stats.scenes", cast.scenes))
                    .font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(hover ? Theme.raised : .clear))
            .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
        .help(Loc.string("stats.cast.open"))
    }
}
