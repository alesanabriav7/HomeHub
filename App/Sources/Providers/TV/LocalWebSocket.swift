import Foundation
import Synchronization

nonisolated enum LocalWebSocketError: Error, Equatable {
    case timedOut
    case closed
}

/// JSON-over-WebSocket to a device on the LAN. TVs use self-signed certificates, so trust is pinned to the device's host.
/// Callers register what reply they expect before sending, so a fast reply can't be missed.
actor LocalWebSocket {
    private struct Waiter {
        let match: @Sendable (Data) -> Bool
        let continuation: CheckedContinuation<Data, any Error>
    }

    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private let opening = OpenSignal()
    private var waiters: [UUID: Waiter] = [:]
    private var buffered: [Data] = []
    private var isClosed = false

    init(url: URL) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        session = URLSession(configuration: configuration, delegate: LocalBridgeTrustDelegate(host: url.host() ?? ""), delegateQueue: nil)
        task = session.webSocketTask(with: url)
        task.delegate = opening
        task.resume()
        Task { await self.receiveLoop() }
    }

    var isOpen: Bool { !isClosed }

    /// Waits for the handshake first: some TVs (LG webOS) drop a message sent before the socket is open.
    func send(_ text: String) async throws {
        guard !isClosed, await opening.wait() else { throw LocalWebSocketError.closed }
        try await task.send(.string(text))
    }

    /// Sends `text` (if any), then returns the first message for which `match` is true.
    func exchange(
        _ text: String?,
        timeout: Duration,
        match: @escaping @Sendable (Data) -> Bool
    ) async throws -> Data {
        if let index = buffered.firstIndex(where: match) { return buffered.remove(at: index) }
        guard !isClosed else { throw LocalWebSocketError.closed }
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            waiters[id] = Waiter(match: match, continuation: continuation)
            Task {
                if let text {
                    do { try await self.send(text) } catch { self.fail(id, error) }
                }
                try? await Task.sleep(for: timeout)
                self.fail(id, LocalWebSocketError.timedOut)
            }
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
        finish(LocalWebSocketError.closed)
    }

    private func fail(_ id: UUID, _ error: any Error) {
        waiters.removeValue(forKey: id)?.continuation.resume(throwing: error)
    }

    private func deliver(_ data: Data) {
        guard let (id, waiter) = waiters.first(where: { $0.value.match(data) }) else {
            buffered.append(data)
            if buffered.count > 32 { buffered.removeFirst() }
            return
        }
        waiters[id] = nil
        waiter.continuation.resume(returning: data)
    }

    private func finish(_ error: any Error) {
        isClosed = true
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending { waiter.continuation.resume(throwing: error) }
    }

    private func receiveLoop() async {
        while !isClosed {
            do {
                switch try await task.receive() {
                case .string(let text): deliver(Data(text.utf8))
                case .data(let data): deliver(data)
                @unknown default: break
                }
            } catch {
                finish(error)
            }
        }
    }
}

/// Resolves once: true when the WebSocket handshake completes, false if the task closes or fails first.
nonisolated final class OpenSignal: NSObject, URLSessionWebSocketDelegate, Sendable {
    private let state = Mutex<(result: Bool?, waiters: [CheckedContinuation<Bool, Never>])>((nil, []))

    func wait() async -> Bool {
        await withCheckedContinuation { continuation in
            let ready: Bool? = state.withLock { state in
                if let result = state.result { return result }
                state.waiters.append(continuation)
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        resolve(true)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        resolve(false)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        resolve(false)
    }

    private func resolve(_ value: Bool) {
        let waiters = state.withLock { state -> [CheckedContinuation<Bool, Never>] in
            guard state.result == nil else { return [] }
            state.result = value
            defer { state.waiters.removeAll() }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(returning: value) }
    }
}

/// Small helpers for the loosely typed JSON that TV protocols use.
nonisolated enum JSON {
    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func string(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
