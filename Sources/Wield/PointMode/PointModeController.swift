import AppKit
import WieldCore

struct Selection {
    enum Source {
        case element(HoverTarget)
        case region(ownerPID: pid_t?)
    }

    let topLeftFrame: CGRect
    let appKitFrame: CGRect
    let source: Source
}

@MainActor
final class PointModeController: OverlayViewDelegate {
    var onSelection: ((Selection) -> Void)?

    private static let scrollStep: CGFloat = 24
    private static let smallestRegionSide: CGFloat = 8
    private static let preselectionSlop: CGFloat = 40

    private let reader: ElementReader
    private var overlays: [OverlayWindow] = []
    private var escapeToken: HotKeyCenter.Token?
    private var hovered: HoverTarget?
    private var widened: [HoverTarget] = []
    private var scrollAccumulator: CGFloat = 0
    private var preselectedAt: CGPoint?

    init(reader: ElementReader) {
        self.reader = reader
    }

    var isActive: Bool { !overlays.isEmpty }

    private var displayed: HoverTarget? { widened.last ?? hovered }

    private var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    func start(preselected: HoverTarget? = nil) {
        guard !isActive else { return }
        let watch = Stopwatch("hotkey-to-overlay")
        overlays = NSScreen.screens.map { screen in
            let overlay = OverlayWindow(screen: screen)
            overlay.overlayView.delegate = self
            overlay.orderFrontRegardless()
            return overlay
        }
        escapeToken = try? HotKeyCenter.shared.register(.escape) { [weak self] in self?.stop() }
        watch.stop()
        OverlayView.allowCursorChangesInBackground(true)
        overlays.first?.overlayView.showThemedPointer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.overlays.first?.overlayView.showThemedPointer()
        }
        Trace.write("pointStarted", preselected.map { ["preselected": Trace.frame($0.topLeftFrame)] } ?? [:])
        if let preselected {
            hovered = preselected
            preselectedAt = NSEvent.mouseLocation
            render()
        } else {
            overlayPointerMoved()
        }
    }

    func stop() {
        overlays.forEach { $0.orderOut(nil) }
        NSCursor.arrow.set()
        OverlayView.allowCursorChangesInBackground(false)
        overlays = []
        if let escapeToken { HotKeyCenter.shared.unregister(escapeToken) }
        escapeToken = nil
        hovered = nil
        widened = []
        scrollAccumulator = 0
        preselectedAt = nil
    }

    func overlayPointerMoved() {
        let point = ScreenGeometry.flipped(NSEvent.mouseLocation, primaryScreenHeight: primaryScreenHeight)
        if let start = preselectedAt, let preselected = hovered {
            let pointer = NSEvent.mouseLocation
            let nearStart = hypot(pointer.x - start.x, pointer.y - start.y) <= Self.preselectionSlop
            if nearStart || preselected.topLeftFrame.contains(point) { return }
            preselectedAt = nil
        }
        if let wide = widened.last, wide.topLeftFrame.contains(point) { return }
        widened = []
        Task {
            let result = await reader.hover(atTopLeft: point)
            guard isActive else { return }
            switch result {
            case let .target(target):
                hovered = target
                render()
            case .nothing:
                hovered = nil
                render()
            case .timedOut, .superseded:
                break
            }
        }
    }

    func overlayScrolled(deltaY: CGFloat) {
        scrollAccumulator += deltaY
        guard abs(scrollAccumulator) >= Self.scrollStep else { return }
        let widen = scrollAccumulator > 0
        scrollAccumulator = 0
        if !widen {
            if !widened.isEmpty { widened.removeLast() }
            render()
            return
        }
        guard let current = displayed else { return }
        Task {
            guard let parent = await reader.parent(of: current), isActive else { return }
            widened.append(parent)
            render()
        }
    }

    func overlayClicked() {
        guard let target = displayed else {
            NSSound.beep()
            return
        }
        finish(Selection(
            topLeftFrame: target.topLeftFrame,
            appKitFrame: ScreenGeometry.flipped(target.topLeftFrame, primaryScreenHeight: primaryScreenHeight),
            source: .element(target)
        ))
    }

    func overlayDragged(appKitRect: CGRect, finished: Bool) {
        guard finished else {
            overlays.forEach { $0.overlayView.show(appKitRect: appKitRect, chip: nil) }
            return
        }
        guard min(appKitRect.width, appKitRect.height) >= Self.smallestRegionSide else {
            render()
            return
        }
        let topLeft = ScreenGeometry.flipped(appKitRect, primaryScreenHeight: primaryScreenHeight)
        Task {
            let owner = await reader.ownerPID(atTopLeft: CGPoint(x: topLeft.midX, y: topLeft.midY))
            guard isActive else { return }
            finish(Selection(topLeftFrame: topLeft, appKitFrame: appKitRect, source: .region(ownerPID: owner)))
        }
    }

    func overlayCancelled() {
        stop()
    }

    private func finish(_ selection: Selection) {
        stop()
        onSelection?(selection)
    }

    private func render() {
        guard let target = displayed else {
            overlays.forEach { $0.overlayView.show(appKitRect: nil, chip: nil) }
            Trace.write("hover")
            return
        }
        Trace.write("hover", [
            "role": target.role ?? "",
            "snippet": target.snippet ?? "",
            "frame": Trace.frame(target.topLeftFrame),
        ])
        let app = NSRunningApplication(processIdentifier: target.pid)
        let chip = OverlayChip(
            icon: app?.icon,
            title: app?.localizedName ?? "App",
            snippet: target.snippet
        )
        let rect = ScreenGeometry.flipped(target.topLeftFrame, primaryScreenHeight: primaryScreenHeight)
        overlays.forEach { $0.overlayView.show(appKitRect: rect, chip: chip) }
    }
}

#if WIELD_TEST_HOOKS
extension PointModeController {
    var probe: [String: Any] {
        var result: [String: Any] = ["active": isActive, "widenedLevels": widened.count]
        result["role"] = displayed?.role
        if let moved = overlays.lazy.compactMap(\.overlayView.lastMove).first {
            result["lastMove"] = ["x": Double(moved.x), "y": Double(moved.y)]
        }
        let drawn = overlays.map(\.overlayView.probe).first { $0["outline"] != nil } ?? [:]
        return result.merging(drawn) { current, _ in current }
    }
}
#endif
