import AppKit
import ApplicationServices
import os
import WieldCore

struct AXElementBox: @unchecked Sendable {
    let element: AXUIElement
}

struct HoverTarget: Sendable {
    let element: AXElementBox
    let pid: pid_t
    let topLeftFrame: CGRect
    let role: String?
    let snippet: String?
    var paragraph: String?
}

enum HoverResult: Sendable {
    case target(HoverTarget)
    case nothing
    case timedOut
    case superseded
}

final class ElementReader: @unchecked Sendable {
    private struct WindowInfo {
        let pid: pid_t
        let bounds: CGRect
    }

    private static let messagingTimeout: Float = 0.5
    private static let windowListLifetime: Duration = .milliseconds(100)
    private static let textLimit = 4000
    private static let nodeLimit = 400
    private static let depthLimit = 15
    private static let emptyLeafParentLimit = 3
    private static let firstLayerAboveAppWindows = 20
    private static let paragraphSearchRadius = 2000
    private static let paragraphRowTolerance: CGFloat = 6
    private static let snippetLimit = 48
    private static let snippetNodeLimit = 12
    private static let snippetDepthLimit = 4
    private static let siblingFrameLimit = 12

    private let queue = DispatchQueue(label: "com.airshiplabs.wield.element-reader", qos: .userInteractive)
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let latestHoverTicket = OSAllocatedUnfairLock(initialState: 0)
    private var appElements: [pid_t: AXUIElement] = [:]
    private var windows: [WindowInfo] = []
    private var windowsReadAt: ContinuousClock.Instant?

    func hover(atTopLeft point: CGPoint) async -> HoverResult {
        let ticket = latestHoverTicket.withLock { latest in
            latest += 1
            return latest
        }
        return await onQueue {
            guard self.latestHoverTicket.withLock({ $0 }) == ticket else { return .superseded }
            let watch = Stopwatch("hover-read", quiet: true)
            defer { watch.stop() }
            return self.hit(at: point)
        }
    }

    func parent(of target: HoverTarget) async -> HoverTarget? {
        await onQueue {
            if target.paragraph != nil {
                return self.describe(target.element.element, pid: target.pid)
            }
            guard
                let parent = self.element(target.element.element, kAXParentAttribute),
                let described = self.describe(parent, pid: target.pid),
                described.role != kAXApplicationRole
            else { return nil }
            return described
        }
    }

    func ownerPID(atTopLeft point: CGPoint) async -> pid_t? {
        await onQueue { self.window(under: point)?.pid }
    }

    func capture(_ target: HoverTarget) async -> PointContext {
        await onQueue {
            let element = target.element.element
            let window = self.element(element, kAXWindowAttribute)
            return PointContext(
                appName: NSRunningApplication(processIdentifier: target.pid)?.localizedName ?? "Unknown app",
                windowTitle: window.flatMap { self.string($0, kAXTitleAttribute) },
                documentURL: window.flatMap { self.string($0, kAXDocumentAttribute) },
                role: self.string(element, kAXRoleDescriptionAttribute) ?? target.role,
                text: target.paragraph ?? self.readableText(of: element)
            )
        }
    }

    func focusedSelection() async -> HoverTarget? {
        await onQueue {
            guard let pid = self.focusedAppPID(), pid != self.ownPID else { return nil }
            guard
                let focused = self.element(self.appElement(for: pid), kAXFocusedUIElementAttribute),
                let selected = self.selectedText(of: focused),
                let text = TextFlattening.flatten([selected], limit: Self.textLimit)
            else { return nil }

            guard let bounds = self.selectionBounds(of: focused) else { return nil }
            return HoverTarget(
                element: AXElementBox(element: focused),
                pid: pid,
                topLeftFrame: bounds,
                role: self.string(focused, kAXRoleAttribute),
                snippet: TextFlattening.snippet(text, limit: 48),
                paragraph: text
            )
        }
    }

