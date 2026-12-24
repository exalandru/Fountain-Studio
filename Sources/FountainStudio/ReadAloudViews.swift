import FountainAI
import FountainAppModel
import FountainCore
import Observation
import SwiftUI

// The reading bar, the first-use question and the options (mockup states `ra*`), and the speech provider picker they
// share with the voices sheet and Settings.

// MARK: - Provider picker

struct SpeechProviderIcon: View {
    let provider: SpeechProvider

    private var file: String? {
        switch provider {
        case .mistral: "mistral"
        case .elevenlabs: "elevenlabs"
        case .google: "gemini"
        case .local, .mac: nil
        }
    }

    var body: some View {
        Group {
            if let file, let image = ProviderIcons.image(named: file) {
                Image(nsImage: image).renderingMode(.template).resizable().scaledToFit()
            } else {
                Image(systemName: provider == .mac ? "desktopcomputer" : "server.rack").resizable().scaledToFit()
            }
        }
        .foregroundStyle(Theme.text)
        .frame(width: Theme.iconL, height: Theme.iconL)
        .accessibilityHidden(true)
    }
}

private struct SpeechMenuAnchor: PreferenceKey {
    struct Entry {
        var bounds: Anchor<CGRect>
        var selected: SpeechProvider
        var providers: [SpeechProvider]
        var choose: @MainActor (SpeechProvider) -> Void
    }
    static let defaultValue: [String: Entry] = [:]
    static func reduce(value: inout [String: Entry], nextValue: () -> [String: Entry]) { value.merge(nextValue()) { a, _ in a } }
}

/// The closed picker: the provider's icon and name. Its list is drawn by the container (`speechMenu`).
struct SpeechPicker: View {
    let id: String
    let provider: SpeechProvider
    var providers: [SpeechProvider] = SpeechProvider.allCases
    @Binding var open: String?
    let choose: @MainActor (SpeechProvider) -> Void

    var body: some View {
        Button { open = open == id ? nil : id } label: {
            HStack(spacing: 8) {
                HStack(spacing: 9) {
                    SpeechProviderIcon(provider: provider)
                    Text(provider.displayName).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Theme.muted)
            }
            .padding(.leading, 12).padding(.trailing, 10).frame(minWidth: 150, minHeight: Theme.hL, maxHeight: Theme.hL)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hand).fixedSize()
        .accessibilityLabel(Loc.string("speech.settings.provider") + ": " + provider.displayName)
        .anchorPreference(key: SpeechMenuAnchor.self, value: .bounds) {
            [id: SpeechMenuAnchor.Entry(bounds: $0, selected: provider, providers: providers, choose: choose)]
        }
    }
}

extension View {
    /// Draws the list of the open `SpeechPicker` below it (above when there is no room), over everything in this view.
    func speechMenu(open: Binding<String?>) -> some View {
        overlayPreferenceValue(SpeechMenuAnchor.self) { entries in
            if let id = open.wrappedValue, let entry = entries[id] {
                GeometryReader { proxy in SpeechMenuList(entry: entry, control: proxy[entry.bounds], size: proxy.size, open: open) }
            }
        }
    }
}

private struct SpeechMenuList: View {
    let entry: SpeechMenuAnchor.Entry
    let control: CGRect
    let size: CGSize
    @Binding var open: String?
    @State private var hovered: SpeechProvider?

    var body: some View {
        let width: CGFloat = 340
        let height = CGFloat(entry.providers.count) * 32 + 12
        let y = control.maxY + 4 + height > size.height - 8 ? control.minY - height - 4 : control.maxY + 4
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle()).onTapGesture { open = nil }
            VStack(spacing: 0) {
                ForEach(entry.providers, id: \.self) { provider in
                    Button {
                        open = nil
                        entry.choose(provider)
                    } label: {
                        HStack(spacing: 10) {
                            SpeechProviderIcon(provider: provider)
                            Text(provider.displayName).font(Theme.fontSM()).foregroundStyle(Theme.text)
                            Spacer(minLength: Theme.s2)
                            Text(Loc.string("speech.providerNote." + provider.rawValue)).font(Theme.fontXS()).foregroundStyle(Theme.faint)
                        }
                        .lineLimit(1)
                        .padding(.horizontal, 10).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 6).fill(hovered == provider ? Theme.accentTint : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.hand)
                    .onHover { hovered = $0 ? provider : nil }
                    .accessibilityAddTraits(provider == entry.selected ? .isSelected : [])
                }
            }
            .padding(6)
            .frame(width: width)
            .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.panel.opacity(0.98)))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.line))
            .shadow(color: Theme.shadowLg.color, radius: Theme.shadowLg.radius, y: Theme.shadowLg.y)
            .offset(x: max(12, min(control.minX, size.width - width - 12)), y: y)
        }
    }
}

