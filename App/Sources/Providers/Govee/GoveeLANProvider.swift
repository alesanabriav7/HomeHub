import Foundation
import Network
import os
import Synchronization

/// One Govee device with "LAN Control" enabled in the Govee app. Commands go to UDP 4003; status replies arrive on 4002.
/// Multicast scan (239.255.255.250:4001) needs Apple's multicast entitlement, so devices are added by IP.
nonisolated struct GoveeLANProvider: DeviceProvider {
    let connection: Connection
    let transport: GoveeLANTransport

    func fetchDevices() async throws -> [Device] {
        guard let reply = try await transport.request(GoveeMessage.statusRequest(), host: connection.host, timeout: .seconds(2)) else {
            throw GoveeLANError.noResponse
        }
        return [
            Device(
                connectionID: connection.id,
                nativeID: connection.host,
                name: connection.name,
                kind: .light,
                capabilities: [.power, .brightness, .color],
                state: try GoveeMessage.state(from: reply),
                info: DeviceInfo(model: GoveeModel.find(in: connection.name))
            ),
        ]
    }

    func send(_ command: DeviceCommand, to device: Device) async throws {
        try await transport.send(try GoveeMessage.encode(command), to: connection.host)
    }
}

nonisolated enum GoveeLANError: Error, Equatable {
    case noResponse
    case unexpectedMessage
}

nonisolated enum GoveeMessage {
    static func statusRequest() -> Data {
        envelope(cmd: "devStatus", data: [:])
    }

    static func encode(_ command: DeviceCommand) throws -> Data {
        switch command {
        case .setPower(let isOn):
            envelope(cmd: "turn", data: ["value": isOn ? 1 : 0])
        case .setBrightness(let value):
            envelope(cmd: "brightness", data: ["value": Int((min(max(value, 0), 1) * 99).rounded()) + 1])
        case .setColor(let color):
            envelope(cmd: "colorwc", data: [
                "color": ["r": byte(color.red), "g": byte(color.green), "b": byte(color.blue)],
                "colorTemInKelvin": 0,
            ])
        default:
            throw DeviceHubError.unsupported(command.requiredCapability)
        }
    }

    static func state(from data: Data) throws -> DeviceState {
        struct Reply: Decodable {
            struct Message: Decodable {
                struct Status: Decodable {
                    struct Color: Decodable { let r: Int; let g: Int; let b: Int }
                    let onOff: Int
                    let brightness: Int
                    let color: Color?
                }
                let cmd: String
                let data: Status
            }
            let msg: Message
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.msg.cmd == "devStatus" else {
            throw GoveeLANError.unexpectedMessage
        }
        let status = reply.msg.data
        return DeviceState(
            isOn: status.onOff == 1,
            brightness: Double(status.brightness) / 100,
            color: status.color.map { RGBColor(red: Double($0.r) / 255, green: Double($0.g) / 255, blue: Double($0.b) / 255) }
        )
    }

    private static func envelope(cmd: String, data: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["msg": ["cmd": cmd, "data": data]], options: .sortedKeys)) ?? Data()
    }

    private static func byte(_ component: Double) -> Int {
        Int((min(max(component, 0), 1) * 255).rounded())
    }
}

/// Shared by every Govee connection: only one socket can listen on UDP 4002.
actor GoveeLANTransport {
    private let queue = DispatchQueue(label: "govee.lan")
    private var listener: NWListener?
    private var pending: [String: CheckedContinuation<Data?, any Error>] = [:]
    private var sweepReplies: [String: Data]?

    func send(_ payload: Data, to host: String) async throws {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 4003, using: .udp)
        connection.start(queue: queue)
        let settled = Mutex(false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            @Sendable func settle(_ error: (any Error)?) {
                guard settled.withLock({ done in defer { done = true }; return !done }) else { return }
                connection.cancel()
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
            connection.send(content: payload, completion: .contentProcessed { error in settle(error) })
            // A UDP connection stuck before .ready never reports the send as processed.
            queue.asyncAfter(deadline: .now() + 1) { settle(GoveeLANError.noResponse) }
        }
    }

    /// Returns nil when the device doesn't answer within `timeout`.
    func request(_ payload: Data, host: String, timeout: Duration) async throws -> Data? {
        try startListenerIfNeeded()
        return try await withCheckedThrowingContinuation { continuation in
            pending.removeValue(forKey: host)?.resume(returning: nil)
            pending[host] = continuation
            Task {
                do {
                    try await self.send(payload, to: host)
                } catch {
                    self.complete(host: host, with: .failure(error))
                    return
                }
                try? await Task.sleep(for: timeout)
                if self.pending[host] != nil { Log.goveeLAN.error("No reply from \(host, privacy: .public) within \(String(describing: timeout), privacy: .public)") }
                self.complete(host: host, with: .success(nil))
            }
        }
    }

    /// Sends a status request to every host and returns the replies that arrive within `timeout`, keyed by host.
    func sweep(_ hosts: [String], timeout: Duration) async throws -> [String: Data] {
        try startListenerIfNeeded()
        sweepReplies = [:]
        defer { sweepReplies = nil }
        let request = GoveeMessage.statusRequest()
        let failures = await withTaskGroup(of: Bool.self) { group in
            for host in hosts { group.addTask { (try? await self.send(request, to: host)) == nil } }
            var failed = 0
            for await didFail in group where didFail { failed += 1 }
            return failed
        }
        if failures > 0 { Log.goveeLAN.debug("Sweep: \(failures) of \(hosts.count) sends didn't go out") }
        try? await Task.sleep(for: timeout)
        Log.goveeLAN.info("Sweep: \(self.sweepReplies?.count ?? 0) Govee replies from \(hosts.count) hosts")
        return sweepReplies ?? [:]
    }

    private func complete(host: String, with result: Result<Data?, any Error>) {
        if let continuation = pending.removeValue(forKey: host) {
            continuation.resume(with: result)
        } else if case .success(let data?) = result, (try? GoveeMessage.state(from: data)) != nil {
            sweepReplies?[host] = data
        }
    }

    private func startListenerIfNeeded() throws {
        guard listener == nil else { return }
        let listener: NWListener
        do {
            listener = try NWListener(using: .udp, on: 4002)
        } catch {
            Log.goveeLAN.error("Can't listen on UDP 4002 for Govee replies: \(String(describing: error), privacy: .public)")
            throw error
        }
        listener.stateUpdateHandler = { state in
            Log.goveeLAN.debug("Reply listener: \(String(describing: state), privacy: .public)")
        }
        let queue = queue
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: queue)
            Self.receive(on: connection, transport: self)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    nonisolated private static func receive(on connection: NWConnection, transport: GoveeLANTransport) {
        connection.receiveMessage { data, _, _, error in
            if let data, case .hostPort(let host, _) = connection.endpoint {
                let address = normalizedHost("\(host)")
                Task { await transport.complete(host: address, with: .success(data)) }
            }
            if error == nil { receive(on: connection, transport: transport) }
        }
    }

    nonisolated static func normalizedHost(_ raw: String) -> String {
        var host = raw.split(separator: "%").first.map(String.init) ?? raw
        if host.hasPrefix("::ffff:") { host.removeFirst("::ffff:".count) }
        return host
    }
}
