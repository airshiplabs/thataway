import Foundation

enum Profile {
    static var directory: URL {
        #if WIELD_TEST_HOOKS
        if let verifyDirectory { return verifyDirectory.appendingPathComponent("profile") }
        #endif
        return UserDefaults.standard.string(forKey: "SupportDirectory")
            .map { URL(fileURLWithPath: $0) }
            ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wield")
    }

    static var defaults: UserDefaults {
        #if WIELD_TEST_HOOKS
        if verifyDirectory != nil, let isolated = UserDefaults(suiteName: "com.airshiplabs.wield.verify") {
            return isolated
        }
        #endif
        return .standard
    }

    static var keychainService: String {
        #if WIELD_TEST_HOOKS
        if verifyDirectory != nil { return "com.airshiplabs.wield.verify" }
        #endif
        return Log.subsystem
    }

    #if WIELD_TEST_HOOKS
    static let verifyDirectory = ProcessInfo.processInfo.environment["WIELD_VERIFY_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }
    #endif
}
