import Foundation
import Testing
@testable import WieldCore

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Stub {
        let status: Int
        let body: String
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubs: [String: Stub] = [:]
    nonisolated(unsafe) private static var requests: [String: URLRequest] = [:]

    static func session(host: String, stub: Stub) -> URLSession {
        lock.withLock { stubs[host] = stub }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func lastRequest(host: String) -> URLRequest? {
        lock.withLock { requests[host] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let host = url.host else { return }
        let stub = Self.lock.withLock {
            Self.requests[host] = request
            return Self.stubs[host]
        }
        guard let stub, let response = HTTPURLResponse(
            url: url,
            statusCode: stub.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(stub.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct SSEParserTests {
    @Test func contentDeltaIsExtracted() throws {
        let line = #"data: {"choices":[{"delta":{"content":"Hel"}}]}"#
        #expect(try SSEParser.event(fromLine: line) == .delta("Hel"))
    }

    @Test func doneMarkerEndsTheStream() throws {
        #expect(try SSEParser.event(fromLine: "data: [DONE]") == .done)
    }

    @Test func nonDataLinesAndEmptyDeltasAreSkipped() throws {
        #expect(try SSEParser.event(fromLine: ": keep-alive") == nil)
        #expect(try SSEParser.event(fromLine: "event: ping") == nil)
        #expect(try SSEParser.event(fromLine: #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#) == nil)
        #expect(try SSEParser.event(fromLine: "data: not json") == nil)
    }

    @Test func errorPayloadThrowsItsMessage() {
        #expect(throws: ConnectionError.api(message: "model not found")) {
            try SSEParser.event(fromLine: #"data: {"error":{"message":"model not found"}}"#)
        }
    }
}

@Suite struct OpenAICompatibleConnectionTests {
    private let request = ChatRequest(
        context: PointContext(
            appName: "Calendar", text: "Launch review",
            picture: ScreenPicture(
                png: Data([1, 2, 3]), pixelWidth: 3, pixelHeight: 1,
                topLeftRect: CGRect(x: 0, y: 0, width: 3, height: 1), coverage: .pointedArea
            )
        ),
        messages: [ChatMessage(role: .user, text: "what changed?")]
    )

    private func body(acceptsImages: Bool) throws -> [String: Any] {
        let data = try OpenAICompatibleConnection.requestBody(
            for: request,
            model: "test-model",
            acceptsImages: acceptsImages
        )
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func bodyAsksForAStreamFromTheChosenModel() throws {
        let body = try body(acceptsImages: false)
        #expect(body["model"] as? String == "test-model")
        #expect(body["stream"] as? Bool == true)
    }

    @Test func contextGoesInTheSystemMessage() throws {
        let messages = try #require(try body(acceptsImages: false)["messages"] as? [[String: Any]])
        let system = try #require(messages.first?["content"] as? String)
        #expect(messages.first?["role"] as? String == "system")
        #expect(system.contains("App: Calendar"))
        #expect(system.contains("Launch review"))
        #expect(messages.last?["content"] as? String == "what changed?")
    }

    @Test func imageIsAttachedToTheLastUserMessageOnlyWhenAccepted() throws {
        var twoTurns = request
        twoTurns.messages = [
            ChatMessage(role: .user, text: "what changed?"),
            ChatMessage(role: .assistant, text: "Clicking it."),
            ChatMessage(role: .user, text: PromptComposer.lookNote),
        ]
        let data = try OpenAICompatibleConnection.requestBody(for: twoTurns, model: "test-model", acceptsImages: true)
        let twoTurnBody = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try #require(twoTurnBody["messages"] as? [[String: Any]])
        #expect(messages[1]["content"] as? String == "what changed?")
        let parts = try #require(messages.last?["content"] as? [[String: Any]])
        #expect(parts.first?["text"] as? String == PromptComposer.lookNote)
        let imageURL = try #require((parts.last?["image_url"] as? [String: Any])?["url"] as? String)
        #expect(imageURL == "data:image/png;base64,AQID")
        let system = try #require(messages.first?["content"] as? String)
        #expect(system.contains("screenshot of what they pointed at is attached"))

        let withoutImages = try #require(try body(acceptsImages: false)["messages"] as? [[String: Any]])
        #expect(withoutImages.last?["content"] as? String == "what changed?")
    }

    @Test func streamedDeltasArriveInOrderAndStopAtDone() async throws {
        let sse = """
            data: {"choices":[{"delta":{"role":"assistant"}}]}

            data: {"choices":[{"delta":{"content":"Two "}}]}

            data: {"choices":[{"delta":{"content":"things."}}]}

            data: [DONE]

            data: {"choices":[{"delta":{"content":"ignored"}}]}
            """
        let connection = OpenAICompatibleConnection(
            baseURL: URL(string: "https://stream.test/v1")!,
            model: "m",
            apiKey: "secret",
            acceptsImages: false,
            session: StubURLProtocol.session(host: "stream.test", stub: .init(status: 200, body: sse))
        )
        var pieces: [ReplyEvent] = []
        for try await piece in connection.reply(to: request) { pieces.append(piece) }
        #expect(pieces == [.text("Two "), .text("things.")])

        let sent = try #require(StubURLProtocol.lastRequest(host: "stream.test"))
        #expect(sent.url?.absoluteString == "https://stream.test/v1/chat/completions")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
    }

    @Test func httpErrorCarriesStatusAndResponseBody() async {
        let connection = OpenAICompatibleConnection(
            baseURL: URL(string: "https://denied.test/v1")!,
            model: "m",
            apiKey: nil,
            acceptsImages: false,
            session: StubURLProtocol.session(
                host: "denied.test",
                stub: .init(status: 401, body: #"{"error":"bad key"}"#)
            )
        )
        await #expect(throws: ConnectionError.http(status: 401, body: #"{"error":"bad key"}"#)) {
            for try await _ in connection.reply(to: request) {}
        }
    }
}
