import Foundation

// Maintenance shaft for scripts/e2e.sh. Launching with `-TraceFile <path>` appends one
// JSON object per line for each thing a user would see or send. Off unless the key is set.
enum Trace {
    private static let fileURL = UserDefaults.standard.string(forKey: "TraceFile")
        .map { URL(fileURLWithPath: $0) }

    static func write(_ event: String, _ fields: [String: Any] = [:]) {
        guard let fileURL else { return }
        var record = fields
        record["event"] = event
        guard var line = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else {
            return
        }
        line.append(0x0A)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    static func frame(_ rect: CGRect) -> [Double] {
        [rect.minX, rect.minY, rect.width, rect.height].map(Double.init)
    }
}
