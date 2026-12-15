#if WIELD_TEST_HOOKS
import AppKit

/// A check run that leaves the desktop alone. Windows sit beneath the wallpaper, input goes
/// straight to Wield's own windows, and nothing activates, records the screen, or prompts.
enum Headless {
    static let fixturePID = ProcessInfo.processInfo.environment["WIELD_VERIFY_HEADLESS"].flatMap { pid_t($0) }
    static var isOn: Bool { fixturePID != nil }

    /// macOS draws the wallpaper one level below `.desktopWindow`.
    static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 2)

    @MainActor static var pointer = CGPoint.zero

    @MainActor static var windowsInView: [String] {
        NSApp.windows.filter { $0.isVisible && $0.level.rawValue > level.rawValue }.map { "\(type(of: $0))" }
    }

    @MainActor static func deliver(_ event: CGEvent) throws {
        switch event.type {
        case .keyDown, .keyUp: try deliverKey(event)
        case .scrollWheel:
            guard let overlay, let scroll = NSEvent(cgEvent: event) else { throw noWindow(for: "a scroll") }
            overlay.overlayView.scrollWheel(with: scroll)
        default: try deliverMouse(event)
        }
    }

    @MainActor private static var overlay: OverlayWindow? {
        NSApp.windows.lazy.compactMap { $0 as? OverlayWindow }.first { $0.isVisible && $0.frame.contains(pointer) }
    }

    @MainActor private static func deliverMouse(_ event: CGEvent) throws {
        pointer = CGPoint(x: event.location.x, y: Probe.primaryScreenHeight - event.location.y)
        guard let type = NSEvent.EventType(rawValue: UInt(event.type.rawValue)) else {
            throw ControlError("unknown mouse event type \(event.type.rawValue)")
        }
        guard let overlay else {
            if type == .mouseMoved { return }
            throw noWindow(for: "a click")
        }
        guard let mouse = NSEvent.mouseEvent(
            with: type,
            location: overlay.convertPoint(fromScreen: pointer),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: overlay.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: type == .mouseMoved ? 0 : 1,
            pressure: 0
        ) else { throw ControlError("macOS did not create the mouse event") }
        if type == .mouseMoved {
            overlay.overlayView.mouseMoved(with: mouse)
            return
        }
        // On a slow Mac the pointer has moved on by the time Wield handles a press or release.
        let place = pointer
        if type != .leftMouseDragged { pointer = CGPoint(x: place.x + 20, y: place.y - 20) }
        overlay.sendEvent(mouse)
        pointer = place
    }

    @MainActor private static func deliverKey(_ event: CGEvent) throws {
        guard let typed = NSEvent(cgEvent: event) else { throw ControlError("macOS did not create the key event") }
        let isShortcut = HotKeyCenter.shared.press(typed)
        if isShortcut { return }
        guard let panel = NSApp.windows.first(where: { $0 is ChatPanel && $0.isVisible }) else {
            if typed.type == .keyUp { return }
            throw noWindow(for: "a key press")
        }
        guard let key = NSEvent.keyEvent(
            with: typed.type,
            location: .zero,
            modifierFlags: typed.modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: typed.characters ?? "",
            charactersIgnoringModifiers: typed.charactersIgnoringModifiers ?? "",
            isARepeat: false,
            keyCode: typed.keyCode
        ) else { throw ControlError("macOS did not create the key event") }
        if key.type == .keyDown, key.modifierFlags.contains(.command), panel.performKeyEquivalent(with: key) { return }
        panel.sendEvent(key)
    }

    private static func noWindow(for input: String) -> ControlError {
        ControlError("no Wield window is open to take \(input)")
    }

    /// Draws Wield's own windows. The fixture and the rest of the screen are not in it.
    @MainActor static func picture(of topLeftRect: CGRect?) throws -> Data {
        let area = topLeftRect.map {
            CGRect(x: $0.minX, y: Probe.primaryScreenHeight - $0.maxY, width: $0.width, height: $0.height)
        } ?? NSScreen.screens[0].frame
        // `orderedWindows` leaves panels out, and every window here has one level.
        let visible = NSApp.windows.filter { $0.isVisible && $0.frame.intersects(area) }
        let backToFront = visible.filter { !($0 is ChatPanel) } + visible.filter { $0 is ChatPanel }
        guard !backToFront.isEmpty else { throw ControlError("no Wield window is in the area to picture") }
        let image = NSImage(size: area.size)
        image.lockFocus()
        NSColor.windowBackgroundColor.setFill()
        CGRect(origin: .zero, size: area.size).fill()
        for window in backToFront {
            guard let view = window.contentView, let drawn = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                continue
            }
            view.cacheDisplay(in: view.bounds, to: drawn)
            let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
            let place = frame.offsetBy(dx: -area.minX, dy: -area.minY)
            drawn.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { throw ControlError("could not encode the picture as PNG") }
        return png
    }
}
#endif
