import Foundation
import Testing
@testable import WieldCore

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
                .appendingPathComponent("wield-tests-\(UUID().uuidString)")
        )
    }

    private func collect(_ connection: CommandConnection, _ request: ChatRequest) async throws -> String {
        var output = ""
        for try await event in connection.reply(to: request) {
            if case let .text(piece) = event { output += piece }
        }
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
        for try await event in slow.reply(to: request) {
            guard case let .text(piece) = event else { continue }
            if firstPieceAfter == nil { firstPieceAfter = clock.now - start }
            output += piece
        }
        #expect(output == "firstsecond")
        #expect(try #require(firstPieceAfter) < .milliseconds(700))
    }

    @Test func screenshotIsWrittenForTheCommandAndRemovedAfterwards() async throws {
        var withImage = request
        withImage.context?.picture = ScreenPicture(
            png: Data(repeating: 7, count: 1234), pixelWidth: 10, pixelHeight: 10,
            topLeftRect: CGRect(x: 0, y: 0, width: 10, height: 10), coverage: .pointedArea
        )
        let reader = connection(#"cat >/dev/null; wc -c < "$WIELD_IMAGE""#)
        let output = try await collect(reader, withImage)
        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "1234")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: reader.workingDirectory.path)
        #expect(leftovers.isEmpty)
    }

    @Test func claudeStreamJSONYieldsOnlyTheTextDeltas() async throws {
        let lines = [
            #"{"type":"system","subtype":"init","model":"claude-test-1"}"#,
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

    @Test func gooseStreamJSONYieldsOnlyTheAssistantText() async throws {
        let lines = [
            #"{"type":"message","message":{"id":"a","role":"assistant","content":[{"type":"thinking","thinking":"plan"},{"type":"toolRequest","id":"t1","toolCall":{"status":"success","value":{"name":"web_search"}}}]}}"#,
            #"{"type":"message","message":{"id":"u","role":"user","content":[{"type":"toolResponse","id":"t1","toolResult":{"status":"success","value":{"content":[{"type":"text","text":"title Matt Patricia - Wikipedia"}]}}}]}}"#,
            #"{"type":"message","message":{"id":"b","role":"assistant","content":[{"type":"text","text":"He coached "}]}}"#,
            #"{"type":"message","message":{"id":"b","role":"assistant","content":[{"type":"text","text":"linebackers."}]}}"#,
            #"{"type":"complete","total_tokens":10}"#,
        ]
        let script = "cat >/dev/null; cat <<'JSONL'\n" + lines.joined(separator: "\n") + "\nJSONL"
        let output = try await collect(connection(script, format: .gooseStreamJSON), request)
        #expect(output == "He coached linebackers.")
    }

    @Test func gooseStreamJSONSeparatesAssistantMessages() async throws {
        let lines = [
            #"{"type":"message","message":{"id":"a","role":"assistant","content":[{"type":"text","text":"Searching."}]}}"#,
            #"{"type":"message","message":{"id":"b","role":"assistant","content":[{"type":"text","text":"Found it."}]}}"#,
        ]
        let script = "cat >/dev/null; cat <<'JSONL'\n" + lines.joined(separator: "\n") + "\nJSONL"
        let output = try await collect(connection(script, format: .gooseStreamJSON), request)
        #expect(output == "Searching.\n\nFound it.")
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

    @Test func goosePresetSendsThePromptToGooseOnStdin() async throws {
        let bin = FileManager.default.temporaryDirectory
            .appendingPathComponent("wield-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: bin) }
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fakeGoose = bin.appendingPathComponent("goose")
        let script = #"""
        #!/bin/sh
        bytes=$(wc -c | tr -d ' ')
        echo '{"type":"message","message":{"id":"a","role":"assistant","content":[{"type":"text","text":"args: '"$*"' stdin: '"$bytes"'"}]}}'
        """#
        try script.write(to: fakeGoose, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeGoose.path)

        let config = ConnectionPreset.goose.makeConfig()
        guard case let .command(command, format) = config.kind else {
            Issue.record("Goose preset is not a command connection")
            return
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = bin.path + ":" + (environment["PATH"] ?? "")
        let goose = CommandConnection(
            command: command,
            format: format,
            environment: environment,
            workingDirectory: bin.appendingPathComponent("work")
        )

        let output = try await collect(goose, request)
        #expect(config.name == "Goose")
        let promptBytes = PromptComposer.transcript(for: request, imagePath: nil).utf8.count
        #expect(output == "args: run --no-session -q --output-format stream-json -i - stdin: \(promptBytes)")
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
        #expect(try parser.event(fromLine: line) == .text("done"))
    }

    @Test func harnessErrorResultThrows() {
        var parser = ClaudeStreamJSON()
        #expect(throws: ConnectionError.api(message: "Credit balance is too low")) {
            try parser.event(fromLine: #"{"type":"result","is_error":true,"result":"Credit balance is too low"}"#)
        }
    }

    @Test func linesThatAreNotJSONPassThrough() throws {
        var parser = ClaudeStreamJSON()
        #expect(try parser.event(fromLine: "plain words") == .text("plain words\n"))
    }

    @Test func initLineReportsTheModelTheHarnessUses() throws {
        var parser = ClaudeStreamJSON()
        let line = #"{"type":"system","subtype":"init","model":"claude-test-1"}"#
        #expect(try parser.event(fromLine: line) == .model("claude-test-1"))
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
            .appendingPathComponent("wield-tests-\(UUID().uuidString)/connections.json")
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let configs = ConnectionPreset.allCases.map { $0.makeConfig() }
        let settings = ConnectionSettings(selectedID: configs[1].id, connections: configs)
        let store = ConnectionStore(fileURL: fileURL)
        try store.save(settings)
        #expect(try store.load() == settings)
        #expect(try store.load().selected == configs[1])
    }

    @Test func unreadableFileIsSetAsideNotOverwritten() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wield-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("connections.json")
        let unreadable = #"{"connections":[{"kind":{"command":{"format":"fromTheFuture"}}}]}"#
        try unreadable.write(to: fileURL, atomically: true, encoding: .utf8)
        let store = ConnectionStore(fileURL: fileURL)

        let error = try #require(throws: ConnectionStore.UnreadableFile.self) { try store.load() }
        try store.save(ConnectionSettings())

        #expect(try String(contentsOf: error.setAsideURL, encoding: .utf8) == unreadable)
        #expect(error.setAsideURL.deletingLastPathComponent().path == directory.path)
        #expect(error.errorDescription?.contains(error.setAsideURL.path) == true)
        #expect(try store.load() == ConnectionSettings())
    }

    @Test func fileThatCannotBeReadStaysInPlace() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wield-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("connections.json")
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)
        let store = ConnectionStore(fileURL: fileURL)

        #expect(throws: (any Error).self) { try store.load() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["connections.json"])
    }

    @Test func firstConnectionIsSelectedWhenNoneIsChosen() {
        let config = ConnectionPreset.ollama.makeConfig()
        #expect(ConnectionSettings(connections: [config]).selected == config)
    }

    @Test func titleOfAnAPIConnectionNamesItsConfiguredModel() {
        #expect(ConnectionPreset.ollama.makeConfig().title(reportedModel: nil) == "Ollama · llama3.2")
        #expect(ConnectionPreset.openAICompatible.makeConfig().title(reportedModel: nil) == "API")
    }

    @Test func titleOfACommandConnectionNamesTheModelItReported() {
        let config = ConnectionPreset.claudeCode.makeConfig()
        #expect(config.title(reportedModel: nil) == "Claude Code")
        #expect(config.title(reportedModel: "claude-test-1") == "Claude Code · claude-test-1")
    }
}
