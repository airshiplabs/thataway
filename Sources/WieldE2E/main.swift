import AppKit
import ApplicationServices
import WieldCore

// Drives the built Wield.app the way a person does: presses the Point shortcut, moves the
// real mouse over a fixture page in a Chromium window, clicks, types a question, and sends
// it. Checks what Wield showed and what it sent. Ends with a text selection in Safari.
// Run it with scripts/e2e.sh.

setvbuf(stdout, nil, _IOLBF, 0)

struct Failure: Error, CustomStringConvertible {
    let description: String
}

struct Check {
    let name: String
    let expected: String
    let actual: String
    let passed: Bool
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let environment = ProcessInfo.processInfo.environment
let appURL = URL(fileURLWithPath: environment["WIELD_APP"] ?? "build/Wield.app", relativeTo: root).absoluteURL
let out = URL(fileURLWithPath: environment["WIELD_E2E_OUT"] ?? "build/e2e", relativeTo: root).absoluteURL
let fixtureURL = root.appendingPathComponent("Tests/EndToEnd/fixture.html")
let traceURL = out.appendingPathComponent("trace.jsonl")
let promptURL = out.appendingPathComponent("prompt.txt")
let reply = "E2E-REPLY-OK"
let question = "What is this?"
let wieldBundleID = "com.airshiplabs.wield"
var checks: [Check] = []

@MainActor
func check(_ name: String, expected: String, actual: String, _ passed: Bool) {
    checks.append(Check(name: name, expected: expected, actual: actual, passed: passed))
    print("\(passed ? "PASS" : "FAIL")  \(name)")
    if !passed { print("        expected: \(expected)\n        actual:   \(actual)") }
}

func wait(_ seconds: TimeInterval) {
    Thread.sleep(forTimeInterval: seconds)
}

func poll<T>(timeout: TimeInterval, _ probe: () -> T?) -> T? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if let value = probe() { return value }
        wait(0.1)
    }
    return probe()
}

/// The prompt the command saved, once it is whole. The shell makes the file before `cat` fills it.
func savedPrompt() -> String {
    poll(timeout: 10) { () -> String? in
        let saved = try? String(contentsOf: promptURL, encoding: .utf8)
        return saved?.contains("</conversation>") == true ? saved : nil
    } ?? "none"
}

// MARK: Accessibility reads

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

func role(_ element: AXUIElement) -> String {
    attribute(element, kAXRoleAttribute) as? String ?? ""
}

func ownText(_ element: AXUIElement) -> String? {
    [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
        .compactMap { attribute(element, $0) as? String }
        .first { !$0.allSatisfy(\.isWhitespace) }
}

func frame(_ element: AXUIElement) -> CGRect? {
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard
        let position = attribute(element, kAXPositionAttribute),
        let extent = attribute(element, kAXSizeAttribute),
        AXValueGetValue(position as! AXValue, .cgPoint, &origin),
        AXValueGetValue(extent as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: origin, size: size)
}

func descendants(_ element: AXUIElement, depth: Int = 0) -> [AXUIElement] {
    guard depth < 60 else { return [] }
    return children(element).flatMap { [$0] + descendants($0, depth: depth + 1) }
}

func allText(_ element: AXUIElement) -> String {
    ([element] + descendants(element)).compactMap(ownText).joined()
}

func axApp(_ pid: pid_t) -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 2)
    return app
}

// MARK: Input, as the HID system delivers it

func moveMouse(to point: CGPoint) {
    for offset in [CGFloat(6), 3, 0] {
        CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: CGPoint(x: point.x - offset, y: point.y),
            mouseButton: .left
        )?.post(tap: .cghidEventTap)
        wait(0.05)
    }
}

func click(at point: CGPoint) {
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.flags = []
        event?.post(tap: .cghidEventTap)
        wait(0.05)
    }
}

