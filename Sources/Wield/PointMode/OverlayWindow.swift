import AppKit
import WieldCore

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

    // The overlay covers the screen, so an accessibility hit test on Wield itself would
    // land here. Answer for the Settings window beneath so it can be pointed at. Wield's own
    // hover read runs this on ElementReader's queue, as macOS answers an app's Accessibility
    // read of itself on the reading thread, so the answer is read on the main thread.
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        let read = { @MainActor in
            HitTestAnswer(element: NSApp.orderedWindows
                .first { $0.level == .normal && $0.isVisible && $0.frame.contains(point) }?
                .accessibilityHitTest(point))
        }
        if Thread.isMainThread { return MainActor.assumeIsolated(read).element }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(read) }.element
    }
}

/// An Accessibility element carried from the main thread to the thread that asked for it.
private struct HitTestAnswer: @unchecked Sendable {
    let element: Any?
}

final class OverlayView: NSView {
    weak var delegate: OverlayViewDelegate?

    private static let dragThreshold: CGFloat = 4
    private let outlineLayer = CAShapeLayer()
    private let chipView = NSView()
    private let chipIcon = NSImageView()
    private let chipLabel = NSTextField(labelWithString: "")
    private var dragStart: CGPoint?
    private var isDragging = false
    #if WIELD_TEST_HOOKS
    /// Where the last mouse-moved event this view got happened, in top-left screen points. A
    /// check waits for it before a click or a drag, so it knows the window server sends pointer
    /// events at that point to the overlay and not to the window under it.
    private(set) var lastMove: CGPoint?
    #endif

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
            options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseMoved(with event: NSEvent) {
        #if WIELD_TEST_HOOKS
        lastMove = event.cgEvent?.location
        #endif
        showThemedPointer()
        delegate?.overlayPointerMoved()
    }

    override func cursorUpdate(with event: NSEvent) {
        showThemedPointer()
    }

    func showThemedPointer() {
        Self.themedPointer.set()
    }

    private static let themedPointer: NSCursor = {
        let image = NSImage(size: NSSize(width: 22, height: 30), flipped: true) { _ in
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 3, y: 3))
            arrow.line(to: NSPoint(x: 3, y: 23))
            arrow.line(to: NSPoint(x: 8, y: 18.5))
            arrow.line(to: NSPoint(x: 11.5, y: 26.5))
            arrow.line(to: NSPoint(x: 14.8, y: 25))
            arrow.line(to: NSPoint(x: 11.3, y: 17))
            arrow.line(to: NSPoint(x: 18, y: 17))
            arrow.close()
            arrow.lineJoinStyle = .round
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.set()
            NSColor.white.setStroke()
            arrow.lineWidth = 3
            arrow.stroke()
            NSGraphicsContext.restoreGraphicsState()
            NSGradient(colorsAndLocations:
                (NSColor(srgbRed: 1.0, green: 0.72, blue: 0.22, alpha: 1), 0),
                (NSColor(srgbRed: 1.0, green: 0.42, blue: 0.24, alpha: 1), 0.55),
                (NSColor(srgbRed: 0.93, green: 0.22, blue: 0.38, alpha: 1), 1)
            )?.draw(in: arrow, angle: -60)
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 3, y: 3))
    }()

    static func allowCursorChangesInBackground(_ allowed: Bool) {
        typealias DefaultConnection = @convention(c) () -> Int32
        typealias SetConnectionProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        guard
            let defaultSymbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_CGSDefaultConnection"),
            let setSymbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSSetConnectionProperty")
        else {
            Log.app.error("background cursor symbols missing; point mode keeps the system arrow")
            return
        }
        let connection = unsafeBitCast(defaultSymbol, to: DefaultConnection.self)()
        let status = unsafeBitCast(setSymbol, to: SetConnectionProperty.self)(
            connection, connection, "SetsCursorInBackground" as CFString, allowed ? kCFBooleanTrue : kCFBooleanFalse
        )
        if status != 0 {
            Log.app.error("SetsCursorInBackground failed: \(status, privacy: .public)")
        }
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = Self.screenLocation(of: event)
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        showThemedPointer()
        guard let dragStart else { return }
        let current = Self.screenLocation(of: event)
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
                appKitRect: Self.rect(from: dragStart, to: Self.screenLocation(of: event)),
                finished: true
            )
        } else {
            delegate?.overlayClicked()
        }
    }

    /// Where the event happened, in AppKit screen points. `NSEvent.mouseLocation` is where the
    /// pointer is when AppKit hands over the event, so a main thread that is busy as a drag
    /// starts would read a start point the pointer only reached later. For a posted event,
    /// `locationInWindow` can stray more than 10 points from the point it was posted at; the
    /// CGEvent's location does not.
    private static func screenLocation(of event: NSEvent) -> CGPoint {
        guard let location = event.cgEvent?.location else { return NSEvent.mouseLocation }
        return ScreenGeometry.flipped(location, primaryScreenHeight: NSScreen.screens.first?.frame.height ?? 0)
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

#if WIELD_TEST_HOOKS
extension OverlayView {
    var probe: [String: Any] {
        var drawn: [String: Any] = [:]
        if !outlineLayer.isHidden, let path = outlineLayer.path, let window {
            let outlined = path.boundingBoxOfPath.insetBy(dx: 2, dy: 2)
            drawn["outline"] = Probe.topLeft(appKitRect: window.convertToScreen(convert(outlined, to: nil)))
        }
        if !chipView.isHidden { drawn["chip"] = chipLabel.stringValue }
        return drawn
    }
}
#endif