    private func focusedAppPID() -> pid_t? {
        #if WIELD_TEST_HOOKS
        if let fixture = Headless.fixturePID { return fixture }
        #endif
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, Self.messagingTimeout)
        guard let app = element(systemWide, kAXFocusedApplicationAttribute) else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(app, &pid) == .success ? pid : nil
    }

    // Safari's web area has no AXSelectedText; its selection is only a text-marker range.
    private func selectedText(of element: AXUIElement) -> String? {
        string(element, kAXSelectedTextAttribute)
            ?? copy(element, "AXSelectedTextMarkerRange")
                .flatMap { parameterized(element, "AXStringForTextMarkerRange", $0) as? String }
    }

    // Chrome answers AXBoundsForRange on a web area with an empty rect, so
    // fall back to the text-marker range that WebKit and Chromium expose.
    private func selectionBounds(of element: AXUIElement) -> CGRect? {
        let byRange = copy(element, kAXSelectedTextRangeAttribute)
            .flatMap { parameterized(element, kAXBoundsForRangeParameterizedAttribute, $0) }
        let byMarker = copy(element, "AXSelectedTextMarkerRange")
            .flatMap { parameterized(element, "AXBoundsForTextMarkerRange", $0) }
        for value in [byRange, byMarker] {
            var bounds = CGRect.zero
            if let value = value.flatMap(axValue), AXValueGetValue(value, .cgRect, &bounds),
               bounds.width > 0, bounds.height > 0 {
                return bounds
            }
        }
        return nil
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    private func hit(at point: CGPoint) -> HoverResult {
        guard let window = window(under: point) else { return .nothing }
        var found: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(
            appElement(for: window.pid),
            Float(point.x),
            Float(point.y),
            &found
        )
        if error == .cannotComplete { return .timedOut }
        guard error == .success, let found, let target = describe(found, pid: window.pid) else {
            return .nothing
        }
        return .target(paragraphTarget(in: target, at: point) ?? containerOfWrappedText(target) ?? target)
    }

    // The frame of text that wraps across lines is its bounding box, which also covers
    // the siblings it wraps around. Outlining that box would show more than the text holds.
    private func containerOfWrappedText(_ target: HoverTarget) -> HoverTarget? {
        guard
            target.role == kAXStaticTextRole,
            let parent = element(target.element.element, kAXParentAttribute)
        else { return nil }
        let siblingFrames = children(of: parent)
            .prefix(Self.siblingFrameLimit)
            .filter { !CFEqual($0, target.element.element) }
            .compactMap(frame)
        guard ScreenGeometry.wrapsAround(target.topLeftFrame, siblings: siblingFrames) else { return nil }
        return describe(parent, pid: target.pid)
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard
            let position = copy(element, kAXPositionAttribute).flatMap(axValue),
            AXValueGetValue(position, .cgPoint, &origin),
            let extent = copy(element, kAXSizeAttribute).flatMap(axValue),
            AXValueGetValue(extent, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func paragraphTarget(in target: HoverTarget, at point: CGPoint) -> HoverTarget? {
        guard target.role == kAXTextAreaRole else { return nil }
        let element = target.element.element
        var location = point
        guard
            let position = AXValueCreate(.cgPoint, &location),
            let hit = range(parameterized(element, kAXRangeForPositionParameterizedAttribute, position)),
            let characterCount = copy(element, kAXNumberOfCharactersAttribute) as? Int,
            characterCount > 0
        else { return nil }

        let searchStart = max(0, hit.location - Self.paragraphSearchRadius)
        let searchEnd = min(characterCount, hit.location + Self.paragraphSearchRadius)
        var search = CFRange(location: searchStart, length: searchEnd - searchStart)
        guard
            let searchValue = AXValueCreate(.cfRange, &search),
            let nearby = parameterized(element, kAXStringForRangeParameterizedAttribute, searchValue) as? NSString,
            nearby.length > 0
        else { return nil }

        let hitInNearby = min(max(hit.location - searchStart, 0), nearby.length - 1)
        let paragraphRange = nearby.paragraphRange(for: NSRange(location: hitInNearby, length: 0))
        let paragraph = nearby.substring(with: paragraphRange)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let paragraphWithLineEnd = nearby.substring(with: paragraphRange) as NSString
        let lineEndLength = paragraphWithLineEnd.length
            - paragraphWithLineEnd.rangeOfCharacter(from: CharacterSet.newlines.inverted, options: .backwards).upperBound
        var absolute = CFRange(
            location: searchStart + paragraphRange.location,
            length: paragraphRange.length - lineEndLength
        )
        var bounds = CGRect.zero
        guard
            !paragraph.isEmpty,
            let absoluteValue = AXValueCreate(.cfRange, &absolute),
            let boundsValue = parameterized(element, kAXBoundsForRangeParameterizedAttribute, absoluteValue)
                .flatMap(axValue),
            AXValueGetValue(boundsValue, .cgRect, &bounds),
            !bounds.intersection(target.topLeftFrame).isEmpty,
            point.y >= bounds.minY - Self.paragraphRowTolerance,
            point.y <= bounds.maxY + Self.paragraphRowTolerance
        else { return nil }

        return HoverTarget(
            element: target.element,
            pid: target.pid,
            topLeftFrame: bounds.intersection(target.topLeftFrame),
            role: target.role,
            snippet: TextFlattening.snippet(paragraph, limit: Self.snippetLimit),
            paragraph: paragraph
        )
    }

    private func appElement(for pid: pid_t) -> AXUIElement {
        if let known = appElements[pid] { return known }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        // Electron builds its accessibility tree only after a client sets this attribute:
        // https://www.electronjs.org/docs/latest/tutorial/accessibility#macos
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        appElements[pid] = app
        return app
    }

    private func window(under point: CGPoint) -> WindowInfo? {
        let now = ContinuousClock.now
        if windowsReadAt.map({ now - $0 > Self.windowListLifetime }) ?? true {
            windows = readWindows()
            windowsReadAt = now
        }
        return windows.first { $0.bounds.contains(point) }
    }

    private func readWindows() -> [WindowInfo] {
        #if WIELD_TEST_HOOKS
        if let fixture = Headless.fixturePID { return windowsBeneathWallpaper(of: fixture) }
        #endif
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return list.compactMap { info in
            guard
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let layer = info[kCGWindowLayer as String] as? Int,
                (0..<Self.firstLayerAboveAppWindows).contains(layer),
                OwnWindows.isPointable(ownerPID: pid, ownPID: ownPID, layer: layer),
                let alpha = info[kCGWindowAlpha as String] as? Double,
                alpha > 0.01,
                let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary)
            else { return nil }
            return WindowInfo(pid: pid, bounds: bounds)
        }
    }

    private func describe(_ element: AXUIElement, pid: pid_t) -> HoverTarget? {
        let names = [
            kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute,
            kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        ]
        var raw: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            element,
            names as CFArray,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &raw
        )
        guard error == .success, let values = raw as? [Any], values.count == names.count else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard
            let position = axValue(values[1]), AXValueGetValue(position, .cgPoint, &origin),
            let extent = axValue(values[2]), AXValueGetValue(extent, .cgSize, &size),
            size.width > 0, size.height > 0
        else { return nil }
        let ownTexts = [values[3], values[4], values[5]]
            .compactMap { $0 as? String }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var fragments = Array(ownTexts.prefix(1))
        if !fragments.contains(where: TextFlattening.hasWords) {
            var visited = 0
            for child in children(of: element) {
                collectSnippetFragments(from: child, depth: 1, visited: &visited, into: &fragments)
            }
        }
        return HoverTarget(
            element: AXElementBox(element: element),
            pid: pid,
            topLeftFrame: CGRect(origin: origin, size: size),
            role: values[0] as? String,
            snippet: TextFlattening.snippet(joining: fragments, limit: Self.snippetLimit)
        )
    }

    private func ownText(of element: AXUIElement) -> String? {
        [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
            .lazy
            .compactMap { self.string(element, $0) }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func children(of element: AXUIElement) -> [AXUIElement] {
        copy(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func collectSnippetFragments(
        from element: AXUIElement,
        depth: Int,
        visited: inout Int,
        into fragments: inout [String]
    ) {
        guard
            depth <= Self.snippetDepthLimit,
            visited < Self.snippetNodeLimit,
            fragments.reduce(0, { $0 + $1.count }) < Self.snippetLimit * 2
        else { return }
        visited += 1
        if let text = ownText(of: element) {
            fragments.append(text)
            return
        }
        for child in children(of: element) {
            collectSnippetFragments(from: child, depth: depth + 1, visited: &visited, into: &fragments)
        }
    }

    private func readableText(of element: AXUIElement) -> String? {
        if let selected = string(element, kAXSelectedTextAttribute), !selected.isEmpty {
            return TextFlattening.flatten([selected], limit: Self.textLimit)
        }
        var current = element
        for _ in 0...Self.emptyLeafParentLimit {
            var fragments: [String] = []
            var visited = 0
            collectText(from: current, depth: 0, visited: &visited, into: &fragments)
            if let text = TextFlattening.flatten(fragments, limit: Self.textLimit) { return text }
            guard
                let parent = self.element(current, kAXParentAttribute),
                string(parent, kAXRoleAttribute) != kAXWindowRole,
                string(parent, kAXRoleAttribute) != kAXApplicationRole
            else { return nil }
            current = parent
        }
        return nil
    }

    private func collectText(
        from element: AXUIElement,
        depth: Int,
        visited: inout Int,
        into fragments: inout [String]
    ) {
        guard depth <= Self.depthLimit, visited < Self.nodeLimit else { return }
        visited += 1
        for attribute in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
            if let text = string(element, attribute) { fragments.append(text) }
        }
        guard let children = copy(element, kAXChildrenAttribute) as? [AXUIElement] else { return }
        for child in children {
            collectText(from: child, depth: depth + 1, visited: &visited, into: &fragments)
        }
    }

    private func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    private func parameterized(
        _ element: AXUIElement,
        _ attribute: String,
        _ parameter: CFTypeRef
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyParameterizedAttributeValue(
            element,
            attribute as CFString,
            parameter,
            &value
        )
        return error == .success ? value : nil
    }

    private func range(_ value: CFTypeRef?) -> CFRange? {
        var result = CFRange()
        guard let value, let boxed = axValue(value), AXValueGetValue(boxed, .cfRange, &result) else {
            return nil
        }
        return result
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        copy(element, attribute) as? String
    }

    private func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private func axValue(_ value: Any) -> AXValue? {
        let reference = value as CFTypeRef
        guard CFGetTypeID(reference) == AXValueGetTypeID() else { return nil }
        return (reference as! AXValue)
    }
}

#if WIELD_TEST_HOOKS
extension ElementReader {
    private func windowsBeneathWallpaper(of fixture: pid_t) -> [WindowInfo] {
        let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard
                info[kCGWindowOwnerPID as String] as? pid_t == fixture,
                let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary)
            else { return nil }
            return WindowInfo(pid: fixture, bounds: bounds)
        }
    }
}
#endif
