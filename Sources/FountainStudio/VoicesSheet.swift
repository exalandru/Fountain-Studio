import FountainAI
import FountainAppModel
import FountainCore
import Observation
import SwiftUI

// Reading voices (mockup states `racast` and `rabible`): who reads with which voice, samples of real lines, and the
// character sheet's "Reading voice".

extension FountainDocument {
    /// "Suggest again": forgets the choices for `provider`. The sheets' go in ONE project undo step.
    func forgetReadingVoices(_ roles: [String], provider: SpeechProvider) {
        let sheets = Set(roles.compactMap { readingSheet(for: $0).flatMap { $0.readingVoices[provider.rawValue] == nil ? nil : $0.id } })
        if !sheets.isEmpty {
            editBible("bible.undo.readingVoice") { bible in
                for i in bible.entries.indices where sheets.contains(bible.entries[i].id) {
                    bible.entries[i].readingVoices[provider.rawValue] = nil
                    bible.entries[i].updatedAt = BibleEdits.now()
                }
                return true
            }
        }
        try? updateCompanions { set in
            var changed = false
            for role in roles {
                let key = BibleModel.key(role)
                guard var chosen = set.project.readingVoices[key], chosen[provider.rawValue] != nil else { continue }
                chosen[provider.rawValue] = nil
                set.project.readingVoices[key] = chosen.isEmpty ? nil : chosen
                changed = true
            }
            return changed ? .project : []
        }
    }
}

/// The first line a role says in the script; nil when it says none.
func sampleLine(_ units: [ReadingUnit], role: String) -> String? {
    units.first { unit in
        role.isEmpty ? unit.speaker == nil && unit.kind != .name : unit.speaker.map(BibleModel.key) == BibleModel.key(role)
    }?.text
}

@MainActor
@Observable
final class VoicesModel {
    let roles: [ReadingRole]
    var selected: String
    var search = ""
    var allLanguages = false
    private(set) var voices: [SpeechVoice] = []
    private(set) var loading = false
    private(set) var error: ReadingFailure?
    private(set) var settings: SpeechSettings
    /// The role and voice being sampled.
    private(set) var sampling: String?
    /// Bumped by every change of a choice: the cast is read from the document, which is not observed.
    private(set) var revision = 0
    private var units: [ReadingUnit]
    let language: String?
    @ObservationIgnored private weak var owner: ReadAloudController?
    @ObservationIgnored private var listing: Task<Void, Never>?

    init(owner: ReadAloudController, text: String, select: String?) {
        self.owner = owner
        let units = readingUnits(parseScreenplay(text))
        self.units = units
        language = scriptLanguage(units)
        var roles = readingRoles(units)
        let wanted = select.map(BibleModel.key)
        // A sheet of the project that says nothing in this script can still be given a voice.
        if let wanted, !wanted.isEmpty, !roles.contains(where: { $0.name == wanted }) { roles.append(ReadingRole(name: wanted, lines: 0)) }
        self.roles = roles
        selected = wanted ?? ""
        settings = owner.service().store.load()
    }

    var document: FountainDocument? { owner?.document }

    var cast: ReadingCast {
        _ = revision
        let names = roles.map(\.name)
        let chosen = document?.chosenReadingVoices(names, provider: settings.provider) ?? [:]
        return ReadingCast.resolve(roles: names, voices: voices, chosen: chosen, language: language)
    }

    func name(of id: String) -> String { voices.first { $0.id == id }?.name ?? id }

    var shownVoices: [SpeechVoice] {
        var list = voices
        if !allLanguages, let language {
            let speaking = list.filter { $0.speaks(language) }
            if !speaking.isEmpty { list = speaking }
        }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return query.isEmpty ? list : list.filter { ($0.name + " " + $0.detail).lowercased().contains(query) }
    }

    /// What the list says before its voices: the account has none, or none speaks the script's language.
    var note: String? {
        guard !loading, error == nil else { return nil }
        if voices.isEmpty {
            return settings.provider == .local || settings.provider == .mac ? nil : Loc.format("reading.voices.none", settings.provider.displayName)
        }
        return unspokenLanguage(language, voices: voices).map { Loc.format("reading.noLanguageVoice", $0) }
    }

