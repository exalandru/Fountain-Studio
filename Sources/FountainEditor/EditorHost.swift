import AppKit
import FountainCore

/// Minimal floating line bar: the Fountain element of the caret line as a segmented control plus
/// the ⇥ / ↩ hints (final visuals come with the window shell, Step 5).
@MainActor
public final class LineBarView: NSVisualEffectView {
    let segments = NSSegmentedControl()
    let hint = NSTextField(labelWithString: "")
    let label = NSTextField(labelWithString: "Line")
    weak var controller: FountainEditorController?

    static let titles: [BarElement: String] = [
        .scene: "Scene", .action: "Action", .character: "Character", .dialogue: "Dialogue",
        .parenthetical: "Parenthetical", .transition: "Transition",
    ]

    public init(controller: FountainEditorController) {
        self.controller = controller
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(srgbRed: 0x23 / 255, green: 0x2c / 255, blue: 0x3a / 255, alpha: 1).cgColor
        label.font = .systemFont(ofSize: 12)
        label.textColor = NSColor(srgbRed: 0x5f / 255, green: 0x6d / 255, blue: 0x80 / 255, alpha: 1)
        hint.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        hint.textColor = label.textColor
        segments.segmentCount = BarElement.allCases.count
        segments.trackingMode = .selectOne
        segments.segmentStyle = .rounded
        for (i, e) in BarElement.allCases.enumerated() { segments.setLabel(Self.titles[e] ?? e.rawValue, forSegment: i) }
        segments.target = self
        segments.action = #selector(segmentClicked)
        let stack = NSStackView(views: [label, segments, hint])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func segmentClicked() {
        let i = segments.selectedSegment
        guard i >= 0, let controller else { return }
        if controller.setElement(BarElement.allCases[i]) { controller.textView.window?.makeFirstResponder(controller.textView) }
    }

    /// Updates the selected segment and the hints from the caret line.
    public func refresh() {
        guard let controller else { return }
        let current = controller.currentElement
        if let current, let i = BarElement.allCases.firstIndex(of: current) {
            segments.selectedSegment = i
        } else {
            segments.selectedSegment = -1
        }
        let tab = LineBarModel.tabNext(current)
        let ret = current.map { LineBarModel.returnNext($0) }
        let back = LineBarModel.tabPrevious(current)
        hint.stringValue =
            "⇥ \(Self.titles[tab] ?? "")   ⇧⇥ \(Self.titles[back] ?? "")"
            + (ret.map { "   ↩ \(Self.titles[$0] ?? "")" } ?? "")
    }
}

/// The editor in a view: scroll view + floating line bar. Used by the bare test window.
@MainActor
public final class EditorHostView: NSView {
    public let controller: FountainEditorController
    public let lineBar: LineBarView
    let progress = NSProgressIndicator()
    let progressLabel = NSTextField(labelWithString: "Laying out pages…")
    let progressBox = NSVisualEffectView()

    /// `showsLineBar: false` when the host window draws its own line bar (the app shell).
    public init(controller: FountainEditorController, showsLineBar: Bool = true) {
        self.controller = controller
        self.lineBar = LineBarView(controller: controller)
        lineBar.isHidden = !showsLineBar
        super.init(frame: controller.scrollView.frame)
        controller.scrollView.frame = bounds
        controller.scrollView.autoresizingMask = [.width, .height]
        addSubview(controller.scrollView)
        lineBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lineBar)
        NSLayoutConstraint.activate([
            lineBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            lineBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),
        ])
        controller.onSelectionOrTextChanged = { [weak self] in self?.lineBar.refresh() }
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progressLabel.font = .systemFont(ofSize: 12)
        progressLabel.textColor = DeskTokens.muted.nsColor
        progressBox.material = .hudWindow
        progressBox.blendingMode = .withinWindow
        progressBox.state = .active
        progressBox.wantsLayer = true
        progressBox.layer?.cornerRadius = 12
        progressBox.isHidden = true
        let stack = NSStackView(views: [progressLabel, progress])
        stack.orientation = .vertical
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        progressBox.addSubview(stack)
        progressBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(progressBox)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: progressBox.leadingAnchor), stack.trailingAnchor.constraint(equalTo: progressBox.trailingAnchor),
            stack.topAnchor.constraint(equalTo: progressBox.topAnchor), stack.bottomAnchor.constraint(equalTo: progressBox.bottomAnchor),
            progress.widthAnchor.constraint(equalToConstant: 220),
            progressBox.centerXAnchor.constraint(equalTo: centerXAnchor), progressBox.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        controller.onLayoutProgress = { [weak self] fraction in
            guard let self else { return }
            if let fraction {
                self.progress.doubleValue = fraction
                self.progressBox.isHidden = false
                self.progressBox.displayIfNeeded()
            } else {
                self.progressBox.isHidden = true
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    public override func layout() {
        super.layout()
        controller.applyGeometry()
    }
}

/// A bare window hosting the editor (the Step 3 test window).
@MainActor
public enum EditorWindow {
    /// Keeps the size it was given: AppKit shrinks a titled window to the screen when it is shown, and the tests measure the
    /// layout at a given size whatever the screen of the machine.
    private final class BareWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }


    public static func make(controller: FountainEditorController, size: NSSize = NSSize(width: 1100, height: 900), title: String = "Editor") -> NSWindow {
        let window = BareWindow(
            contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: size),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        let host = EditorHostView(controller: controller)
        window.contentView = host
        window.backgroundColor = DeskTokens.bg.nsColor
        window.appearance = NSAppearance(named: .darkAqua)
        window.makeFirstResponder(controller.textView)
        return window
    }
}
