import AppKit
import FountainAppModel
import SwiftUI

/// The peek card (mockup state `peek`, `.pk-card`): portrait, name and role, where the sheet appears per script, three
/// real lines, last seen, Open in Bible. Instant: no spinner, no provider tag. On the desk it is drawn as the mockup's card
/// (352 wide, `--panel`, 2 px accent left border); in a popover the popover is the frame.
struct PeekCardView: View {
    let card: PeekCard
    let image: NSImage?
    /// The window's script: a quote from it goes to the scene (`arrow.right`), another opens its script (`arrow.up.right`).
    let currentPath: String?
    var inPopover = false
    let open: (SceneRef) -> Void
    let openInBible: () -> Void

    static let width: CGFloat = 352

    var body: some View {
        Column(spacing: 14) {
            HStack(spacing: 14) {
                Portrait(name: card.name, image: image, initialsSize: 19)
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.name).font(Theme.fontLG(.semibold)).tracking(-0.17).foregroundStyle(Theme.text).lineLimit(1)
                    if !card.subtitle.isEmpty {
                        Text(card.subtitle).font(Theme.fontXS()).foregroundStyle(Theme.muted).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            if !card.appearances.isEmpty {
                Column(spacing: 6) {
                    SmallCaps(text: Loc.string("peek.appearsIn"))
                    ForEach(card.appearances) { script in
                        AppearsRow(script: script, isPlace: card.isPlace)
                    }
                }
            }
            if !card.quotes.isEmpty {
                Column(spacing: 6) {
                    SmallCaps(text: Loc.string(card.isPlace ? "peek.scenesHere" : "peek.inTheirWords"))
                    ForEach(Array(card.quotes.enumerated()), id: \.offset) { _, quote in
                        CiteBlock(quote: quote, sameScript: quote.scene.path == currentPath) { open(quote.scene) }
                    }
                }
            }
            if let last = card.lastSeen {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SmallCaps(text: Loc.string("peek.lastSeen"))
                    Text([last.label, last.place].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(Theme.fontSM()).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
            HStack(spacing: 8) {
                Text(Loc.string("peek.hint")).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
                Spacer(minLength: 0)
                SheetButton(title: Loc.string("peek.openInBible"), symbol: "book.closed", small: true, action: openInBible)
            }
            .padding(.top, 12)
            .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
        }
        .padding(.top, 16).padding(.horizontal, 18).padding(.bottom, 14)
        .frame(width: Self.width)
        .background {
            if !inPopover {
                RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.panel)
                    .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.line))
                    .overlay(alignment: .leading) {
                        UnevenRoundedRectangle(topLeadingRadius: Theme.radiusLg, bottomLeadingRadius: Theme.radiusLg)
                            .fill(Theme.accent).frame(width: 2)
                    }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// `.pk-sc`: collection colour bar, script name, scene and line counts.
private struct AppearsRow: View {
    let script: PeekCard.Script
    let isPlace: Bool

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 3).fill(Color(hex: script.colour)).frame(width: 3, height: 18)
            Text(script.name).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Tag(text: Loc.count("stats.scenes", script.scenes), mono: true)
            if !isPlace { Tag(text: Loc.count("inspector.lines", script.lines), mono: true) }
        }
        .frame(height: 32)
    }
}

/// `.pj-cite`: script · scene, the quote in the script's face; the arrow says whether a click stays in this script.
struct CiteBlock: View {
    /// The script's name, the scene number and the quoted text.
    let script: String
    let sceneNumber: String
    let text: String
    let sameScript: Bool
    let open: () -> Void
    @State private var hover = false

    init(quote: SceneQuote, sameScript: Bool, open: @escaping () -> Void) {
        self.init(script: quote.scene.script, sceneNumber: quote.scene.number, text: quote.text, sameScript: sameScript, open: open)
    }

    /// The citation of an answer (plan step 7): the same block as a peek's line.
    init(script: String, sceneNumber: String, text: String, sameScript: Bool, open: @escaping () -> Void) {
        self.script = script
        self.sceneNumber = sceneNumber
        self.text = text
        self.sameScript = sameScript
        self.open = open
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 0) {
                    Text(script).fontWeight(.medium).foregroundStyle(Theme.muted)
                    Text(" · " + Loc.format("peek.scene", sceneNumber)).foregroundStyle(Theme.faint)
                }
                .font(.system(size: 11.5)).lineLimit(1).truncationMode(.tail)
                Text("“" + text + "”").font(.courierPrime(size: 12.5, bold: false)).foregroundStyle(Theme.text)
                    .lineSpacing(3).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8).padding(.bottom, 8).padding(.leading, 11).padding(.trailing, 28)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(hover ? Theme.accentTint : Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(hover ? Theme.accentLine : Theme.lineSoft))
            .overlay(alignment: .topTrailing) {
                Image(systemName: sameScript ? "arrow.right" : "arrow.up.right").font(.system(size: 11))
                    .foregroundStyle(hover ? Theme.accent : Theme.faint).padding(.top, 9).padding(.trailing, 9)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .onHover { hover = $0 }
        .help(sameScript ? Loc.string("peek.goToScene") : Loc.format("peek.opens", script))
    }
}

extension DocumentWindowController {
    /// The card's SwiftUI view for sheet `card`, wired to this window.
    func peekCardView(_ card: PeekCard, inPopover: Bool) -> PeekCardView {
        let image = card.image.flatMap { document_?.bibleThumbnail($0, maxPixel: 200) }
        return PeekCardView(
            card: card, image: image, currentPath: session.projectScriptPath, inPopover: inPopover,
            open: { [weak self] ref in
                self?.controller.dismissPeek()
                self?.openScene(inScript: ref.path, offset: ref.offset)
            },
            openInBible: { [weak self] in self?.openBibleSheet(card.id) })
    }
}
