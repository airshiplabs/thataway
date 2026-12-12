import AppKit
import Observation
import ThatawayCore

struct MissingConnectionError: LocalizedError {
    let errorDescription: String?
}

@MainActor
@Observable
final class AppState {
    private static let hotKeyDefaultsKey = "HotKey"
    private static let askHotKeyDefaultsKey = "AskHotKey"
    private static let inputModeDefaultsKey = "DefaultInputMode"

    var settings: ConnectionSettings {
        didSet { saveSettings() }
    }

    var hotKey: KeyCombo {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(hotKey), forKey: Self.hotKeyDefaultsKey)
            onHotKeyChange?()
        }
    }

    var askHotKey: KeyCombo {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(askHotKey), forKey: Self.askHotKeyDefaultsKey)
            onHotKeyChange?()
        }
    }

    var defaultInputMode: InputMode {
        didSet { UserDefaults.standard.set(defaultInputMode.rawValue, forKey: Self.inputModeDefaultsKey) }
    }

    var hotKeyError: String?
    var askHotKeyError: String?
    var reportedModels: [UUID: String] = [:]
    var shellEnvironment = ProcessInfo.processInfo.environment

    @ObservationIgnored var onHotKeyChange: (() -> Void)?
    @ObservationIgnored private let store: ConnectionStore

    init() {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Thataway")
        store = ConnectionStore(fileURL: directory.appendingPathComponent("connections.json"))
        do {
            settings = try store.load()
        } catch {
            Log.app.error("could not read connections: \(error.localizedDescription, privacy: .public)")
            settings = ConnectionSettings()
        }
        if let old = UserDefaults(suiteName: LegacyDefaults.oldBundleIdentifier) {
            LegacyDefaults.copyMissing(
                [Self.hotKeyDefaultsKey, Self.askHotKeyDefaultsKey],
                from: old,
                to: .standard
            )
        }
        hotKey = UserDefaults.standard.data(forKey: Self.hotKeyDefaultsKey)
            .flatMap { try? JSONDecoder().decode(KeyCombo.self, from: $0) } ?? .standard
        askHotKey = UserDefaults.standard.data(forKey: Self.askHotKeyDefaultsKey)
            .flatMap { try? JSONDecoder().decode(KeyCombo.self, from: $0) } ?? .standardAsk
        defaultInputMode = UserDefaults.standard.string(forKey: Self.inputModeDefaultsKey)
            .flatMap(InputMode.init(rawValue:)) ?? .typing
    }

    func loadShellEnvironment() {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        Task.detached(priority: .utility) {
            guard let environment = ShellEnvironment.capture(shell: shell) else {
                Log.app.error("could not read the login shell environment; commands use the app's own")
                return
            }
            await MainActor.run { self.shellEnvironment = environment }
        }
    }

    func add(_ preset: ConnectionPreset) {
        let config = preset.makeConfig()
        settings.connections.append(config)
        settings.selectedID = config.id
    }

    func remove(_ id: UUID) {
        Keychain.write("", account: id.uuidString)
        settings.connections.removeAll { $0.id == id }
        if settings.selectedID == id { settings.selectedID = settings.connections.first?.id }
    }

    func makeSelectedConnection() throws -> any Connection {
        guard let config = settings.selected else {
            throw MissingConnectionError(errorDescription: "No connection yet. Add one in Settings.")
        }
        switch config.kind {
        case let .api(baseURL, model, acceptsImages):
            guard let url = URL(string: baseURL), url.scheme?.hasPrefix("http") == true else {
                throw ConnectionError.invalidBaseURL(baseURL)
            }
            return OpenAICompatibleConnection(
                baseURL: url,
                model: model,
                apiKey: Keychain.read(account: config.id.uuidString),
                acceptsImages: acceptsImages
            )
        case let .command(command, format):
            guard !command.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw MissingConnectionError(errorDescription: "\"\(config.name)\" has no command. Set one in Settings.")
            }
            return CommandConnection(
                command: command,
                format: format,
                environment: shellEnvironment,
                workingDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("Thataway")
            )
        }
    }

    private func saveSettings() {
        do {
            try store.save(settings)
        } catch {
            Log.app.error("could not save connections: \(error.localizedDescription, privacy: .public)")
        }
    }
}
