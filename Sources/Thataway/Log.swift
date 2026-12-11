import Foundation
import os

enum Log {
    static let subsystem = "com.airshiplabs.thataway"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let timing = Logger(subsystem: subsystem, category: "timing")
    static let signposter = OSSignposter(subsystem: subsystem, category: "timing")
}

struct Stopwatch {
    private let name: StaticString
    private let quiet: Bool
    private let start = ContinuousClock.now
    private let state: OSSignpostIntervalState

    init(_ name: StaticString, quiet: Bool = false) {
        self.name = name
        self.quiet = quiet
        self.state = Log.signposter.beginInterval(name)
    }

    func stop() {
        Log.signposter.endInterval(name, state)
        let elapsed = ContinuousClock.now - start
        let milliseconds = Double(elapsed.components.attoseconds) / 1e15
            + Double(elapsed.components.seconds) * 1000
        let line = "\(name) \(String(format: "%.2f", milliseconds)) ms"
        if quiet {
            Log.timing.debug("\(line, privacy: .public)")
        } else {
            Log.timing.notice("\(line, privacy: .public)")
        }
    }
}