/// Selects text the way a hand does. The flags are cleared and the steps paced because
/// otherwise the ⌃⌥ of an earlier shortcut can ride along and the app sees a modified drag.
func drag(from start: CGPoint, to end: CGPoint) {
    func post(_ type: CGEventType, _ point: CGPoint) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.flags = []
        event?.post(tap: .cghidEventTap)
        wait(0.02)
    }
    post(.mouseMoved, start)
    wait(0.15)
    post(.leftMouseDown, start)
    wait(0.15)
    for step in 1...30 {
        let t = CGFloat(step) / 30
        post(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
    }
    wait(0.15)
    post(.leftMouseUp, end)
}

/// With no `pid` the key goes through the HID system, as a global shortcut needs. With a
/// `pid` it goes to that process only, so typing never lands in whatever app has focus.
func pressKey(_ keyCode: CGKeyCode, flags: CGEventFlags = [], pid: pid_t? = nil, text: String? = nil) {
    for keyDown in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: keyDown)
        event?.flags = flags
        if let units = text.map({ Array($0.utf16) }) {
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
        if let pid {
            event?.postToPid(pid)
        } else {
            event?.post(tap: .cghidEventTap)
        }
        wait(0.02)
    }
}

func type(_ text: String, into pid: pid_t) {
    for character in text {
        pressKey(0, pid: pid, text: String(character))
    }
}

let spaceKey: CGKeyCode = 49
let returnKey: CGKeyCode = 36
let escapeKey: CGKeyCode = 53

// MARK: Wield's trace

func traceEvents() -> [[String: Any]] {
    guard let text = try? String(contentsOf: traceURL, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}

func traceFrame(_ event: [String: Any]) -> CGRect? {
    guard let numbers = event["frame"] as? [Double], numbers.count == 4 else { return nil }
    return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
}

func describe(_ rect: CGRect?) -> String {
    guard let rect else { return "none" }
    return "x \(Int(rect.minX)) y \(Int(rect.minY)) w \(Int(rect.width)) h \(Int(rect.height))"
}

func near(_ a: CGRect?, _ b: CGRect?) -> Bool {
    guard let a, let b else { return false }
    return abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2
        && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
}

/// Moves the mouse and returns the hover Wield settled on: the newest hover event once
/// `accept` holds, or the newest one at all when the timeout passes.
func hover(_ point: CGPoint, until accept: ([String: Any]) -> Bool) -> [String: Any] {
    let before = traceEvents().count
    moveMouse(to: point)
    var latest: [String: Any] = [:]
    _ = poll(timeout: 3) { () -> Bool? in
        let fresh = traceEvents().dropFirst(before).filter { $0["event"] as? String == "hover" }
        if let last = fresh.last { latest = last }
        return accept(latest) ? true : nil
    }
    wait(0.25)
    return latest
}

// MARK: Processes

func runningWield() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: wieldBundleID)
}

func stopWield() {
    runningWield().forEach { $0.terminate() }
    if poll(timeout: 5, { runningWield().isEmpty ? true : nil }) == nil {
        runningWield().forEach { $0.forceTerminate() }
    }
}

func run(_ executable: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw Failure(description: "\(executable) \(arguments.joined(separator: " ")) exited \(process.terminationStatus)")
    }
}

func screenshot(_ name: String, of rect: CGRect) {
    let region = [rect.minX, rect.minY, rect.width, rect.height].map { String(Int($0)) }.joined(separator: ",")
    try? run("/usr/sbin/screencapture", ["-x", "-R", region, out.appendingPathComponent(name).path])
}

func topWindowOwner(at point: CGPoint) -> pid_t? {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.first { info in
        guard
            info[kCGWindowLayer as String] as? Int == 0,
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) })
        else { return false }
        return bounds.contains(point)
    }?[kCGWindowOwnerPID as String] as? pid_t
}

func findBrowser() throws -> String {
    let candidates = [
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
        "/Applications/Chromium.app/Contents/MacOS/Chromium",
        "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
        "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
    ]
    let override = environment["WIELD_E2E_BROWSER"].map { [$0] } ?? []
    guard let found = (override + candidates).first(where: FileManager.default.isExecutableFile) else {
        throw Failure(description: "no Chromium-based browser found. Install Chrome or set WIELD_E2E_BROWSER to a browser binary.")
    }
    return found
}

