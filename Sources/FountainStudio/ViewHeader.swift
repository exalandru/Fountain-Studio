import FountainAppModel
import SwiftUI

/// `.vhead` of the mockup: title + tags on the left, controls on the right.
struct ViewHeader<Controls: View>: View {
    let title: String
    let tags: [String]
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        HStack(spacing: Theme.s2) {
            Text(title).font(Theme.fontLG(.semibold)).foregroundStyle(Theme.text).lineLimit(1).fixedSize(horizontal: true, vertical: false).layoutPriority(2)
            // A tag gives way (tail ellipsis) before the controls overflow the header.
            ForEach(tags, id: \.self) { Tag(text: $0, truncates: true) }
            Spacer(minLength: Theme.s2)
            controls()
        }
        .padding(.horizontal, Theme.s5).padding(.top, Theme.s4).padding(.bottom, Theme.s2)
    }
}

/// `.vlab`: the small uppercase label before a control.
struct ViewLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(Theme.fontXS(.semibold)).tracking(0.96).foregroundStyle(Theme.faint)
    }
}

/// `.av`: round initials in a stable colour.
struct Avatar: View {
    let name: String
    var size: CGFloat = 24
    var ring: Color?

    var body: some View {
        Text(Theme.initials(name)).font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(Theme.bg)
            .frame(width: size, height: size)
            .background(Circle().fill(Theme.avatarColour(name)))
            .background(Circle().fill(ring ?? .clear).padding(-2))
    }
}

/// A quiet message in the middle of a view.
struct QuietMessage: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.fontMD()).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