    /// One list request, made because the author opened the sheet or chose a provider (R1); kept for the session.
    func load() {
        listing?.cancel()
        error = nil
        guard let owner else { return }
        let service = owner.service()
        if let known = service.knownVoices(settings) {
            voices = known
            return
        }
        voices = []
        loading = true
        let settings = settings
        listing = Task { [weak self] in
            do {
                let listed = try await service.voices(settings)
                guard let self, !Task.isCancelled else { return }
                self.voices = listed
                self.loading = false
            } catch {
                guard let self, !Task.isCancelled, !(error is CancellationError) else { return }
                self.error = speechFailure(error as? SpeechError ?? SpeechError(.badAnswer), provider: settings.provider)
                self.loading = false
            }
        }
    }

    func providerChanged() {
        guard let owner else { return }
        let next = owner.service().store.load()
        guard next.provider != settings.provider else { return }
        settings = next
        sampling = nil
        owner.stopSample()
        loading = false
        load()
    }

    func textChanged() {
        sampling = nil
    }

    func choose(_ voice: SpeechVoice) {
        guard let document else { return }
        if !document.setReadingVoice(voice.id, role: selected, provider: settings.provider) {
            error = ReadingFailure(title: Loc.string("reading.voices.readOnly"))
        }
        revision += 1
    }

    var hasChoices: Bool { !cast.chosen.isEmpty || !cast.missing.isEmpty }

    func suggestAgain() {
        document?.forgetReadingVoices(roles.map(\.name), provider: settings.provider)
        revision += 1
    }

    func canSample(_ role: String) -> Bool { sampleLine(units, role: role) != nil }

    /// A real line of `role` with `voice`.
    func sample(role: String, voice: String) {
        guard let owner, let line = sampleLine(units, role: role) else { return }
        let id = role + "\u{0}" + voice
        if sampling == id {
            sampling = nil
            owner.stopSample()
            return
        }
        sampling = id
        error = nil
        owner.sample(line, role: role, voice: voice, settings: settings) { [weak self] failure in
            self?.sampling = nil
            self?.error = failure
        }
    }

    func isSampling(_ role: String, _ voice: String) -> Bool { sampling == role + "\u{0}" + voice }

    func cancel() { listing?.cancel() }
}