// MARK: The run

struct ListItem {
    let element: AXUIElement
    let frame: CGRect
    let text: String
}

func listItems(in app: AXUIElement) -> [ListItem] {
    descendants(app).compactMap { element in
        guard children(element).contains(where: { role($0) == "AXListMarker" }), let frame = frame(element) else {
            return nil
        }
        return ListItem(element: element, frame: frame, text: allText(element))
    }
}

@MainActor
func main() throws {
    guard AXIsProcessTrusted() else {
        throw Failure(description: "this terminal has no Accessibility access. Grant it in System Settings > Privacy & Security > Accessibility, then rerun.")
    }
    guard FileManager.default.fileExists(atPath: appURL.path) else {
        throw Failure(description: "\(appURL.path) is missing. Run `make app` first.")
    }
    let browserPath = try findBrowser()

    try? FileManager.default.removeItem(at: out)
    let support = out.appendingPathComponent("support")
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    let connection = ConnectionConfig(name: "E2E", kind: .command(
        command: "cat > '\(promptURL.path)' && echo \(reply)",
        format: .text
    ))
    try ConnectionStore(fileURL: support.appendingPathComponent("connections.json"))
        .save(ConnectionSettings(selectedID: connection.id, connections: [connection]))

    let bundlesToRestart = runningWield().compactMap(\.bundleURL)
    let mouseAtStart = CGEvent(source: nil)?.location
    stopWield()

    // Arguments set defaults for this launch only. The HotKey value is the JSON of the
    // standard shortcut, written as property-list data, so a customized one cannot break the run.
    let hotKeyJSON = #"{"keyCode":49,"carbonModifiers":6144,"display":"⌃⌥Space"}"#
    let hotKeyData = "<" + hotKeyJSON.utf8.map { String(format: "%02x", $0) }.joined() + ">"
    try run("/usr/bin/open", [
        "-n", appURL.path, "--args",
        "-SupportDirectory", support.path,
        "-TraceFile", traceURL.path,
        "-HotKey", hotKeyData,
        "-DefaultInputMode", "typing",
    ])

    let browser = Process()
    browser.executableURL = URL(fileURLWithPath: browserPath)
    browser.arguments = [
        "--user-data-dir=\(out.appendingPathComponent("browser").path)",
        "--no-first-run", "--no-default-browser-check", "--force-renderer-accessibility",
        "--window-position=120,120", "--window-size=680,560",
        "--app=\(fixtureURL.absoluteString)",
    ]
    browser.standardOutput = FileHandle.nullDevice
    browser.standardError = FileHandle.nullDevice
    try browser.run()

    defer {
        browser.terminate()
        stopWield()
        if let mouseAtStart { moveMouse(to: mouseAtStart) }
        bundlesToRestart.forEach { try? run("/usr/bin/open", [$0.path]) }
    }

    guard let launched = poll(timeout: 15, { traceEvents().first { $0["event"] as? String == "launched" } }) else {
        throw Failure(description: "Wield did not report launching within 15 s. Is \(appURL.path) built from a tree with Trace.swift?")
    }
    guard launched["accessibility"] as? Bool == true else {
        throw Failure(description: "Wield has no Accessibility access. Run `make run`, grant it in System Settings, then rerun.")
    }
    guard let wieldPID = runningWield().first?.processIdentifier else {
        throw Failure(description: "Wield quit right after launching.")
    }

    let page = axApp(browser.processIdentifier)
    guard let items = poll(timeout: 20, { () -> [ListItem]? in
        let found = listItems(in: page)
        return found.count == 4 ? found : nil
    }) else {
        throw Failure(description: "the fixture page did not show 4 list items in the browser's accessibility tree within 20 s.")
    }
    func item(_ word: String) throws -> ListItem {
        guard let match = items.first(where: { $0.text.contains(word) }) else {
            throw Failure(description: "no fixture list item contains \"\(word)\"")
        }
        return match
    }
    let window = descendants(page).first { role($0) == "AXWindow" }.flatMap(frame)
        ?? CGRect(x: 120, y: 120, width: 680, height: 560)
    // Screenshots hold the fixture window only, so they show nothing else on the screen.
    let shot = window

    // Hovers read whatever window is frontmost under the pointer, so the fixture must be on top.
    NSRunningApplication(processIdentifier: browser.processIdentifier)?.activate()
    let fixtureOnTop = poll(timeout: 5) { () -> Bool? in
        topWindowOwner(at: CGPoint(x: window.midX, y: window.midY)) == browser.processIdentifier ? true : nil
    } != nil
    guard fixtureOnTop else {
        throw Failure(description: "another window covers the fixture window. Leave the keyboard and mouse alone during the run, then rerun.")
    }
    wait(0.5)

    // Enter point mode with the real shortcut.
    let eventsBeforeHotKey = traceEvents().count
    moveMouse(to: CGPoint(x: window.midX, y: window.minY + 60))
    pressKey(spaceKey, flags: [.maskControl, .maskAlternate])
    let entered = poll(timeout: 5) { traceEvents().count > eventsBeforeHotKey ? true : nil } != nil
    check("⌃⌥Space starts point mode", expected: "a hover event after the shortcut", actual: entered ? "hover event" : "no event", entered)
    guard entered else {
        throw Failure(description: "point mode did not start, so the overlay is not there to take the clicks. Stopping.")
    }

    // 1. The reported bug: the pointer is on the list item itself, right of its text.
    let plain = try item("alpha")
    var event = hover(CGPoint(x: plain.frame.maxX - 12, y: plain.frame.midY)) { $0["snippet"] as? String == "Plain alpha item" }
    check("bulleted item: label is the item's text, not the bullet",
          expected: "Plain alpha item", actual: event["snippet"] as? String ?? "none",
          event["snippet"] as? String == "Plain alpha item")
    check("bulleted item: outline is the list item",
          expected: describe(plain.frame), actual: describe(traceFrame(event)), near(traceFrame(event), plain.frame))
    screenshot("1-bulleted-item.png", of: shot)

    // 2. Inline code and bold are groups that wrap their text.
    let code = try item("bravoCall")
    let codeLabel = "bravoCall() and charlie follow the marker"
    event = hover(CGPoint(x: code.frame.maxX - 12, y: code.frame.midY)) { $0["snippet"] as? String == codeLabel }
    check("item starting with inline code: label has the code and bold text",
          expected: codeLabel, actual: event["snippet"] as? String ?? "none", event["snippet"] as? String == codeLabel)
    screenshot("2-inline-code-item.png", of: shot)

    // 3. A one-line fragment stays its own selection, with an outline that fits it.
    guard
        let fragment = children(code.element).first(where: { ownText($0)?.contains("follow the marker") == true }),
        let fragmentFrame = frame(fragment)
    else { throw Failure(description: "no \"follow the marker\" text in the fixture") }
    event = hover(CGPoint(x: fragmentFrame.midX, y: fragmentFrame.midY)) { $0["snippet"] as? String == "follow the marker" }
    check("one-line text fragment: selected alone",
          expected: "follow the marker", actual: event["snippet"] as? String ?? "none",
          event["snippet"] as? String == "follow the marker")
    check("one-line text fragment: outline is the fragment, not the item",
          expected: describe(fragmentFrame), actual: describe(traceFrame(event)), near(traceFrame(event), fragmentFrame))
    screenshot("3-one-line-fragment.png", of: shot)

    // 4. A numbered marker stays in the label.
    let numbered = try item("romeo")
    event = hover(CGPoint(x: numbered.frame.maxX - 12, y: numbered.frame.midY)) { $0["snippet"] as? String == "1. romeo is numbered" }
    check("numbered item: label keeps the number",
          expected: "1. romeo is numbered", actual: event["snippet"] as? String ?? "none",
          event["snippet"] as? String == "1. romeo is numbered")
    screenshot("4-numbered-item.png", of: shot)

    // 5. Text that wraps around inline code: its frame is the whole item's box.
    let wrapped = try item("foxtrot")
    guard
        let wrappedText = children(wrapped.element).first(where: { ownText($0)?.contains("foxtrot") == true }),
        let wrappedTextFrame = frame(wrappedText)
    else { throw Failure(description: "no wrapped text in the fixture") }
    let wrappedPrefix = "delta.swift: echo wraps foxtrot"
    let onLastLine = CGPoint(x: wrappedTextFrame.minX + 40, y: wrappedTextFrame.maxY - 8)
    event = hover(onLastLine) { ($0["snippet"] as? String)?.hasPrefix(wrappedPrefix) == true }
    check("fixture: the wrapped text's frame is taller than one line",
          expected: "height over 40", actual: describe(wrappedTextFrame), wrappedTextFrame.height > 40)
    check("wrapped text: label starts at the item's first word",
          expected: "\(wrappedPrefix)…", actual: event["snippet"] as? String ?? "none",
          (event["snippet"] as? String)?.hasPrefix(wrappedPrefix) == true)
    check("wrapped text: outline is the list item",
          expected: describe(wrapped.frame), actual: describe(traceFrame(event)), near(traceFrame(event), wrapped.frame))
    screenshot("5-wrapped-text.png", of: shot)

    // 6. Click, ask, and read what reached the model command.
    click(at: onLastLine)
    let context = poll(timeout: 5) { traceEvents().last { $0["event"] as? String == "context" } }
    let contextText = context?["text"] as? String ?? "none"
    let wholeItem = ["delta.swift", "echo", "wraps foxtrot", "quebec"]
    check("click: captured text is the whole item",
          expected: "contains \(wholeItem)", actual: contextText, wholeItem.allSatisfy(contextText.contains))
    wait(0.6)
    type(question, into: wieldPID)
    wait(0.2)
    pressKey(returnKey, pid: wieldPID)
    let prompt = savedPrompt()
    let pointed = prompt.components(separatedBy: "<pointed_content>\n").last?
        .components(separatedBy: "\n</pointed_content>").first ?? "none"
    check("send: the prompt on the command's stdin holds the whole item",
          expected: "<pointed_content> contains \(wholeItem)", actual: pointed, wholeItem.allSatisfy(pointed.contains))
    check("send: the prompt holds the typed question",
          expected: "User: \(question)", actual: prompt.contains("User: \(question)") ? "User: \(question)" : "missing",
          prompt.contains("User: \(question)"))
    let wieldApp = axApp(wieldPID)
    let shown = poll(timeout: 5) { allText(wieldApp).contains(reply) ? true : nil } != nil
    check("reply: the chat panel shows the command's output",
          expected: reply, actual: shown ? reply : "not in Wield's windows", shown)
    screenshot("6-chat-panel.png", of: shot)
    pressKey(escapeKey, pid: wieldPID)
    wait(0.5)

    // 7. A labeled text field: the prompt holds the field's value, without its label.
    let fieldValue = "sierra tango uniform"
    guard
        let field = descendants(page).first(where: { role($0) == "AXTextField" }),
        let fieldFrame = frame(field)
    else { throw Failure(description: "no text field in the fixture") }
    let eventsBeforeField = traceEvents().count
    moveMouse(to: CGPoint(x: fieldFrame.midX, y: fieldFrame.midY))
    pressKey(spaceKey, flags: [.maskControl, .maskAlternate])
    guard poll(timeout: 5, { traceEvents().count > eventsBeforeField ? true : nil }) != nil else {
        throw Failure(description: "point mode did not start a second time. Stopping.")
    }
    _ = hover(CGPoint(x: fieldFrame.midX, y: fieldFrame.midY)) { ($0["snippet"] as? String)?.contains("sierra") == true }
    let contextsBeforeField = traceEvents().filter { $0["event"] as? String == "context" }.count
    click(at: CGPoint(x: fieldFrame.midX, y: fieldFrame.midY))
    let fieldContext = poll(timeout: 5) { () -> [String: Any]? in
        let contexts = traceEvents().filter { $0["event"] as? String == "context" }
        return contexts.count > contextsBeforeField ? contexts.last : nil
    }
    let fieldText = fieldContext?["text"] as? String ?? "none"
    check("text field: captured text is the field's value only",
          expected: fieldValue, actual: fieldText, fieldText == fieldValue)
    try? FileManager.default.removeItem(at: promptURL)
    wait(0.6)
    type(question, into: wieldPID)
    wait(0.2)
    pressKey(returnKey, pid: wieldPID)
    let fieldPrompt = savedPrompt()
    let fieldPointed = fieldPrompt.components(separatedBy: "<pointed_content>\n").last?
        .components(separatedBy: "\n</pointed_content>").first ?? "none"
    check("text field: the prompt's <pointed_content> is the field's value only",
          expected: fieldValue, actual: fieldPointed, fieldPointed == fieldValue)
    let editableLine = "The text in <pointed_content> is editable. A replace swaps all of it."
    check("text field: the prompt says the text is editable",
          expected: editableLine, actual: fieldPrompt.contains(editableLine) ? editableLine : "missing",
          fieldPrompt.contains(editableLine))
    screenshot("7-text-field.png", of: shot)
    pressKey(escapeKey, pid: wieldPID)
    wait(0.5)

    // 8. Text already selected in the page: the shortcut starts with it highlighted.
    let sentence = "Wield reads the selected sentence."
    guard
        let sentenceText = descendants(page).first(where: { ownText($0) == sentence }),
        let sentenceFrame = frame(sentenceText)
    else { throw Failure(description: "no \"\(sentence)\" text in the fixture") }
    NSRunningApplication(processIdentifier: browser.processIdentifier)?.activate()
    wait(0.5)
    let selectionEnd = CGPoint(x: sentenceFrame.maxX - 1, y: sentenceFrame.midY)
    drag(from: CGPoint(x: sentenceFrame.minX + 1, y: sentenceFrame.midY), to: selectionEnd)
    wait(0.5)
    let beforeSelectionShortcut = traceEvents().count
    pressKey(spaceKey, flags: [.maskControl, .maskAlternate])
    let started = poll(timeout: 5) {
        traceEvents().dropFirst(beforeSelectionShortcut).first { $0["event"] as? String == "pointStarted" }
    }
    let preselected = (started?["preselected"] as? [Double]).flatMap { numbers -> CGRect? in
        numbers.count == 4 ? CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]) : nil
    }
    check("selection: the shortcut starts with the selection highlighted",
          expected: describe(sentenceFrame), actual: describe(preselected), near(preselected, sentenceFrame))
    let label = traceEvents().dropFirst(beforeSelectionShortcut).last { $0["event"] as? String == "hover" }?["snippet"] as? String
    check("selection: the label is the selected text",
          expected: sentence, actual: label ?? "none", label == sentence)
    wait(0.3)
    screenshot("8-selection-highlighted.png", of: shot)

    click(at: selectionEnd)
    let selectionContext = poll(timeout: 5) {
        traceEvents().dropFirst(beforeSelectionShortcut).last { $0["event"] as? String == "context" }
    }
    let selectionText = selectionContext?["text"] as? String ?? "none"
    check("selection: one click captures exactly the selected text",
          expected: sentence, actual: selectionText, selectionText == sentence)
    wait(0.6)
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    check("selection: the browser stays frontmost while the chat is open",
          expected: "pid \(browser.processIdentifier)", actual: "pid \(front.map(String.init) ?? "none")",
          front == browser.processIdentifier)
    screenshot("9-selection-chat-panel.png", of: shot)
    pressKey(escapeKey, pid: wieldPID)
    wait(0.5)

    // 9. Nothing selected: the shortcut starts plain point mode.
    click(at: CGPoint(x: window.maxX - 40, y: window.maxY - 40))
    wait(0.5)
    let beforePlainShortcut = traceEvents().count
    pressKey(spaceKey, flags: [.maskControl, .maskAlternate])
    let plainStart = poll(timeout: 5) {
        traceEvents().dropFirst(beforePlainShortcut).first { $0["event"] as? String == "pointStarted" }
    }
    check("no selection: the shortcut starts point mode with nothing highlighted",
          expected: "pointStarted without a preselection",
          actual: plainStart.map { $0["preselected"] == nil ? "no preselection" : "preselected \($0["preselected"]!)" } ?? "no event",
          plainStart != nil && plainStart?["preselected"] == nil)
    pressKey(escapeKey)
    wait(0.5)

    // 10. Safari reports a page selection differently from Chromium, so select there too.
    try run("/usr/bin/open", ["-a", "Safari", fixtureURL.path])
    defer {
        let closeFixtureTabs = """
            tell application "Safari" to repeat with w in windows
                close (every tab of w whose URL contains "\(fixtureURL.lastPathComponent)")
            end repeat
            """
        try? run("/usr/bin/osascript", ["-e", closeFixtureTabs])
    }
    guard
        let safari = poll(timeout: 10, { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first }),
        let safariText = poll(timeout: 20, { descendants(axApp(safari.processIdentifier)).first { ownText($0) == sentence } }),
        let safariFrame = frame(safariText)
    else { throw Failure(description: "the fixture did not open in Safari within 20 s") }
    safari.activate()
    wait(1)
    let safariShot = safariFrame.insetBy(dx: -200, dy: -150)
    let safariEnd = CGPoint(x: safariFrame.maxX - 1, y: safariFrame.midY)
    drag(from: CGPoint(x: safariFrame.minX + 1, y: safariFrame.midY), to: safariEnd)
    wait(0.5)
    let beforeSafari = traceEvents().count
    pressKey(spaceKey, flags: [.maskControl, .maskAlternate])
    let safariStart = poll(timeout: 5) {
        traceEvents().dropFirst(beforeSafari).first { $0["event"] as? String == "pointStarted" }
    }
    let safariPreselected = (safariStart?["preselected"] as? [Double]).flatMap { numbers -> CGRect? in
        numbers.count == 4 ? CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]) : nil
    }
    check("Safari selection: the shortcut starts with the selection highlighted",
          expected: describe(safariFrame), actual: describe(safariPreselected), near(safariPreselected, safariFrame))
    wait(0.3)
    screenshot("10-safari-selection-highlighted.png", of: safariShot)
    click(at: safariEnd)
    let safariContext = poll(timeout: 5) {
        traceEvents().dropFirst(beforeSafari).last { $0["event"] as? String == "context" }
    }
    let safariContextText = safariContext?["text"] as? String ?? "none"
    check("Safari selection: one click captures exactly the selected text",
          expected: sentence, actual: safariContextText, safariContextText == sentence)
    pressKey(escapeKey, pid: wieldPID)
    wait(0.5)
}

do {
    try main()
} catch {
    print("ERROR  \(error)")
    exit(2)
}

let failed = checks.filter { !$0.passed }
var report = "# Wield end-to-end run\n\n"
report += "App: `\(appURL.path)`\n\n| Result | Check | Expected | Actual |\n| --- | --- | --- | --- |\n"
for check in checks {
    let cells = [check.passed ? "PASS" : "FAIL", check.name, check.expected, check.actual]
        .map { $0.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
    report += "| " + cells.joined(separator: " | ") + " |\n"
}
try? report.write(to: out.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
print("\n\(checks.count - failed.count) of \(checks.count) checks passed. Report and screenshots: \(out.path)")
exit(failed.isEmpty ? 0 : 1)
