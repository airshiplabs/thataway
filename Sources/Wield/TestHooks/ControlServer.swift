#if WIELD_TEST_HOOKS
import Foundation

struct ControlError: LocalizedError {
    let errorDescription: String?

    init(_ description: String) {
        errorDescription = description
    }
}

enum ControlServer {
    typealias Handler = @MainActor @Sendable (Data) async -> Data

    static func start(socketPath: String, handler: @escaping Handler) throws {
        unlink(socketPath)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw ControlError("socket: \(lastError)") }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard socketPath.utf8.count < capacity else {
            throw ControlError("socket path is longer than \(capacity - 1) bytes: \(socketPath)")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: socketPath.utf8) }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { throw ControlError("bind \(socketPath): \(lastError)") }
        guard listen(listener, 8) == 0 else { throw ControlError("listen: \(lastError)") }

        Thread.detachNewThread {
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { continue }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                let request = readLine(from: client)
                Task {
                    write(await handler(request) + [0x0A], to: client)
                    close(client)
                }
            }
        }
    }

    private static var lastError: String {
        String(cString: strerror(errno))
    }

    private static func readLine(from client: Int32) -> Data {
        var line = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while !line.contains(0x0A) {
            let count = read(client, &chunk, chunk.count)
            guard count > 0 else { break }
            line.append(contentsOf: chunk[..<count])
        }
        return line
    }

    private static func write(_ data: Data, to client: Int32) {
        var sent = 0
        while sent < data.count {
            let count = data.withUnsafeBytes { Darwin.write(client, $0.baseAddress! + sent, data.count - sent) }
            guard count > 0 else { return }
            sent += count
        }
    }
}
#endif
