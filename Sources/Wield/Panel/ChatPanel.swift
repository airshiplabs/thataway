import AppKit
import Carbon.HIToolbox
import SwiftUI
import WieldCore

final class ChatPanel: NSPanel {
    var onCancel: (() -> Void)?

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: ChatView.width, height: 96),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, Int(event.keyCode) == kVK_Escape {
            onCancel?()
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let editAction: Selector? = switch (flags, event.charactersIgnoringModifiers) {
        case (.command, "x"): #selector(NSText.cut(_:))
        case (.command, "c"): #selector(NSText.copy(_:))
        case (.command, "v"): #selector(NSText.paste(_:))
        case (.command, "a"): #selector(NSText.selectAll(_:))
        case (.command, "z"): Selector(("undo:"))
        case ([.command, .shift], "z"), ([.command, .shift], "Z"): Selector(("redo:"))
        default: nil
        }
        if let editAction, firstResponder?.tryToPerform(editAction, with: nil) == true {
            return true
        }
        if flags == .command, event.charactersIgnoringModifiers == "w" {
            onCancel?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The panel gives up keyboard focus while a task runs, so its first click must reach the
/// button under it: Stop, Approve, or Continue. Otherwise that click only makes the panel key.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class ChatPanelController {
    private static let tallestPanel: CGFloat = ChatView.tallestTranscript + 160
    private static let cornerRadius: CGFloat = 20

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        return mask
    }

    private var panel: ChatPanel?
    private var highlight: SelectionHighlight?
    private var model: ChatViewModel?
    private var side: PanelPlacement.Side = .below
    private var visibleFrame: CGRect = .zero

    var isOpen: Bool { panel != nil }

    func show(
        anchorAppKitFrame anchor: CGRect,
        highlightsAnchor: Bool,
        chip: ChatChip?,
        appState: AppState,
        captureTask: Task<PointCapture?, Never>,
        reader: ElementReader,
        notice: String?,
        onOpenSettings: @escaping () -> Void
    ) {
        close()
        let model = ChatViewModel(chip: chip, appState: appState, captureTask: captureTask, reader: reader)
        model.errorText = notice
        model.onClose = { [weak self] in self?.close() }
        model.onOpenSettings = onOpenSettings
        model.onTakeKeyboard = { [weak self] in self?.takeKeyboard() }
        model.onReleaseKeyboard = { [weak self] in self?.releaseKeyboard() }

        let panel = ChatPanel()
        panel.onCancel = { [weak self, weak model] in
            if let model, model.canStopRun { model.stop() } else { self?.close() }
        }

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        background.wantsLayer = true
        background.layer?.cornerRadius = Self.cornerRadius
        background.layer?.borderWidth = 0.5
        background.layer?.borderColor = NSColor.separatorColor.cgColor

        let hosting = FirstClickHostingView(rootView: ChatView(model: model) { [weak self] height in
            self?.resize(toHeight: height)
        })
        hosting.sizingOptions = []
        hosting.frame = background.bounds
        hosting.autoresizingMask = [.width, .height]
        background.addSubview(hosting)
        panel.contentView = background

        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        visibleFrame = screen?.visibleFrame ?? anchor
        side = PanelPlacement.side(
            tallestPanelHeight: Self.tallestPanel,
            anchor: anchor,
            visibleFrame: visibleFrame
        )
        panel.setFrame(
            PanelPlacement.frame(
                panelSize: panel.frame.size,
                anchor: anchor,
                visibleFrame: visibleFrame,
                side: side
            ),
            display: true
        )
        if highlightsAnchor {
            let highlight = SelectionHighlight(appKitRect: anchor)
            highlight.orderFrontRegardless()
            self.highlight = highlight
        }
        self.panel = panel
        self.model = model
        panel.orderFrontRegardless()
        panel.makeKey()
        focusDraft(in: hosting, of: panel)
        model.beginInput()
    }

    /// Gives the draft field the keyboard before `show` returns. A SwiftUI focus request lands
    /// only after the field is in the panel, which can be after the user's first keys, and the
    /// panel drops keys that reach it with no text field focused.
    private func focusDraft(in hosting: NSView, of panel: NSPanel) {
        hosting.layoutSubtreeIfNeeded()
        let focused = Self.firstEditableField(in: hosting).map { panel.makeFirstResponder($0) } ?? false
        if !focused { Log.app.error("the chat panel's draft field did not take the keyboard") }
    }

    private static func firstEditableField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { firstEditableField(in: $0) }.first
    }

    /// Makes the panel key so the user's next keys reach the draft. A non-activating panel
    /// takes the keyboard without activating Wield, so this never calls `NSApp.activate`.
    func takeKeyboard() {
        panel?.makeKey()
    }

    /// Gives the keyboard back to the app in front while a task acts: orders the panel out and
    /// back without making it key, so the user's keys reach that app and pause the task.
    func releaseKeyboard() {
        guard let panel else { return }
        // With the default behavior the panel fades back in, and a click during the fade does
        // not reach its buttons.
        let behavior = panel.animationBehavior
        panel.animationBehavior = .none
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        panel.animationBehavior = behavior
    }

    func close() {
        model?.stop()
        model?.endDictation()
        panel?.orderOut(nil)
        panel = nil
        highlight?.orderOut(nil)
        highlight = nil
        model = nil
    }

    private func resize(toHeight height: CGFloat) {
        guard let panel, abs(panel.frame.height - height) > 0.5 else { return }
        let current = panel.frame
        let wantedY = side == .below ? current.maxY - height : current.minY
        let lowest = visibleFrame.minY + 8
        let highest = max(lowest, visibleFrame.maxY - height - 8)
        panel.setFrame(
            CGRect(
                x: current.minX,
                y: min(max(wantedY, lowest), highest),
                width: current.width,
                height: height
            ),
            display: true
        )
        panel.invalidateShadow()
    }
}

