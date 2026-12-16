import Foundation

public struct CommandConnection: Connection {
    public enum OutputFormat: String, Codable, Sendable, CaseIterable {
        case text
        case claudeStreamJSON
        case gooseStreamJSON
    }

    public let command: String
    public let format: OutputFormat
    public let environment: [String: String]
    public let workingDirectory: URL

    public init(
        command: String,
        format: OutputFormat,
        environment: [String: String],
        workingDirectory: URL
    ) {
        self.command = command
        self.format = format
        self.environment = environment
        self.workingDirectory = workingDirectory
    }

    static let jobControlWrapper = """
        exec 3>&2 2>/dev/null
        set -m
        ( eval "$WIELD_COMMAND" ) <&0 2>&3 3>&- &
        child=$!
        trap 'kill -TERM -- "-$child" 2>/dev/null' TERM INT
        wait "$child"
        """

    public func reply(to request: ChatRequest) -> AsyncThrowingStream<ReplyEvent, Error> {
        AsyncThrowingStream { continuation in
            let run = Run(connection: self, request: request, continuation: continuation)
            continuation.onTermination = { _ in run.cancel() }
            DispatchQueue.global(qos: .userInitiated).async { run.start() }
        }
    }
}

private final class Run: @unchecked Sendable {
    private let connection: CommandConnection
    private let request: ChatRequest
    private let continuation: AsyncThrowingStream<ReplyEvent, Error>.Continuation
    private let process = Process()
    private let lock = NSLock()
    private var cancelled = false

    init(
        connection: CommandConnection,
        request: ChatRequest,
        continuation: AsyncThrowingStream<ReplyEvent, Error>.Continuation
    ) {
        self.connection = connection
        self.request = request
        self.continuation = continuation
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if process.isRunning { process.terminate() }
        }
    }

    func start() {
        signal(SIGPIPE, SIG_IGN)
        do {
            try runWithScreenshotFile()
            continuation.finish()
        } catch {
            continuation.finish(throwing: error)
        }
    }

    private func runWithScreenshotFile() throws {
        var imageURL: URL?
        defer { imageURL.map { try? FileManager.default.removeItem(at: $0) } }
        try FileManager.default.createDirectory(
            at: connection.workingDirectory,
            withIntermediateDirectories: true
        )
        if let imagePNG = request.context?.picture?.png {
            let url = connection.workingDirectory
                .appendingPathComponent("pointed-\(UUID().uuidString).png")
            try imagePNG.write(to: url)
            imageURL = url
        }
        try run(imagePath: imageURL?.path)
    }

    private func run(imagePath: String?) throws {
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        var environment = connection.environment
        environment["WIELD_COMMAND"] = connection.command
        environment["WIELD_IMAGE"] = imagePath
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", CommandConnection.jobControlWrapper]
        process.environment = environment
        process.currentDirectoryURL = connection.workingDirectory
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let started: Bool = try lock.withLock {
            guard !cancelled else { return false }
            do {
                try process.run()
            } catch {
                throw ConnectionError.commandNotStarted(reason: error.localizedDescription)
            }
            return true
        }
        guard started else { return }

        let prompt = Data(PromptComposer.transcript(for: request, imagePath: imagePath).utf8)
        DispatchQueue.global(qos: .userInitiated).async {
            try? stdin.fileHandleForWriting.write(contentsOf: prompt)
            try? stdin.fileHandleForWriting.close()
        }

        let stderrText = LockedText()
        let stderrDone = DispatchGroup()
        stderrDone.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrText.set(String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
            stderrDone.leave()
        }

        var decoder = OutputDecoder(format: connection.format)
        var decodeError: Error?
        while true {
            let data = stdout.fileHandleForReading.availableData
            if data.isEmpty { break }
            guard decodeError == nil else { continue }
            do {
                for event in try decoder.consume(data) { continuation.yield(event) }
            } catch {
                decodeError = error
                process.terminate()
            }
        }
        process.waitUntilExit()
        stderrDone.wait()

        if let decodeError { throw decodeError }
        for event in try decoder.finish() { continuation.yield(event) }
        let wasCancelled = lock.withLock { cancelled }
        if process.terminationStatus != 0, !wasCancelled {
            throw ConnectionError.commandFailed(
                status: process.terminationStatus,
                stderr: stderrText.value.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }
}

private final class LockedText: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    var value: String { lock.withLock { text } }

    func set(_ newValue: String) {
        lock.withLock { text = newValue }
    }
}
