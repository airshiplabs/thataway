import Foundation

public enum ShellEnvironment {
    static let marker = "__THATAWAY_ENV_START__"

    public static func parse(_ output: Data) -> [String: String]? {
        guard let markerRange = output.range(of: Data(marker.utf8)) else { return nil }
        var environment: [String: String] = [:]
        for entry in output[markerRange.upperBound...].split(separator: 0) {
            let pair = String(decoding: entry, as: UTF8.self)
            guard let equals = pair.firstIndex(of: "=") else { continue }
            environment[String(pair[..<equals])] = String(pair[pair.index(after: equals)...])
        }
        return environment.isEmpty ? nil : environment
    }

    public static func capture(shell: String, timeout: TimeInterval = 5) -> [String: String]? {
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-lic", "printf '%s' \(marker); env -0"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let deadline = DispatchWorkItem { [process] in
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        return parse(output)
    }
}
