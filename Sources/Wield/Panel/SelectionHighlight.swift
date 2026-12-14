import AppKit

/// Outlines the pointed-at selection while the chat panel is open.
/// It ignores the mouse, and its layer sits above normal windows, so the screenshot skips it.
final class SelectionHighlight: NSPanel {
    private static let margin: CGFloat = 4
    private let outlineLayer = CAShapeLayer()

    init(appKitRect: CGRect) {
        let frame = appKitRect.insetBy(dx: -Self.margin, dy: -Self.margin)
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let accent = Self.resolvedAccent(in: view)
        outlineLayer.lineWidth = 2
        outlineLayer.strokeColor = accent
        outlineLayer.fillColor = accent.copy(alpha: 0.10)
        outlineLayer.path = CGPath(
            roundedRect: view.bounds.insetBy(dx: Self.margin - 2, dy: Self.margin - 2),
            cornerWidth: 6,
            cornerHeight: 6,
            transform: nil
        )
        view.layer?.addSublayer(outlineLayer)
        contentView = view
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private static func resolvedAccent(in view: NSView) -> CGColor {
        var result = NSColor.controlAccentColor.cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            result = NSColor.controlAccentColor.cgColor
        }
        return result
    }
}
