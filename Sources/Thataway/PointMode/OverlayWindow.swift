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
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class OverlayView: NSView {
    weak var delegate: OverlayViewDelegate?

    private static let dragThreshold: CGFloat = 4
    private let outlineLayer = CAShapeLayer()
    private let chipLayer = CALayer()
    private let chipIconLayer = CALayer()
    private let chipTextLayer = CATextLayer()
    private var dragStart: CGPoint?
    private var isDragging = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        outlineLayer.lineWidth = 2
        outlineLayer.isHidden = true
        chipLayer.cornerRadius = 9
        chipLayer.borderWidth = 0.5
        chipLayer.shadowOpacity = 0.18
        chipLayer.shadowRadius = 6
        chipLayer.shadowOffset = CGSize(width: 0, height: -2)
        chipLayer.isHidden = true
        chipTextLayer.truncationMode = .end
        chipLayer.addSublayer(chipIconLayer)
        chipLayer.addSublayer(chipTextLayer)
        layer?.addSublayer(outlineLayer)
        layer?.addSublayer(chipLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("OverlayView is created in code")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseMoved(with event: NSEvent) {
        delegate?.overlayPointerMoved()
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = NSEvent.mouseLocation
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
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
        delegate?.overlayScrolled(deltaY: event.scrollingDeltaY)
    }

    func show(appKitRect: CGRect?, chip: OverlayChip?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let appKitRect, let window else {
            outlineLayer.isHidden = true
            chipLayer.isHidden = true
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
            chipLayer.isHidden = true
            return
        }
        layoutChip(chip, above: local)
    }

    private func layoutChip(_ chip: OverlayChip, above outline: CGRect) {
        let scale = window?.backingScaleFactor ?? 2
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
        let padding: CGFloat = 8
        let iconSide: CGFloat = chip.icon == nil ? 0 : 16
        let iconGap: CGFloat = chip.icon == nil ? 0 : 6
        let textWidth = min(ceil(text.size().width) + 2, 320)
        let size = CGSize(width: padding * 2 + iconSide + iconGap + textWidth, height: 26)
        var origin = CGPoint(x: outline.minX - 2, y: outline.maxY + 8)
        if origin.y + size.height > bounds.maxY - 4 { origin.y = outline.maxY - size.height - 6 }
        origin.x = max(4, min(origin.x, bounds.maxX - size.width - 4))

        effectiveAppearance.performAsCurrentDrawingAppearance {
            chipLayer.backgroundColor = NSColor.windowBackgroundColor.cgColor
            chipLayer.borderColor = NSColor.separatorColor.cgColor
            chipTextLayer.string = text
        }
        chipLayer.frame = CGRect(origin: origin, size: size)
        chipIconLayer.frame = CGRect(x: padding, y: 5, width: iconSide, height: iconSide)
        chipIconLayer.contents = chip.icon?.layerContents(forContentsScale: scale)
        chipIconLayer.contentsScale = scale
        chipTextLayer.frame = CGRect(x: padding + iconSide + iconGap, y: 5, width: textWidth, height: 16)
        chipTextLayer.contentsScale = scale
        chipLayer.isHidden = false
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