/// `.ra-pop`: the popover surface.
private struct ReadingCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(ZStack { Blur(material: .hudWindow); Theme.panel.opacity(0.96) })
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusLg))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.line, lineWidth: 1))
            .shadow(Theme.shadowLg)
    }
}

/// A key pasted in a reading popover or in Settings.
struct SpeechKeyField: View {
    let placeholder: String
    @Binding var text: String
    var width: CGFloat?
    var submit: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.horizontal").font(.system(size: Theme.iconS - 2)).foregroundStyle(Theme.muted)
            SecureField(placeholder, text: $text).textFieldStyle(.plain).font(Theme.fontSM()).onSubmit(submit)
        }
        .padding(.horizontal, 10).frame(width: width, height: Theme.hL)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
    }
}

// MARK: - First use

/// The answer being prepared to the first Play. Nothing is sent from here.
@MainActor
@Observable
final class FirstUseModel {
    var natural = true
    var provider: SpeechProvider
    var keyDraft = ""
    @ObservationIgnored private let service: SpeechService
    private let settings: SpeechSettings

    init(service: SpeechService, settings: SpeechSettings) {
        self.service = service
        self.settings = settings
        provider = settings.provider == .mac ? .mistral : settings.provider
    }

    var found: (key: String, shared: Bool)? { service.key(settings, provider: provider) }
    private var typed: String { keyDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canStart: Bool { !natural || !provider.keyRequired || !typed.isEmpty || found != nil }

    /// Stores the choice (and the key typed, in the Keychain).
    func commit() {
        var next = service.store.load()
        next.provider = natural ? provider : .mac
        next.firstUseAnswered = true
        if natural, !typed.isEmpty {
            service.store.setKey(typed, for: provider, settings: &next, keys: service.keys())
            service.forgetVoices()
        } else {
            service.store.save(next)
        }
        keyDraft = ""
    }
}

struct FirstUseView: View {
    @Bindable var model: FirstUseModel
    @Bindable var reading: ReadAloudController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Loc.string("reading.title")).font(Theme.fontMD(.semibold)).foregroundStyle(Theme.text).padding(.bottom, 10)
            choice(natural: true) {
                Group {
                    SpeechPicker(
                        id: "first", provider: model.provider, providers: SpeechProvider.allCases.filter { $0 != .mac },
                        open: $reading.menu
                    ) { model.provider = $0; model.keyDraft = "" }
                    .padding(.top, 8)
                    if let found = model.found {
                        Tag(text: Loc.string(found.shared ? "reading.first.keyShared" : "reading.first.keySaved"), style: .live, symbol: "checkmark")
                            .padding(.top, 8)
                    } else if model.provider.keyRequired {
                        SpeechKeyField(placeholder: Loc.string("reading.first.pasteKey"), text: $model.keyDraft)
                            .padding(.top, 10)
                    }
                }
                .opacity(model.natural ? 1 : 0.45)
            }
            choice(natural: false) { EmptyView() }
            HStack(spacing: 10) {
                Text(Loc.string("reading.first.once")).font(Theme.fontXS()).foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                SheetButton(title: Loc.string("reading.first.start"), symbol: "play.fill", kind: .primary, disabled: !model.canStart) {
                    reading.answerFirstUse()
                }
            }
            .padding(.top, 4)
        }
        .padding(Theme.s3)
        .frame(width: 392)
        .modifier(ReadingCard())
    }

    private func choice(natural: Bool, @ViewBuilder _ extra: () -> some View) -> some View {
        let on = model.natural == natural
        return VStack(alignment: .leading, spacing: 0) {
            // The choice is a button; the controls under it are its neighbours, not its content.
            Button { model.natural = natural } label: {
                HStack(alignment: .top, spacing: 10) {
                    Circle().strokeBorder(on ? Theme.accent : Theme.faint, lineWidth: on ? 5 : 1.5).frame(width: 16, height: 16).padding(.top, 1)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(Loc.string(natural ? "reading.first.natural" : "reading.first.mac")).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text)
                        Text(Loc.string(natural ? "reading.first.naturalHint" : "reading.first.macHint")).font(Theme.fontXS()).foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.hand)
            .accessibilityAddTraits(on ? .isSelected : [])
            VStack(alignment: .leading, spacing: 0) { extra() }.padding(.leading, 26)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(on ? Theme.accentTint : Theme.sunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(on ? Theme.accentLine : Theme.lineSoft))
        .contentShape(Rectangle())
        .onTapGesture { model.natural = natural }
        .padding(.bottom, 8)
    }
}

