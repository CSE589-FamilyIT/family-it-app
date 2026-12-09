import Foundation
import Network

/// One MCP tool Mamo exposes to `claude -p`.
nonisolated struct MCPTool: Sendable {
    let name: String
    let description: String
    /// JSON Schema, serialized.
    let inputSchema: String
}

nonisolated enum MCPContent: Sendable, Equatable {
    case text(String)
    case jpeg(Data)
}

nonisolated struct MCPToolResult: Sendable {
    var content: [MCPContent]
    var isError = false
    static func error(_ message: String) -> Self { .init(content: [.text(message)], isError: true) }
}

/// JSON-RPC side of the Model Context Protocol: initialize, tools/list, tools/call, ping.
/// Transport-free so tests can drive it with raw request bodies.
@MainActor final class MCPDispatcher {
    typealias Handler = @MainActor (_ name: String, _ arguments: [String: Any]) async -> MCPToolResult
    let tools: [MCPTool]
    private let handler: Handler

    init(tools: [MCPTool], handler: @escaping Handler) {
        self.tools = tools
        self.handler = handler
    }

    /// Returns the HTTP status and JSON body (nil for notifications, which get 202).
    func handle(_ body: Data) async -> (status: Int, body: Data?) {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let method = object["method"] as? String else {
            return (400, Self.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]]))
        }
        guard let id = object["id"], !(id is NSNull) else { return (202, nil) } // Notification.
        let params = object["params"] as? [String: Any] ?? [:]
        let result: [String: Any]
        switch method {
        case "initialize":
            result = ["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                      "capabilities": ["tools": [String: Any]()],
                      "serverInfo": ["name": "mamo", "version": "1.0"]]
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": tools.map { tool -> [String: Any] in
                ["name": tool.name, "description": tool.description,
                 "inputSchema": (try? JSONSerialization.jsonObject(with: Data(tool.inputSchema.utf8))) ?? ["type": "object"]]
            }]
        case "tools/call":
            guard let name = params["name"] as? String, tools.contains(where: { $0.name == name }) else {
                return (200, Self.encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unknown tool"]]))
            }
            let output = await handler(name, params["arguments"] as? [String: Any] ?? [:])
            result = ["isError": output.isError, "content": output.content.map { item -> [String: Any] in
                switch item {
                case .text(let text): ["type": "text", "text": text]
                case .jpeg(let data): ["type": "image", "data": data.base64EncodedString(), "mimeType": "image/jpeg"]
                }
            }]
        default:
            return (200, Self.encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]]))
        }
        return (200, Self.encode(["jsonrpc": "2.0", "id": id, "result": result]))
    }

    private static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
}

/// Minimal Streamable-HTTP MCP endpoint on 127.0.0.1, guarded by a random bearer token.
/// Lives only for one computer-use run. Requests are answered with plain JSON (no SSE).
nonisolated final class MCPHTTPServer: @unchecked Sendable {
    typealias Handle = @Sendable (Data) async -> (status: Int, body: Data?)
    let token = UUID().uuidString + UUID().uuidString
    private let handle: Handle
    private let queue = DispatchQueue(label: "mamo.mcp")
    private var listener: NWListener?

    init(handle: @escaping Handle) { self.handle = handle }

    /// Starts listening and returns the URL Claude Code should connect to.
    func start() async throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error): once.run { continuation.resume(throwing: error) }
                case .cancelled: once.run { continuation.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        return URL(string: "http://127.0.0.1:\(port)/mcp")!
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] chunk, _, complete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let chunk { buffer.append(chunk) }
            if buffer.count > 4 << 20 { self.respond(connection, status: 413, body: nil); return }
            switch HTTPRequest.parse(buffer) {
            case .incomplete:
                if complete || error != nil { connection.cancel() } else { self.receive(connection, buffer: buffer) }
            case .invalid:
                self.respond(connection, status: 400, body: nil)
            case .complete(let request):
                guard request.headers["authorization"] == "Bearer \(self.token)" else {
                    self.respond(connection, status: 401, body: nil); return
                }
                guard request.method == "POST" else {
                    // No server-initiated stream; DELETE ends a session we never kept.
                    self.respond(connection, status: request.method == "DELETE" ? 200 : 405, body: nil); return
                }
                let handle = self.handle
                Task {
                    let (status, body) = await handle(request.body)
                    self.respond(connection, status: status, body: body)
                }
            }
        }
    }

    private func respond(_ connection: NWConnection, status: Int, body: Data?) {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 405: "Method Not Allowed", 413: "Payload Too Large"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nConnection: close\r\nContent-Length: \(body?.count ?? 0)\r\n"
        if body != nil { head += "Content-Type: application/json\r\n" }
        head += "\r\n"
        var data = Data(head.utf8)
        if let body { data.append(body) }
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }
}

private nonisolated final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}

nonisolated struct HTTPRequest: Equatable, Sendable {
    let method: String
    let headers: [String: String]
    let body: Data

    enum ParseResult: Equatable { case incomplete, invalid, complete(HTTPRequest) }

    static func parse(_ data: Data) -> ParseResult {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > 64 << 10 ? .invalid : .incomplete }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .invalid }
        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ")
        guard requestLine.count == 3 else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { return .invalid } // Claude Code sends Content-Length.
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return .invalid }
        let bodyStart = end.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .incomplete }
        return .complete(.init(method: String(requestLine[0]), headers: headers, body: Data(data[bodyStart..<(bodyStart + length)])))
    }
}