/// `.ra-s`: the small listen button.
private struct SampleButton: View {
    let playing: Bool
    var disabled = false
    let label: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: playing ? "stop.fill" : "play.fill").font(.system(size: 11))
                .frame(width: Theme.hS, height: Theme.hS)
                .foregroundStyle(playing || hover ? Theme.accent : Theme.muted)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.sunken))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(playing || hover ? Theme.accentLine : Theme.line))
                .contentShape(Rectangle())
        }
        .buttonStyle(.hand)
        .disabled(disabled).opacity(disabled ? 0.4 : 1)
        .onHover { hover = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct VoicesSheetView: View {
    @Bindable var model: VoicesModel
    @Bindable var reading: ReadAloudController
    let session: SessionModel
    @FocusState private var searching: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 5 / 255, green: 7 / 255, blue: 10 / 255).opacity(0.55)
                .contentShape(Rectangle())
                .onTapGesture { reading.closeVoices() }
            GeometryReader { geo in
                let shape = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: Theme.radiusXl, bottomTrailingRadius: Theme.radiusXl, topTrailingRadius: 0)
                VStack(spacing: 0) {
                    header
                    HStack(spacing: 0) {
                        cast.frame(width: 400)
                        voiceList
                    }
                    footer
                }
                .frame(width: min(1020, geo.size.width - 24), height: min(700, geo.size.height))
                .background(Theme.bg)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Theme.line))
                .shadow(Theme.shadowLg)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(.top, Theme.toolbarH)
            Button("") { if reading.menu == nil { reading.closeVoices() } else { reading.menu = nil } }
                .keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(Loc.string("reading.voices.title")).font(Theme.fontLG(.semibold)).foregroundStyle(Theme.text)
            Tag(text: session.memberScriptName ?? session.title, mono: true, truncates: true)
            Spacer()
            Tag(text: Loc.string(session.isProjectMember ? "reading.voices.acrossProject" : "reading.voices.withScript"))
        }
        .padding(.horizontal, Theme.s4).frame(height: 60)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private var cast: some View {
        let cast = model.cast
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(model.roles) { role in
                    let voice = cast.voices[role.name] ?? ""
                    let missing = cast.missing[role.name] != nil
                    let title = role.name.isEmpty ? Loc.string("reading.narrator") : role.name
                    HStack(spacing: 12) {
                        // A button of its own, beside the sample's: reachable with VoiceOver and the keyboard.
                        Button { model.selected = role.name } label: {
                            HStack(spacing: 12) {
                                SpeakerAvatar(name: role.name)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(title).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                                    Text(role.name.isEmpty ? Loc.string("reading.voices.narratorHint") : Loc.count("inspector.lines", role.lines))
                                        .font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(model.name(of: voice)).font(Theme.fontSM()).foregroundStyle(Theme.muted).lineLimit(1)
                                    Text(Loc.string(missing ? "reading.voices.missing" : cast.chosen.contains(role.name) ? "reading.voices.chosen" : "reading.voices.suggested"))
                                        .font(.system(size: 11)).foregroundStyle(missing ? Theme.warn : Theme.faint).lineLimit(1)
                                }
                                .help(missing ? Loc.string("reading.voiceMissing") : "")
                            }
                            .frame(maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.hand)
                        .accessibilityAddTraits(model.selected == role.name ? .isSelected : [])
                        SampleButton(
                            playing: model.isSampling(role.name, voice), disabled: !model.canSample(role.name) || model.voices.isEmpty,
                            label: Loc.format("reading.voices.listen", title)
                        ) { model.sample(role: role.name, voice: voice) }
                    }
                    .padding(.horizontal, 10).frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: Theme.radius).fill(model.selected == role.name ? Theme.accentTint : .clear))
                }
            }
            .padding(.vertical, Theme.s3).padding(.horizontal, Theme.s2)
        }
        .scrollIndicators(.never)
        .background(Theme.panel)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1) }
    }

    private var voiceList: some View {
        let cast = model.cast
        let current = cast.voices[model.selected]
        return VStack(spacing: 12) {
            HStack(spacing: Theme.s2) {
                FilterField(placeholder: Loc.string("reading.voices.search"), text: $model.search, focus: $searching)
                SpeechPicker(id: "cast", provider: model.settings.provider, open: $reading.menu) { reading.setProvider($0) }
            }
            HStack {
                Segmented(
                    items: [.init(value: false, title: Loc.string("reading.voices.scriptLanguage")), .init(value: true, title: Loc.string("reading.voices.allLanguages"))],
                    selection: $model.allLanguages)
                Spacer()
                Tag(text: model.selected.isEmpty ? Loc.string("reading.voices.ofNarrator") : Loc.format("reading.voices.of", model.selected))
            }
            ScrollView {
                VStack(spacing: 0) {
                    if model.loading {
                        HStack(spacing: 8) { ProgressDot(); Text(Loc.string("reading.voices.loading")).font(Theme.fontSM()).foregroundStyle(Theme.muted) }
                            .padding(.top, Theme.s3)
                    }
                    if let note = model.note {
                        Text(note).font(Theme.fontSM()).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    ForEach(model.shownVoices) { voice in row(voice, cast: cast, current: current) }
                }
                .padding(.bottom, Theme.s3)
            }
            .scrollIndicators(.never)
            .padding(.horizontal, -10)
        }
        .padding(.horizontal, Theme.s4).padding(.top, Theme.s3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ voice: SpeechVoice, cast: ReadingCast, current: String?) -> some View {
        let on = current == voice.id
        let used = model.roles.filter { $0.name != model.selected && cast.voices[$0.name] == voice.id }
            .map { $0.name.isEmpty ? Loc.string("reading.narrator") : $0.name }
        return HStack(spacing: 12) {
            SampleButton(
                playing: model.isSampling(model.selected, voice.id), disabled: !model.canSample(model.selected),
                label: Loc.format("reading.voices.listen", voice.name)
            ) { model.sample(role: model.selected, voice: voice.id) }
            VStack(alignment: .leading, spacing: 1) {
                Text(voice.name).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(voice.detail).font(Theme.fontXS()).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Spacer(minLength: 0)
            if !used.isEmpty { Tag(text: used.joined(separator: ", "), truncates: true).frame(maxWidth: 220, alignment: .trailing) }
            Image(systemName: "checkmark").font(.system(size: Theme.iconS - 2)).foregroundStyle(Theme.accent)
                .frame(width: 20).opacity(on ? 1 : 0)
        }
        .padding(.horizontal, 10).frame(minHeight: 52)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(on ? Theme.accentTint : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.choose(voice) }
        .handCursor()
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityAction { model.choose(voice) }
    }

    private var footer: some View {
        HStack(spacing: Theme.s2) {
            if let error = model.error {
                Text([error.title, error.hint].filter { !$0.isEmpty }.joined(separator: " "))
                    .font(Theme.fontXS()).foregroundStyle(Theme.warn).lineLimit(2).help(error.detail)
            } else {
                Text(Loc.string(model.settings.provider.keyRequired ? "reading.voices.sampleBilled" : "reading.voices.sample"))
                    .font(Theme.fontXS()).foregroundStyle(Theme.faint)
            }
            Spacer()
            SheetButton(title: Loc.string("reading.voices.suggestAgain"), disabled: !model.hasChoices) { model.suggestAgain() }
            SheetButton(title: Loc.string("reading.voices.done"), kind: .primary) { reading.closeVoices() }
        }
        .padding(.horizontal, Theme.s4).frame(height: 64)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// The character sheet's "Reading voice". Shows what is known; lists nothing by itself (R1).
struct ReadingVoiceSection: View {
    let entry: BibleEntry
    let session: SessionModel
    let actions: DocumentWindowController
    /// The scripts in which the character speaks.
    let scripts: Int
    @State private var changed = 0

    var body: some View {
        let reading = actions.readAloud
        // The sheet's choice and the provider are read again after either changes, and the lines after the script does.
        _ = changed
        _ = session.analysisRevision
        let settings = reading.service().store.load()
        let provider = settings.provider
        let role = BibleModel.key(entry.name)
        let voices = reading.service().knownVoices(settings)
        let chosen = entry.readingVoices[provider.rawValue]
        let listed = voices.map { list in list.contains { $0.id == chosen } } ?? true
        let text = actions.controller.text
        let units = readingUnits(parseScreenplay(text))
        let names = readingRoles(units).map(\.name)
        let cast = ReadingCast.resolve(
            roles: names.contains(role) ? names : names + [role], voices: voices ?? [],
            chosen: actions.document_?.chosenReadingVoices(names + [role], provider: provider) ?? [:], language: scriptLanguage(units))
        let id = cast.voices[role] ?? chosen
        let name = id.map { id in voices?.first { $0.id == id }?.name ?? id }
        var detail = provider.displayName
        if scripts > 0 { detail += " · " + Loc.count("reading.voice.scripts", scripts) }
        return Column(spacing: 6) {
            Text(Loc.string("reading.voice.label")).font(Theme.fontXS()).foregroundStyle(Theme.muted)
            HStack(spacing: 10) {
                SampleButton(
                    playing: false, disabled: id == nil || sampleLine(units, role: role) == nil,
                    label: Loc.format("reading.voices.listen", name ?? entry.name)
                ) {
                    guard let id, let line = sampleLine(units, role: role) else { return }
                    reading.sample(line, role: role, voice: id, settings: settings) { failure in
                        if let failure { session.statusMessage = failure.title }
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(name ?? Loc.string("reading.voice.automatic")).font(Theme.fontSM(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(listed ? detail : Loc.string("reading.voiceMissing")).font(Theme.fontXS())
                        .foregroundStyle(listed ? Theme.faint : Theme.warn).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SheetButton(title: Loc.string("reading.voice.change"), small: true) { reading.openVoices(for: role) }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: Theme.radiusLg).fill(Theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.lineSoft))
        }
        .onReceive(NotificationCenter.default.publisher(for: .speechConfigChanged)) { _ in changed += 1 }
        .onChange(of: reading.voices == nil) { changed += 1 }
    }
}