// MARK: - Options

struct ReadingOptionsView: View {
    @Bindable var reading: ReadAloudController

    var body: some View {
        let settings = reading.settings
        VStack(spacing: 0) {
            row("reading.options.read") {
                Segmented(
                    items: [.init(value: false, title: Loc.string("reading.options.everything")), .init(value: true, title: Loc.string("reading.options.dialogue"))],
                    selection: Binding(get: { settings.dialogueOnly }, set: { reading.setDialogueOnly($0) }))
            }
            row("reading.options.stopAt") {
                Segmented(
                    items: [.init(value: false, title: Loc.string("reading.options.endOfScript")), .init(value: true, title: Loc.string("reading.options.endOfScene"))],
                    selection: Binding(get: { settings.stopAtSceneEnd }, set: { reading.setStopAtSceneEnd($0) }))
            }
            row("reading.options.speed") {
                Segmented(
                    items: SpeechSettings.speeds.map { .init(value: $0, title: $0.formatted() + "×") },
                    selection: Binding(get: { settings.speed }, set: { reading.setSpeed($0) }))
            }
            row("reading.options.names") {
                Switch(on: settings.announceNames) { reading.setAnnounceNames(!settings.announceNames) }
                    .accessibilityLabel(Loc.string("reading.options.names"))
            }
            row("reading.options.voices") {
                SpeechPicker(id: "options", provider: settings.provider, open: $reading.menu) { reading.setProvider($0) }
            }
        }
        .padding(.vertical, 6)
        .frame(width: 420)
        .modifier(ReadingCard())
    }

    private func row(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(Loc.string(title)).font(Theme.fontSM()).foregroundStyle(Theme.text).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
        .padding(.horizontal, 14).frame(minHeight: 44)
    }
}

// MARK: - The bar

/// `.av`: the 24 pt disc of a speaker ("" = narrator).
struct SpeakerAvatar: View {
    let name: String

    var body: some View {
        Text(name.isEmpty ? Loc.string("reading.narratorInitial") : String(Theme.initials(name).prefix(1)))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(name.isEmpty ? Theme.muted : Theme.bg)
            .frame(width: 24, height: 24)
            .background(Circle().fill(name.isEmpty ? Theme.raised : Theme.avatarColour(name)))
            .accessibilityHidden(true)
    }
}

struct ReadingBar: View {
    @Bindable var reading: ReadAloudController

