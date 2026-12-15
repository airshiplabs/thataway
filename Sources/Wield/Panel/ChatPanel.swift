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

    #if WIELD_TEST_HOOKS
    override var isKeyWindow: Bool { Headless.isOn ? isVisible : super.isKeyWindow }
    #endif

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
        contextTask: Task<PointContext?, Never>,
        notice: String?,
        onOpenSettings: @escaping () -> Void
    ) {
        close()
        let model = ChatViewModel(chip: chip, appState: appState, contextTask: contextTask)
        model.errorText = notice
        model.onClose = { [weak self] in self?.close() }
        model.onOpenSettings = onOpenSettings

        let panel = ChatPanel()
        panel.onCancel = { [weak self] in self?.close() }

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        background.wantsLayer = true
        background.layer?.cornerRadius = Self.cornerRadius
        background.layer?.borderWidth = 0.5
        background.layer?.borderColor = NSColor.separatorColor.cgColor

        let hosting = NSHostingView(rootView: ChatView(model: model) { [weak self] height in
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
            Desktop.show(highlight)
            self.highlight = highlight
        }
        self.panel = panel
        self.model = model
        Desktop.show(panel)
        Desktop.giveKeys(to: panel)
        hosting.layoutSubtreeIfNeeded()
        focusInput(in: hosting, of: panel)
        model.beginInput()
    }

    // SwiftUI sometimes drops a focus request made while the panel opens, and typing is lost.
    private func focusInput(in view: NSView, of panel: NSPanel) {
        guard let field = Self.editableField(in: view), panel.makeFirstResponder(field) else {
            Log.app.error("the chat panel opened without a cursor in its text field")
            return
        }
    }

    private static func editableField(in view: NSView) -> NSView? {
        if let field = view as? NSTextField, field.isEditable { return field }
        if let text = view as? NSTextView, text.isEditable { return text }
        return view.subviews.lazy.compactMap(editableField).first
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
            "key": panel.isKeyWindow,
            "inputFocused": panel.firstResponder is NSTextView,
            "firstResponder": panel.firstResponder.map { "\(type(of: $0))" } ?? "none",
            "frame": Probe.topLeft(appKitRect: panel.frame),
            "messages": model.messages.map { ["role": $0.role.rawValue, "text": $0.text] },
            "draft": model.draft,
            "streaming": model.isStreaming,
            "inputMode": model.inputMode.rawValue,
        ]
        result["chipTitle"] = model.chip?.title
        result["chipSnippet"] = model.chip?.snippet
        result["error"] = model.errorText
        return result
    }
}
#endif
