import Foundation

public struct OpenAICompatibleConnection: Connection {
    public let baseURL: URL
    public let model: String
    public let apiKey: String?
    public let acceptsImages: Bool
    private let session: URLSession

    public init(
        baseURL: URL,
        model: String,
        apiKey: String?,
        acceptsImages: Bool,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.acceptsImages = acceptsImages
        self.session = session
    }

    public static func requestBody(
        for request: ChatRequest,
        model: String,
        acceptsImages: Bool
    ) throws -> Data {
        let imagePNG = acceptsImages ? request.context?.picture?.png : nil
        let system = PromptComposer.systemPrompt(
            for: request.context,
            image: imagePNG == nil ? .none : .attached
        )
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        // The picture goes on the last user message: in a loop turn it is the look note, and the
        // picture is the screenshot taken after the steps that note reports.
        let lastUserIndex = request.messages.lastIndex { $0.role == .user }
        for (index, message) in request.messages.enumerated() {
            if let imagePNG, index == lastUserIndex {
                let dataURL = "data:image/png;base64," + imagePNG.base64EncodedString()
                messages.append([
                    "role": message.role.rawValue,
                    "content": [
                        ["type": "text", "text": message.text],
                        ["type": "image_url", "image_url": ["url": dataURL]],
                    ],
                ])
            } else {
                messages.append(["role": message.role.rawValue, "content": message.text])
            }
        }
        let body: [String: Any] = ["model": model, "stream": true, "messages": messages]
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    public func reply(to request: ChatRequest) -> AsyncThrowingStream<ReplyEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var urlRequest = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
                    urlRequest.httpMethod = "POST"
                    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let apiKey, !apiKey.isEmpty {
                        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                    }
                    urlRequest.httpBody = try Self.requestBody(
                        for: request,
                        model: model,
                        acceptsImages: acceptsImages
                    )

                    let (bytes, response) = try await session.bytes(for: urlRequest)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        throw ConnectionError.http(status: status, body: try await Self.errorBody(bytes))
                    }
                    lines: for try await line in bytes.lines {
                        switch try SSEParser.event(fromLine: line) {
                        case let .delta(text): continuation.yield(.text(text))
                        case .done: break lines
                        case nil: continue
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func errorBody(_ bytes: URLSession.AsyncBytes) async throws -> String {
        var collected: [String] = []
        var length = 0
        for try await line in bytes.lines {
            collected.append(line)
            length += line.count
            if length > 2000 { break }
        }
        return collected.joined(separator: "\n")
    }
}
