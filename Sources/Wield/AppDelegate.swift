import AppKit
import WieldCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let appState = AppState()
    private let reader = ElementReader()
    private let chatPanel = ChatPanelController()
    private let settingsWindow = SettingsWindowController()
    private lazy var pointMode = PointModeController(reader: reader)
    private var statusItem: NSStatusItem?
    private var pointMenuItem: NSMenuItem?
    private var askMenuItem: NSMenuItem?
    private var hotKeyToken: HotKeyCenter.Token?
    private var askHotKeyToken: HotKeyCenter.Token?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        installStatusItem()
        appState.onHotKeyChange = { [weak self] in self?.registerHotKeys() }
        registerHotKeys()
        appState.loadShellEnvironment()
        pointMode.onSelection = { [weak self] selection in self?.openPanel(for: selection) }
        #if WIELD_TEST_HOOKS
        startControlServer()
        #endif

        Log.app.notice("launched; accessibility: \(Permissions.accessibilityGranted, privacy: .public), screen recording: \(Permissions.screenRecordingGranted, privacy: .public)")
        Trace.write("launched", ["accessibility": Permissions.accessibilityGranted])
        if !Permissions.accessibilityGranted { Permissions.promptForAccessibility() }
        if !Permissions.accessibilityGranted || appState.settings.connections.isEmpty {
            showSettings()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @objc private func togglePointMode() {
        guard Permissions.accessibilityGranted || Permissions.screenRecordingGranted else {
            showSettings()
            return
        }
        if pointMode.isActive {
            pointMode.stop()
            return
        }
        chatPanel.close()
        Task {
            let selected = await reader.focusedSelection()
            guard !pointMode.isActive else { return }
            pointMode.start(preselected: selected)
        }
    }

    @objc private func askWithoutPointing() {
        pointMode.stop()
        let pointer = NSEvent.mouseLocation
        chatPanel.show(
            anchorAppKitFrame: CGRect(x: pointer.x, y: pointer.y, width: 1, height: 1),
            highlightsAnchor: false,
            chip: nil,
            appState: appState,
            captureTask: Task { nil },
            reader: reader,
            notice: nil,
            onOpenSettings: { [weak self] in self?.showSettings() }
        )
    }

    @objc private func showSettings() {
        pointMode.stop()
        settingsWindow.show(appState: appState)
    }

    private func openPanel(for selection: Selection) {
        let watch = Stopwatch("click-to-input")
        let reader = reader
        let frame = selection.topLeftFrame
        let chip: ChatChip
        let captureTask: Task<PointCapture?, Never>
        var notice: String?

        switch selection.source {
        case let .element(target):
            let app = NSRunningApplication(processIdentifier: target.pid)
            chip = ChatChip(icon: app?.icon, title: app?.localizedName ?? "App", snippet: target.snippet)
            captureTask = Task {
                async let picture = Screenshotter.capture(ofTopLeftRect: frame, showing: target.pid)
                var capture = await reader.capture(target)
                capture.context.picture = await picture
                capture.context.pointedArea = frame
                Self.dumpIfAsked(capture.context)
                return capture
            }
        case let .region(ownerPID):
            let app = ownerPID.flatMap { NSRunningApplication(processIdentifier: $0) }
            let appName = app?.localizedName ?? "Screen"
            chip = ChatChip(icon: app?.icon, title: appName, snippet: "Selected area")
            if !Permissions.screenRecordingGranted {
                notice = "Screen Recording is off, so Wield cannot see this area. Turn it on in Settings."
            }
            let reason = Permissions.accessibilityGranted
                ? "a dragged area holds no single element"
                : "the Accessibility permission is off. Tell the user to turn it on in Wield Settings, then ask again"
            captureTask = Task {
                let context = PointContext(
                    appName: appName,
                    role: "screen region",
                    picture: await Screenshotter.capture(ofTopLeftRect: frame, showing: ownerPID),
                    pointedArea: frame,
                    actions: .unavailable(reason: reason)
                )
                Self.dumpIfAsked(context)
                return PointCapture(context: context, targets: nil, pointedPID: ownerPID)
            }
        }

        chatPanel.show(
            anchorAppKitFrame: selection.appKitFrame,
            highlightsAnchor: true,
            chip: chip,
            appState: appState,
            captureTask: captureTask,
            reader: reader,
            notice: notice,
            onOpenSettings: { [weak self] in self?.showSettings() }
        )
        watch.stop()
    }

    private static func dumpIfAsked(_ context: PointContext) {
        Trace.write("context", [
            "app": context.appName,
            "role": context.role ?? "",
            "text": context.text ?? "",
            "imageBytes": context.picture?.png.count ?? 0,
        ])
        guard Profile.defaults.bool(forKey: "DebugContextDump") else { return }
        let (scope, controlCount) = switch context.actions {
        case let .element(_, controls, _): ("element", controls.count)
        case .unavailable: ("unavailable", 0)
        }
        Log.app.notice("""
            context app=\(context.appName, privacy: .public) \
            window=\(context.windowTitle ?? "-", privacy: .public) \
            document=\(context.documentURL ?? "-", privacy: .public) \
            role=\(context.role ?? "-", privacy: .public) \
            scope=\(scope, privacy: .public) \
            controls=\(controlCount, privacy: .public) \
            imageBytes=\(context.picture?.png.count ?? 0, privacy: .public) \
            text=\(context.text ?? "-", privacy: .public)
            """)
    }

    private func registerHotKeys() {
        if let hotKeyToken { HotKeyCenter.shared.unregister(hotKeyToken) }
        if let askHotKeyToken { HotKeyCenter.shared.unregister(askHotKeyToken) }
        hotKeyToken = nil
        askHotKeyToken = nil
        do {
            hotKeyToken = try HotKeyCenter.shared.register(appState.hotKey) { [weak self] in
                self?.togglePointMode()
            }
            appState.hotKeyError = nil
        } catch {
            appState.hotKeyError = error.localizedDescription
            Log.app.error("\(error.localizedDescription, privacy: .public)")
            showSettings()
        }
        do {
            askHotKeyToken = try HotKeyCenter.shared.register(appState.askHotKey) { [weak self] in
                self?.askWithoutPointing()
            }
            appState.askHotKeyError = nil
        } catch {
            appState.askHotKeyError = error.localizedDescription
            Log.app.error("\(error.localizedDescription, privacy: .public)")
            showSettings()
        }
        pointMenuItem?.title = "Point at Something  \(appState.hotKey.display)"
        askMenuItem?.title = "Ask Without Pointing  \(appState.askHotKey.display)"
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(
            systemSymbolName: "cursorarrow.rays",
            accessibilityDescription: "Wield"
        )
        let menu = NSMenu()
        let point = menu.addItem(withTitle: "Point at Something", action: #selector(togglePointMode), keyEquivalent: "")
        point.target = self
        pointMenuItem = point
        let ask = menu.addItem(withTitle: "Ask Without Pointing", action: #selector(askWithoutPointing), keyEquivalent: "")
        ask.target = self
        askMenuItem = ask
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
            .target = self
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit Wield",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        item.menu = menu
        statusItem = item
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
            .target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Wield", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
    }
}

#if WIELD_TEST_HOOKS
extension AppDelegate {
    private func startControlServer() {
        guard let directory = Profile.verifyDirectory else { return }
        do {
            try ControlServer.start(socketPath: directory.appendingPathComponent("control.sock").path) {
                [weak self] request in
                await self?.controlReply(to: request) ?? Data()
            }
        } catch {
            fatalError("control server did not start: \(error.localizedDescription)")
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Profile.verifyDirectory != nil else { return .terminateNow }
        Log.app.notice("ignored a quit request; scripts/verify/session.py down stops this app")
        return .terminateCancel
    }

    private func controlReply(to request: Data) async -> Data {
        var reply: [String: Any]
        do {
            guard let command = try JSONSerialization.jsonObject(with: request) as? [String: Any] else {
                throw ControlError("the request is not a JSON object")
            }
            reply = try await run(command)
            reply["ok"] = true
        } catch {
            reply = ["ok": false, "error": error.localizedDescription]
        }
        do {
            return try JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys])
        } catch {
            return Data(#"{"ok":false,"error":"the reply could not be encoded as JSON"}"#.utf8)
        }
    }

    private func run(_ command: [String: Any]) async throws -> [String: Any] {
        func number(_ name: String) throws -> Double {
            guard let value = command[name] as? Double else { throw ControlError("missing number \"\(name)\"") }
            return value
        }
        func text(_ name: String) throws -> String {
            guard let value = command[name] as? String else { throw ControlError("missing string \"\(name)\"") }
            return value
        }
        func point(_ x: String, _ y: String) throws -> CGPoint {
            CGPoint(x: try number(x), y: try number(y))
        }

        let name = try text("command")
        switch name {
        case "state":
            return state
        case "key":
            try await InputSynthesizer.key(
                code: CGKeyCode(try number("code")),
                flags: InputSynthesizer.flags(named: command["modifiers"] as? [String] ?? [])
            )
        case "type":
            try await InputSynthesizer.type(try text("text"))
        case "move":
            try await InputSynthesizer.move(to: try point("x", "y"))
        case "click":
            try await InputSynthesizer.click(at: try point("x", "y"))
        case "drag":
            let busy = command["mainBusySeconds"] as? Double ?? 0
            if busy > 0 {
                // Runs once this handler awaits the drag, which posts off the main thread, so
                // AppKit gets the press only after the pointer has moved on.
                DispatchQueue.main.async { Thread.sleep(forTimeInterval: busy) }
            }
            try await InputSynthesizer.drag(from: try point("x1", "y1"), to: try point("x2", "y2"))
        case "scroll":
            try await InputSynthesizer.scroll(deltaY: Int32(try number("deltaY")))
        case "screenshot":
            let crop = command["width"] == nil ? nil : CGRect(
                origin: try point("x", "y"),
                size: CGSize(width: try number("width"), height: try number("height"))
            )
            try await ScreenSnapshot.mainDisplayPNG(croppedTo: crop)
                .write(to: URL(fileURLWithPath: try text("path")))
        case "show-settings":
            showSettings()
        case "close-settings":
            NSApp.windows.first { $0.title == "Wield Settings" }?.close()
        case "settings-elements":
            let elements = await reader.settingsElements().map { element -> [String: Any] in
                var entry: [String: Any] = ["role": element.role, "frame": Probe.json(element.frame)]
                entry["label"] = element.label
                entry["value"] = element.value
                return entry
            }
            return ["elements": elements]
        case "select-connection":
            appState.settings.selectedID = try connection(named: try text("name")).id
        case "target-read-delay":
            reader.targetReadDelay = try number("seconds")
        case "step-start-delay":
            reader.stepStartDelay = try number("seconds")
        case "key-post-delay":
            InputPoster.keyPostDelay = try number("seconds")
        case "write-api-key":
            Keychain.write(try text("key"), account: try connection(named: try text("name")).id.uuidString)
        default:
            throw ControlError("unknown command \"\(name)\"")
        }
        return [:]
    }

    private func connection(named name: String) throws -> ConnectionConfig {
        guard let connection = appState.settings.connections.first(where: { $0.name == name }) else {
            throw ControlError("no connection named \"\(name)\"")
        }
        return connection
    }

    private var state: [String: Any] {
        let pointer = ScreenGeometry.flipped(NSEvent.mouseLocation, primaryScreenHeight: Probe.primaryScreenHeight)
        var result: [String: Any] = [
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "accessibility": Permissions.accessibilityGranted,
            "screenRecording": Permissions.screenRecordingGranted,
            "inputPosting": Permissions.inputPostingGranted,
            "pointer": ["x": Double(pointer.x), "y": Double(pointer.y)],
            "pointMode": pointMode.probe,
            "panel": chatPanel.probe,
            "connections": appState.settings.connections.map(\.name),
            "pointShortcut": appState.hotKey.display,
            "askShortcut": appState.askHotKey.display,
        ]
        let settings = NSApp.windows.first { $0.title == "Wield Settings" && $0.isVisible }
        result["settingsVisible"] = settings != nil
        result["settingsFrame"] = settings.map { Probe.topLeft(appKitRect: $0.frame) }
        result["frontmostApp"] = NSWorkspace.shared.frontmostApplication?.localizedName
        result["selectedConnection"] = appState.settings.selected.map {
            $0.title(reportedModel: appState.reportedModels[$0.id])
        }
        result["shortcutError"] = appState.hotKeyError ?? appState.askHotKeyError
        result["actionRun"] = ["stepStartWaits": reader.stepStartWaits, "pausedChecks": reader.pausedChecks]
        return result
    }
}
#endif
