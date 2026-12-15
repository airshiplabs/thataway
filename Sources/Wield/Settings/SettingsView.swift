import AppKit
import Carbon.HIToolbox
import SwiftUI
import WieldCore

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func show(appState: AppState) {
        if window == nil {
            let created = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 540, height: 620),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            created.title = "Wield Settings"
            created.isReleasedWhenClosed = false
            created.contentView = NSHostingView(rootView: SettingsView(appState: appState))
            created.center()
            window = created
        }
        guard let window else { return }
        Desktop.activateApp()
        Desktop.show(window)
        Desktop.giveKeys(to: window)
    }
}

struct SettingsView: View {
    @Bindable var appState: AppState

    var body: some View {
        Form {
            Section("Permissions") {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    PermissionRow(
                        title: "Accessibility",
                        detail: "Lets Wield find and read the element under your pointer.",
                        granted: Permissions.accessibilityGranted,
                        grant: {
                            Permissions.promptForAccessibility()
                            Permissions.openAccessibilitySettings()
                        }
                    )
                    PermissionRow(
                        title: "Screen Recording",
                        detail: "Lets Wield send a picture of what you pointed at. Relaunch Wield after turning it on.",
                        granted: Permissions.screenRecordingGranted,
                        grant: {
                            Task {
                                await Permissions.promptForScreenRecording()
                                Permissions.openScreenRecordingSettings()
                            }
                        }
                    )
                }
            }

            Section("Shortcut") {
                HotKeyRecorder(title: "Point mode", combo: $appState.hotKey)
                if let hotKeyError = appState.hotKeyError {
                    Text(hotKeyError).font(.caption).foregroundStyle(.red)
                }
                HotKeyRecorder(title: "Ask without pointing", combo: $appState.askHotKey)
                if let askHotKeyError = appState.askHotKeyError {
                    Text(askHotKeyError).font(.caption).foregroundStyle(.red)
                }
            }

            Section("Input") {
                Picker("Start the chat with", selection: $appState.defaultInputMode) {
                    ForEach(InputMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }

            Section("Connections") {
                if appState.settings.connections.isEmpty {
                    Text("Add a connection to choose which model or harness answers.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Answer with", selection: selectedID) {
                        ForEach(appState.settings.connections) { connection in
                            Text(connection.name).tag(connection.id)
                        }
                    }
                }
                ForEach($appState.settings.connections) { $connection in
                    ConnectionEditor(connection: $connection) { appState.remove(connection.id) }
                }
                Menu("Add Connection") {
                    ForEach(ConnectionPreset.allCases) { preset in
                        Button(preset.title) { appState.add(preset) }
                    }
                }
                .fixedSize()
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 620)
    }

    private var selectedID: Binding<UUID> {
        Binding(
            get: { appState.settings.selected?.id ?? UUID() },
            set: { appState.settings.selectedID = $0 }
        )
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let grant: () -> Void

    var body: some View {
        LabeledContent {
            if granted {
                Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Turn On…", action: grant)
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }
}

private struct HotKeyRecorder: View {
    let title: String
    @Binding var combo: KeyCombo
    @State private var monitor: Any?

    var body: some View {
        LabeledContent(title) {
            Button(monitor == nil ? combo.display : "Press a shortcut…") {
                if monitor == nil { startRecording() } else { stopRecording() }
            }
        }
        .onDisappear(perform: stopRecording)
    }

    private func startRecording() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if Int(event.keyCode) != kVK_Escape, let combo = KeyCombo(event: event) {
                self.combo = combo
            }
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

private struct ConnectionEditor: View {
    @Binding var connection: ConnectionConfig
    let onDelete: () -> Void

    @State private var apiKey = ""

    var body: some View {
        DisclosureGroup(connection.name.isEmpty ? "Untitled" : connection.name) {
            TextField("Name", text: $connection.name)
            switch connection.kind {
            case let .api(baseURL, model, acceptsImages):
                TextField("Base URL", text: Binding(
                    get: { baseURL },
                    set: { connection.kind = .api(baseURL: $0, model: model, acceptsImages: acceptsImages) }
                ))
                TextField("Model", text: Binding(
                    get: { model },
                    set: { connection.kind = .api(baseURL: baseURL, model: $0, acceptsImages: acceptsImages) }
                ))
                SecureField("API key", text: $apiKey)
                    .onAppear { apiKey = Keychain.read(account: connection.id.uuidString) ?? "" }
                    .onChange(of: apiKey) { Keychain.write(apiKey, account: connection.id.uuidString) }
                Toggle("Model accepts images", isOn: Binding(
                    get: { acceptsImages },
                    set: { connection.kind = .api(baseURL: baseURL, model: model, acceptsImages: $0) }
                ))
            case let .command(command, format):
                VStack(alignment: .leading, spacing: 6) {
                    Text("Command")
                    TextField("Command", text: Binding(
                        get: { command },
                        set: { connection.kind = .command(command: $0, format: format) }
                    ), axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .font(.system(.body, design: .monospaced))
                    Text("The prompt is sent on stdin. The reply is read from stdout. A screenshot path is in $WIELD_IMAGE.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Picker("Output", selection: Binding(
                    get: { format },
                    set: { connection.kind = .command(command: command, format: $0) }
                )) {
                    Text("Plain text").tag(CommandConnection.OutputFormat.text)
                    Text("Claude Code stream-json").tag(CommandConnection.OutputFormat.claudeStreamJSON)
                    Text("Goose stream-json").tag(CommandConnection.OutputFormat.gooseStreamJSON)
                }
            }
            Button("Delete Connection", role: .destructive, action: onDelete)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}