    var body: some View {
        VStack(spacing: 0) {
            if let failure = reading.failure { errorRow(failure) }
            HStack(spacing: 6) {
                IconButton(symbol: "backward.end.fill", help: Loc.string("reading.previous") + " (⌥⌘←)", bare: true) { reading.previous() }
                playButton
                IconButton(symbol: "forward.end.fill", help: Loc.string("reading.next") + " (⌥⌘→)", bare: true) { reading.next() }
                divider
                now
                Tag(text: providerTag, style: reading.settings.provider.keyRequired ? .acc : .plain)
                divider
                SheetButton(title: Loc.string("reading.voices"), symbol: "person.2", kind: .ghost) {
                    reading.openVoices(for: reading.currentUnit?.speaker ?? "")
                }
                IconButton(symbol: "slider.horizontal.3", help: Loc.string("reading.options"), on: reading.optionsOpen, bare: true) {
                    reading.menu = nil
                    reading.optionsOpen.toggle()
                }
                IconButton(symbol: "xmark", help: Loc.string("reading.stop") + " (esc)", bare: true) { reading.stop() }
            }
            .padding(6)
        }
        .background(ZStack { Blur(material: .hudWindow); Theme.panel.opacity(0.86) })
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusXl))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusXl).strokeBorder(Theme.line, lineWidth: 1))
        .shadow(Theme.shadow)
        .fixedSize()
    }

    private var divider: some View { Rectangle().fill(Theme.line).frame(width: 1, height: 20).padding(.horizontal, 4) }

    private var providerTag: String {
        switch reading.settings.provider {
        case .mac: Loc.string("reading.onThisMac")
        case .google: "Gemini"
        case let provider: provider.displayName
        }
    }

    private var playButton: some View {
        let preparing = reading.player.phase == .preparing
        let label = Loc.string(reading.isRunning ? "reading.pause" : "reading.resume")
        return Button { reading.toggle() } label: {
            Group {
                if preparing {
                    ReadingSpinner()
                } else {
                    Image(systemName: reading.isRunning ? "pause.fill" : "play.fill").font(.system(size: 14))
                }
            }
            .frame(width: Theme.hL, height: Theme.hL)
            .foregroundStyle(Theme.bg)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.accent))
            .contentShape(Rectangle())
        }
        .buttonStyle(.handLift)
        .help(label + " (⌥⌘R)")
        .accessibilityLabel(preparing ? Loc.string("reading.preparing") : label)
    }

    private var now: some View {
        let unit = reading.currentUnit
        let name = unit?.speaker?.uppercased() ?? ""
        var detail = [reading.voiceName, unit?.scene.map { Loc.format("reading.scene", $0) } ?? ""].filter { !$0.isEmpty }
        if reading.player.stale { detail = [Loc.string("reading.edited")] }
        return HStack(spacing: 10) {
            SpeakerAvatar(name: name)
            VStack(alignment: .leading, spacing: 1) {
                Text(name.isEmpty ? Loc.string("reading.narrator") : name).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text)
                Text(detail.joined(separator: " · ")).font(.system(size: 11))
                    .foregroundStyle(reading.voiceMissing ? Theme.warn : Theme.faint)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).frame(width: 232)
        .help([reading.voiceMissing ? Loc.string("reading.voiceMissing") : "", reading.languageNote].filter { !$0.isEmpty }.joined(separator: " "))
        .accessibilityElement(children: .combine)
    }

    private func errorRow(_ failure: ReadingFailure) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: Theme.iconL - 2)).foregroundStyle(Theme.warn)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(failure.title).font(Theme.fontSM()).foregroundStyle(Theme.text)
                if !failure.hint.isEmpty { Text(failure.hint).font(Theme.fontXS()).foregroundStyle(Theme.faint) }
            }
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(failure.detail)
            SheetButton(title: Loc.string("reading.fix.\(failure.fix)"), small: true) { reading.fixFailure() }
            if reading.settings.provider != .mac {
                SheetButton(title: Loc.string("reading.continueWithMac"), small: true) { reading.continueWithMacVoices() }
            }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 10)
        // The bar keeps the width of its controls: the message wraps inside it.
        .frame(width: 624)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
    }
}

/// The turning ring of the play button while the first line is on its way; still with Reduce Motion.
private struct ReadingSpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turned = false

    var body: some View {
        ZStack {
            Circle().stroke(Theme.bg.opacity(0.25), lineWidth: 2)
            Circle().trim(from: 0, to: 0.25).stroke(Theme.bg, lineWidth: 2)
                .rotationEffect(.degrees(turned ? 360 : 0))
        }
        .frame(width: 14, height: 14)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { turned = true }
        }
    }
}
