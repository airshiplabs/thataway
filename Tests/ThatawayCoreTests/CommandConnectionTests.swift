import Foundation
import Testing
@testable import ThatawayCore

@Suite struct CommandConnectionTests {
    private let request = ChatRequest(
        context: PointContext(appName: "Messages", text: "lunch?"),
        messages: [ChatMessage(role: .user, text: "find a place")]
    )

    private func connection(
        _ command: String,
        format: CommandConnection.OutputFormat = .text
    ) -> CommandConnection {
        CommandConnection(
            command: command,
            format: format,
            environment: ProcessInfo.processInfo.environment,
            workingDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("thataway-tests-\(UUID().uuidString)")
        )
    }

    private func collect(_ connection: CommandConnection, _ request: ChatRequest) async throws -> String {
        var output = ""
        for try await piece in connection.reply(to: request) { output += piece }
        return output
    }

    @Test func promptArrivesOnStdinAndStdoutIsTheReply() async throws {
        let output = try await collect(connection("cat"), request)
        #expect(output == PromptComposer.transcript(for: request, imagePath: nil))
    }

    @Test func nonZeroExitThrowsStatusAndStderr() async {
        await #expect(throws: ConnectionError.commandFailed(status: 3, stderr: "oops")) {
            _ = try await collect(connection("cat >/dev/null; echo oops >&2; exit 3"), request)
        }
    }

    @Test func aCommandThatIgnoresStdinStillReplies() async throws {
        let output = try await collect(connection("echo ready"), request)
        #expect(output == "ready\n")
    }

    @Test func outputStreamsBeforeTheCommandExits() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        var firstPieceAfter: Duration?
        var output = ""
        let slow = connection("cat >/dev/null; printf first; sleep 1; printf second")
        for try await piece in slow.reply(to: request) {
            if firstPieceAfter == nil { firstPieceAfter = clock.now - start }
            output += piece
        }
        #expect(output == "firstsecond")
        #expect(try #require(firstPieceAfter) < .milliseconds(700))
    }

    @Test func screenshotIsWrittenForTheCommandAndRemovedAfterwards() async throws {
        var withImage = request
        withImage.context?.imagePNG = Data(repeating: 7, count: 1234)
        let reader = connection(#"cat >/dev/null; wc -c < "$THATAWAY_IMAGE""#)
        let output = try await collect(reader, withImage)
        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "1234")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: reader.workingDirectory.path)
        #expect(leftovers.isEmpty)
    }

    @Test func claudeStreamJSONYieldsOnlyTheTextDeltas() async throws {
        let lines = [
            #"{"type":"system","subtype":"init"}"#,
            #"{"type":"stream_event","event":{"type":"message_start"}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"hello "}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"there"}}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"hello there"}]}}"#,
            #"{"type":"result","is_error":false,"result":"hello there"}"#,
        ]
        let script = "cat >/dev/null; cat <<'JSONL'\n" + lines.joined(separator: "\n") + "\nJSONL"
        let output = try await collect(connection(script, format: .claudeStreamJSON), request)
        #expect(output == "hello there")
    }

    @Test func cancellingStopsEveryProcessTheCommandStarted() async throws {
        let marker = "4\(Int.random(in: 100_000...999_999))"
        let stuck = connection("cat >/dev/null; sleep \(marker) | cat")
        let consumer = Task { try await collect(stuck, request) }
        try await waitUntil { sleepIsRunning(marker) }
        consumer.cancel()
        try await waitUntil { !sleepIsRunning(marker) }
    }

    private func sleepIsRunning(_ marker: String) -> Bool {
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-f", "sleep \(marker)"]
        pgrep.standardOutput = FileHandle.nullDevice
        try? pgrep.run()
        pgrep.waitUntilExit()
        return pgrep.terminationStatus == 0
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<50 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("condition not met within 5 seconds")
    }
}

@Suite struct OutputDecoderTests {
    @Test func multiByteCharacterSplitAcrossChunksIsNotCorrupted() {
        var decoder = UTF8StreamDecoder()
        let bytes = Array("é✓".utf8)
        let first = decoder.decode(Data(bytes[0..<1]))
        let second = decoder.decode(Data(bytes[1..<3]))
        let third = decoder.decode(Data(bytes[3...]))
        #expect(first + second + third == "é✓")
        #expect(first.isEmpty)
    }

    @Test func wholeAssistantMessageIsUsedWhenNoPartialsWereSent() throws {
        var parser = ClaudeStreamJSON()
        let line = #"{"type":"assistant","message":{"content":[{"type":"text","text":"done"}]}}"#
        #expect(try parser.text(fromLine: line) == "done")
    }

    @Test func harnessErrorResultThrows() {
        var parser = ClaudeStreamJSON()
        #expect(throws: ConnectionError.api(message: "Credit balance is too low")) {
            try parser.text(fromLine: #"{"type":"result","is_error":true,"result":"Credit balance is too low"}"#)
        }
    }

    @Test func linesThatAreNotJSONPassThrough() throws {
        var parser = ClaudeStreamJSON()
        #expect(try parser.text(fromLine: "plain words") == "plain words\n")
    }
}

@Suite struct ShellEnvironmentTests {
    @Test func entriesAfterTheMarkerAreParsed() {
        let raw = "motd noise\n\(ShellEnvironment.marker)PATH=/opt/homebrew/bin:/usr/bin\0EQ=a=b\0"
        let environment = ShellEnvironment.parse(Data(raw.utf8))
        #expect(environment == ["PATH": "/opt/homebrew/bin:/usr/bin", "EQ": "a=b"])
    }

    @Test func outputWithoutTheMarkerIsRejected() {
        #expect(ShellEnvironment.parse(Data("PATH=/usr/bin\0".utf8)) == nil)
    }

    @Test func capturesTheEnvironmentOfARealShell() throws {
        let environment = try #require(ShellEnvironment.capture(shell: "/bin/zsh"))
        #expect(environment["PATH"]?.contains("/usr/bin") == true)
    }
}

@Suite struct ConnectionStoreTests {
    @Test func missingFileLoadsAsEmptySettings() throws {
        let store = ConnectionStore(fileURL: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).json"))
        #expect(try store.load() == ConnectionSettings())
    }

    @Test func savedSettingsLoadBackUnchanged() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("thataway-tests-\(UUID().uuidString)/connections.json")
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let configs = ConnectionPreset.allCases.map { $0.makeConfig() }
        let settings = ConnectionSettings(selectedID: configs[1].id, connections: configs)
        let store = ConnectionStore(fileURL: fileURL)
        try store.save(settings)
        #expect(try store.load() == settings)
        #expect(try store.load().selected == configs[1])
    }

    @Test func firstConnectionIsSelectedWhenNoneIsChosen() {
        let config = ConnectionPreset.ollama.makeConfig()
        #expect(ConnectionSettings(connections: [config]).selected == config)
    }
}
