import AppKit

struct OverlayChip {
    let icon: NSImage?
    let title: String
    let snippet: String?
}

@MainActor
protocol OverlayViewDelegate: AnyObject {
    func overlayPointerMoved()
    func overlayClicked()
    func overlayDragged(appKitRect: CGRect, finished: Bool)
    func overlayScrolled(deltaY: CGFloat)
    func overlayCancelled()
}

final class OverlayWindow: NSPanel {
    let overlayView = OverlayView()

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .screenSaver
        isOpaque = false
        backgroundColor = NSColor(white: 0, alpha: 0.01)
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = overlayView
        setFrame(screen.frame, display: false)
        overlayView.trackPointer()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // The overlay covers the screen, so an accessibility hit test on Thataway itself would
    // land here. Answer for the Settings window beneath so it can be pointed at.
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        NSApp.orderedWindows
            .first { $0.level == .normal && $0.isVisible && $0.frame.contains(point) }?
            .accessibilityHitTest(point)
    }
}

final class OverlayView: NSView {
    weak var delegate: OverlayViewDelegate?

    private static let dragThreshold: CGFloat = 4
    private static let markerDiameter: CGFloat = 22
    private let outlineLayer = CAShapeLayer()
    private let markerLayer = CALayer()
    private let markerEdge = CAShapeLayer()
    private let markerGradient = CAGradientLayer()
    private let markerRingMask = CAShapeLayer()
    private let chipView = NSView()
    private let chipIcon = NSImageView()
    private let chipLabel = NSTextField(labelWithString: "")
    private var dragStart: CGPoint?
    private var isDragging = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        outlineLayer.lineWidth = 2
        outlineLayer.isHidden = true
        layer?.addSublayer(outlineLayer)

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.2)
        shadow.shadowBlurRadius = 6
        shadow.shadowOffset = CGSize(width: 0, height: -2)
        chipView.wantsLayer = true
        chipView.shadow = shadow
        chipView.layer?.cornerRadius = 9
        chipView.layer?.borderWidth = 0.5
        chipView.isHidden = true
        chipLabel.lineBreakMode = .byTruncatingTail
        chipLabel.maximumNumberOfLines = 1
        chipView.addSubview(chipIcon)
        chipView.addSubview(chipLabel)
        addSubview(chipView)

        let side = Self.markerDiameter
        let ring = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: 2.5, dy: 2.5), transform: nil)
        markerEdge.path = ring
        markerEdge.fillColor = nil
        markerEdge.strokeColor = CGColor(gray: 1, alpha: 1)
        markerEdge.lineWidth = 5
        markerRingMask.path = ring
        markerRingMask.fillColor = nil
        markerRingMask.strokeColor = CGColor(gray: 1, alpha: 1)
        markerRingMask.lineWidth = 3
        markerGradient.colors = [
            CGColor(srgbRed: 1.0, green: 0.72, blue: 0.22, alpha: 1),
            CGColor(srgbRed: 1.0, green: 0.42, blue: 0.24, alpha: 1),
            CGColor(srgbRed: 0.93, green: 0.22, blue: 0.38, alpha: 1),
        ]
        markerGradient.locations = [0, 0.55, 1]
        markerGradient.startPoint = CGPoint(x: 0, y: 0)
        markerGradient.endPoint = CGPoint(x: 1, y: 1)
        markerGradient.mask = markerRingMask
        for sublayer in [markerEdge, markerGradient, markerRingMask] as [CALayer] {
            sublayer.frame = CGRect(x: 0, y: 0, width: side, height: side)
        }
        markerLayer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        markerLayer.addSublayer(markerEdge)
        markerLayer.addSublayer(markerGradient)
        markerLayer.isHidden = true
        layer?.addSublayer(markerLayer)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { self }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("OverlayView is created in code")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseMoved(with event: NSEvent) {
        trackPointer()
        delegate?.overlayPointerMoved()
    }

    override func mouseEntered(with event: NSEvent) {
        trackPointer()
    }

    override func mouseExited(with event: NSEvent) {
        trackPointer()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        for sublayer in [markerLayer, markerEdge, markerGradient, markerRingMask] as [CALayer] {
            sublayer.contentsScale = scale
        }
    }

    func trackPointer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let pointer = NSEvent.mouseLocation
        guard let window, window.frame.contains(pointer) else {
            markerLayer.isHidden = true
            return
        }
        markerLayer.position = convert(window.convertPoint(fromScreen: pointer), from: nil)
        markerLayer.isHidden = false
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = NSEvent.mouseLocation
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        trackPointer()
        guard let dragStart else { return }
        let current = NSEvent.mouseLocation
        if !isDragging, hypot(current.x - dragStart.x, current.y - dragStart.y) < Self.dragThreshold {
            return
        }
        isDragging = true
        delegate?.overlayDragged(appKitRect: Self.rect(from: dragStart, to: current), finished: false)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStart = nil
            isDragging = false
        }
        guard let dragStart else { return }
        if isDragging {
            delegate?.overlayDragged(
                appKitRect: Self.rect(from: dragStart, to: NSEvent.mouseLocation),
                finished: true
            )
        } else {
            delegate?.overlayClicked()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        delegate?.overlayCancelled()
    }

    override func scrollWheel(with event: NSEvent) {
        let pointsPerWheelNotch: CGFloat = 24
        let points = event.hasPreciseScrollingDeltas
            ? event.scrollingDeltaY
            : event.scrollingDeltaY * pointsPerWheelNotch
        delegate?.overlayScrolled(deltaY: points)
    }

    func show(appKitRect: CGRect?, chip: OverlayChip?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let appKitRect, let window else {
            outlineLayer.isHidden = true
            chipView.isHidden = true
            return
        }
        let local = convert(window.convertFromScreen(appKitRect), from: nil)
        let accent = resolved(.controlAccentColor)
        outlineLayer.path = CGPath(
            roundedRect: local.insetBy(dx: -2, dy: -2),
            cornerWidth: 6,
            cornerHeight: 6,
            transform: nil
        )
        outlineLayer.strokeColor = accent
        outlineLayer.fillColor = accent.copy(alpha: 0.10)
        outlineLayer.isHidden = false

        guard let chip else {
            chipView.isHidden = true
            return
        }
        layoutChip(chip, above: local)
    }

    private func layoutChip(_ chip: OverlayChip, above outline: CGRect) {
        let text = NSMutableAttributedString(
            string: chip.title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]
        )
        if let snippet = chip.snippet, !snippet.isEmpty {
            text.append(NSAttributedString(
                string: "  " + snippet,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            ))
        }
        chipLabel.attributedStringValue = text
        chipIcon.image = chip.icon

        let padding: CGFloat = 8
        let height: CGFloat = 26
        let iconSide: CGFloat = chip.icon == nil ? 0 : 16
        let iconGap: CGFloat = chip.icon == nil ? 0 : 6
        let labelSize = chipLabel.fittingSize
        let labelWidth = min(ceil(labelSize.width), 320)
        let size = CGSize(width: padding * 2 + iconSide + iconGap + labelWidth, height: height)
        var origin = CGPoint(x: outline.minX - 2, y: outline.maxY + 8)
        if origin.y + size.height > bounds.maxY - 4 { origin.y = outline.maxY - size.height - 6 }
        origin.x = max(4, min(origin.x, bounds.maxX - size.width - 4))

        chipView.layer?.backgroundColor = resolved(.windowBackgroundColor)
        chipView.layer?.borderColor = resolved(.separatorColor)
        chipView.frame = CGRect(origin: origin, size: size)
        chipIcon.frame = CGRect(x: padding, y: (height - iconSide) / 2, width: iconSide, height: iconSide)
        chipLabel.frame = CGRect(
            x: padding + iconSide + iconGap,
            y: (height - labelSize.height) / 2,
            width: labelWidth,
            height: labelSize.height
        )
        chipView.isHidden = false
    }

    private func resolved(_ color: NSColor) -> CGColor {
        var result = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { result = color.cgColor }
        return result
    }

    private static func rect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }
}
