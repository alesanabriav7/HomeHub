import Foundation
import Network
import Synchronization

nonisolated protocol HTTPRequestHandling: Sendable {
    func handle(_ request: HTTPRequest) async -> HTTPResponse
}

extension LocalAPIRouter: HTTPRequestHandling {}

/// Serves the local API and MCP over HTTP on this Mac. One request per connection; every request needs the token.
actor LocalAPIServer {
    nonisolated static let defaultPort: UInt16 = 8723

    private let router: any HTTPRequestHandling
    private let queue = DispatchQueue(label: "homehub.local-api")
    private var listener: NWListener?

    init(router: any HTTPRequestHandling) {
        self.router = router
    }

    /// Only this Mac can connect unless `allowsNetwork` is on. With `address`, only connections to that address
    /// (such as this Mac's Tailscale address) are accepted.
    func start(port: UInt16 = defaultPort, allowsNetwork: Bool, address: String? = nil) async throws {
        stop()
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if !allowsNetwork { parameters.requiredInterfaceType = .loopback }
        let endpointPort = NWEndpoint.Port(rawValue: port) ?? 8723
        let listener: NWListener
        if let address {
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(address), port: endpointPort)
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: parameters, on: endpointPort)
        }
        let router = router
        let queue = queue
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Task { await Self.serve(connection, router: router) }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let resumed = OnceFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.claim() { continuation.resume() }
                case .failed(let error):
                    Log.hub.error("Local API listener failed: \(String(describing: error), privacy: .public)")
                    if resumed.claim() { continuation.resume(throwing: error) }
                case .cancelled:
                    if resumed.claim() { continuation.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
        Log.hub.info("Local API listening on \(address ?? "*", privacy: .public):\(port) (\(allowsNetwork ? "network" : "this Mac only", privacy: .public))")
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private static func serve(_ connection: NWConnection, router: any HTTPRequestHandling) async {
        let started = ContinuousClock.now
        let response: HTTPResponse
        let request: HTTPRequest? = await withDeadline(.seconds(10), fallback: nil) { try? await readRequest(connection) }
        if let request {
            response = await router.handle(request)
            Log.hub.info("Local API \(request.method, privacy: .public) /\(request.pathSegments.prefix(2).joined(separator: "/"), privacy: .public) → \(response.status) in \(started.elapsedMilliseconds) ms")
        } else {
            response = .error(400, "Couldn't read the request.")
        }
        connection.send(content: response.serialized, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func readRequest(_ connection: NWConnection) async throws -> HTTPRequest? {
        var buffer = Data()
        while true {
            let (chunk, isComplete) = try await receive(connection)
            buffer.append(chunk)
            switch HTTPRequest.parse(buffer) {
            case .complete(let request, _): return request
            case .invalid: throw APIInputError("Malformed request.")
            case .incomplete: if isComplete { throw APIInputError("Connection closed early.") }
            }
        }
    }

    private static func receive(_ connection: NWConnection) async throws -> (Data, Bool) {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: (data ?? Data(), isComplete)) }
            }
        }
    }
}

/// True exactly once, from any thread.
nonisolated final class OnceFlag: Sendable {
    private let done = Mutex(false)
    func claim() -> Bool {
        done.withLock { done in
            defer { done = true }
            return !done
        }
    }
}
