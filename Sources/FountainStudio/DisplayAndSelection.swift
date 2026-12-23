import FountainAppModel
import FountainEditor
import SwiftUI

/// The Display options popover (mockup state `view`): 300 wide, under the eye button of the toolbar.
struct DisplayOptionsView: View {
    let session: SessionModel
    let actions: DocumentWindowController

    private func row(_ title: String, key: String? = nil, on: Bool, disabled: Bool = false, _ command: AppCommand) -> some View {
        HStack(spacing: 10) {
            Text(title).font(Theme.fontSM()).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
            if let key { Text(key).font(Theme.mono(11)).foregroundStyle(Theme.faint) }
            Switch(on: on) { actions.perform(command) }.disabled(disabled)
        }
        .padding(.horizontal, 14).frame(minHeight: 36)
    }

    private func heading(_ key: String) -> some View {
        Text(Loc.string(key).uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.66).foregroundStyle(Theme.faint)
            .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 4).frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let d = session.display
        VStack(spacing: 0) {
            heading("display.writing")
            row(Loc.string("display.focus"), key: "⇧⌘F", on: session.focusMode, .focusMode)
            row(Loc.string("display.typewriter"), key: "⌥⌘T", on: d.typewriter, .typewriterMode)
            Rectangle().fill(Theme.lineSoft).frame(height: 1).padding(.vertical, 6)
            heading("display.show")
            row(Loc.string("settings.formatted"), on: d.formatted, .toggleFormatted)
            row(Loc.string("display.sceneNumbers"), on: d.sceneNumbers, .toggleSceneNumbers)
            row(Loc.string("display.sectionsSynopses"), on: d.sectionsAndSynopses, .toggleSectionsAndSynopses)
            row(Loc.string("display.notes"), on: d.notes, .toggleNotes)
            row(Loc.string("display.boneyard"), on: d.boneyard, .toggleBoneyard)
            Rectangle().fill(Theme.lineSoft).frame(height: 1).padding(.vertical, 6)
            HStack {
                Text(Loc.string("display.paper")).font(Theme.fontSM()).foregroundStyle(Theme.text)
                Spacer()
                Segmented(
                    items: [.init(value: false, title: Loc.string("display.night")), .init(value: true, title: Loc.string("display.white"))],
                    selection: Binding(get: { d.paperWhite }, set: { actions.perform($0 ? .paperWhite : .paperNight) }), height: Theme.hS)
            }
            .padding(.horizontal, 14).frame(minHeight: 36)
            HStack {
                Text(Loc.string("display.textSize")).font(Theme.fontSM()).foregroundStyle(Theme.text)
                Spacer()
                StepperControl(
                    value: ZoomSteps.label(d.zoom),
                    minusDisabled: d.zoom <= ZoomSteps.minimum + 0.0001, plusDisabled: d.zoom >= ZoomSteps.maximum - 0.0001,
                    minus: { actions.perform(.zoomOut) }, plus: { actions.perform(.zoomIn) })
            }
            .padding(.horizontal, 14).frame(minHeight: 36)
        }
        .padding(.vertical, 6)
        .frame(width: 300)
        .background(ZStack { Blur(material: .hudWindow); Theme.panel.opacity(0.94) })
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusLg))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).strokeBorder(Theme.line, lineWidth: 1))
        .shadow(Theme.shadowLg)
    }
}

/// `.sw`: 34 x 20 switch.
struct Switch: View {
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? Theme.accentLine : Theme.line).frame(width: 34, height: 20)
                Circle().fill(on ? Color.white : Theme.muted).frame(width: 14, height: 14).padding(3)
            }
            .animation(.easeOut(duration: 0.15), value: on)
        }
        .buttonStyle(.hand)
    }
}

/// The selection tool (mockup state `sel`): B I U, a divider, then Synonyms / Rewrite / Ask… (the assistant, Step 9).
struct SelectionBar: View {
    let session: SessionModel
    let actions: DocumentWindowController

    private func fmt(_ label: some View, _ mark: String, _ help: String, _ command: AppCommand) -> some View {
        let lit = session.litMarks.contains(mark)
        return Button { actions.perform(command) } label: {
            label.frame(width: Theme.hS, height: Theme.hS)
                .foregroundStyle(lit ? Theme.accent : Theme.text)
                .background(RoundedRectangle(cornerRadius: Theme.radius).fill(lit ? Theme.raised : .clear))
        }
        .buttonStyle(.handLift)
        .help(help)
    }

    /// Synonyms / Rewrite / Ask…: the assistant's tools on the selection; the open one is lit.
    private func tool(_ title: String, _ kind: ToolSession.Kind, symbol: String? = nil) -> some View {
        let lit = actions.assistant.tool?.kind == kind
        return Button { actions.assistant.openTool(kind) } label: {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: Theme.iconS - 1)) }
                Text(title).font(Theme.fontXS())
            }
            .padding(.horizontal, 10).frame(height: Theme.hS)
            .foregroundStyle(lit ? Theme.accent : Theme.text)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(lit ? Theme.accentTint : .clear))
            .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
        }
        .buttonStyle(.handLift)
        .help(Loc.string("assistant.\(kind.rawValue).help"))
    }

    var body: some View {
        HStack(spacing: 4) {
            fmt(Text("B").font(.system(size: 13, weight: .semibold)), "bold", Loc.string("menu.format.bold") + " (⌘B)", .formatBold)
            fmt(Text("I").font(.system(size: 13, weight: .medium)).italic(), "italic", Loc.string("menu.format.italic") + " (⌘I)", .formatItalic)
            fmt(Text("U").font(.system(size: 13, weight: .medium)).underline(), "underline", Loc.string("menu.format.underline") + " (⌘U)", .formatUnderline)
            Rectangle().fill(Theme.line).frame(width: 1).padding(.vertical, 4).padding(.horizontal, 2)
            tool(Loc.string("selection.synonyms"), .synonyms)
            tool(Loc.string("selection.rewrite"), .rewrite)
            tool(Loc.string("selection.ask"), .ask, symbol: "sparkles")
            Rectangle().fill(Theme.line).frame(width: 1).padding(.vertical, 4).padding(.horizontal, 2)
            Button { actions.perform(.readSelection) } label: {
                Image(systemName: "play.fill").font(.system(size: 11)).frame(width: Theme.hS, height: Theme.hS)
                    .foregroundStyle(Theme.text).contentShape(Rectangle())
            }
            .buttonStyle(.handLift)
            .help(Loc.string("menu.playback.readSelection"))
            .accessibilityLabel(Loc.string("menu.playback.readSelection"))
        }
        .padding(4)
        .background(ZStack { Blur(material: .hudWindow); Theme.panel.opacity(0.86) })
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line, lineWidth: 1))
        .shadow(Theme.shadow)
        .fixedSize()
    }
}