#if WIELD_TEST_HOOKS
extension ChatPanelController {
    var probe: [String: Any] {
        guard let panel, let model else { return ["open": false] }
        var result: [String: Any] = [
            "open": true,
            "visible": panel.isVisible,
            "frame": Probe.topLeft(appKitRect: panel.frame),
            "messages": model.messages.map { ["role": $0.role.rawValue, "text": $0.text] },
            "draft": model.draft,
            "streaming": model.isStreaming,
            "inputMode": model.inputMode.rawValue,
        ]
        result["chipTitle"] = model.chip?.title
        result["chipSnippet"] = model.chip?.snippet
        result["error"] = model.errorText
        if let loop = model.loop {
            var entry: [String: Any] = [
                "phase": Self.caseName(loop.phase), "stepsTaken": loop.stepsTaken, "status": loop.status,
                "canContinue": model.canContinue,
            ]
            if case let .ended(end) = loop.phase { entry["end"] = Self.caseName(end) }
            if case let .paused(why) = loop.phase { entry["pause"] = Self.caseName(why) }
            result["loop"] = entry
        }
        result["wieldKeyWindow"] = NSApp.windows.contains { $0.isKeyWindow }
        result["runs"] = model.messages.compactMap { model.actionRuns[$0.id] }.map { runProbe($0, model: model) }
        let origin = ScreenGeometry.flipped(panel.frame, primaryScreenHeight: Probe.primaryScreenHeight).origin
        result["buttons"] = model.buttonFrames.mapValues { drawn in
            Probe.json(drawn.frame.offsetBy(dx: origin.x, dy: origin.y)).merging(["enabled": drawn.enabled]) { $1 }
        }
        return result
    }

    private func runProbe(_ run: ActionRun, model: ChatViewModel) -> [String: Any] {
        var entry: [String: Any] = [
            "phase": Self.caseName(run.phase),
            "steps": run.steps.indices.map { index -> [String: Any] in
                var step: [String: Any] = [
                    "line": model.cardLine(of: run, step: index, target: run.targets[index]),
                    "state": Self.caseName(run.states[index]),
                ]
                if case let .done(via) = run.states[index] { step["result"] = via.resultLine }
                if case let .failed(reason) = run.states[index] { step["reason"] = reason }
                return step
            },
        ]
        entry["waiting"] = model.askText(of: run)
        entry["summary"] = run.summary
        return entry
    }

    /// The enum case's name with no associated values, such as "waiting".
    static func caseName(_ value: Any) -> String {
        String(String(describing: value).prefix { $0 != "(" })
    }
}
#endif
