import Foundation
import os

nonisolated enum DeviceHubError: Error, Equatable {
    case unsupported(Capability)
    case connectionNotFound
}

/// Orchestrates providers: refreshes every connection in parallel into the cache, and routes commands.
/// Providers are cached so sessions (Hue TLS, Tapo KLAP) are reused between commands.
actor DeviceHub {
    private let connections: any ConnectionRepository
    private let devices: any DeviceRepository
    private let factory: any DeviceProviderFactory
    private var providers: [Connection.ID: any DeviceProvider] = [:]

    init(connections: any ConnectionRepository, devices: any DeviceRepository, factory: any DeviceProviderFactory) {
        self.connections = connections
        self.devices = devices
        self.factory = factory
    }

    /// Returns the connections that failed; their devices stay cached and are marked unreachable.
    func refreshAll() async throws -> [Connection] {
        let all = try await connections.all()
        Log.hub.info("Refreshing \(all.count) connections")
        var failed: [Connection] = []
        await withTaskGroup(of: Connection?.self) { group in
            for connection in all {
                group.addTask { await self.refresh(connection) ? nil : connection }
            }
            for await connection in group {
                if let connection { failed.append(connection) }
            }
        }
        return failed.sorted { $0.name < $1.name }
    }

    @discardableResult
    func refresh(_ connection: Connection) async -> Bool {
        let started = ContinuousClock.now
        do {
            let fetched = try await provider(for: connection).fetchDevices()
            try await devices.replaceDevices(fetched, forConnection: connection.id)
            Log.hub.info("Refreshed \(connection.kind.rawValue, privacy: .public) '\(connection.name, privacy: .public)' at \(connection.host, privacy: .public): \(fetched.count) devices in \(started.elapsedMilliseconds) ms")
            return true
        } catch {
            Log.hub.error("Refresh failed for \(connection.kind.rawValue, privacy: .public) '\(connection.name, privacy: .public)' at \(connection.host, privacy: .public) after \(started.elapsedMilliseconds) ms: \(String(describing: error), privacy: .public)")
            providers[connection.id] = nil
            try? await devices.markUnreachable(connectionID: connection.id)
            return false
        }
    }

    /// Re-reads the connection a device belongs to, so its state (or a sensor's reading) is current.
    func refresh(connectionOf device: Device) async {
        guard let connection = try? await connections.connection(id: device.connectionID) else { return }
        await refresh(connection)
    }

    func send(_ command: DeviceCommand, to device: Device) async throws {
        guard device.capabilities.contains(command.requiredCapability) else {
            throw DeviceHubError.unsupported(command.requiredCapability)
        }
        guard let connection = try await connections.connection(id: device.connectionID) else {
            throw DeviceHubError.connectionNotFound
        }
        let started = ContinuousClock.now
        do {
            try await provider(for: connection).send(command, to: device)
        } catch {
            Log.hub.error("\(String(describing: command), privacy: .public) → '\(device.name, privacy: .public)' (\(connection.kind.rawValue, privacy: .public)) failed after \(started.elapsedMilliseconds) ms: \(String(describing: error), privacy: .public)")
            throw error
        }
        Log.hub.info("\(String(describing: command), privacy: .public) → '\(device.name, privacy: .public)' (\(connection.kind.rawValue, privacy: .public)) in \(started.elapsedMilliseconds) ms")
        try await devices.updateState(command.applied(to: device.state), deviceID: device.id)
    }

    func forget(_ connectionID: Connection.ID) {
        providers[connectionID] = nil
    }

    private func provider(for connection: Connection) throws -> any DeviceProvider {
        if let cached = providers[connection.id] { return cached }
        let provider = try factory.makeProvider(for: connection)
        providers[connection.id] = provider
        return provider
    }
}
