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
    private let hostFinder: (any HostFinding)?
    private let retryDelay: Duration
    private var providers: [Connection.ID: (host: String, provider: any DeviceProvider)] = [:]
    private var lastRelocation: [Connection.ID: ContinuousClock.Instant] = [:]
    private var pendingRefreshes: Set<Connection.ID> = []
    private var refreshesInFlight: [Connection.ID: Task<Bool, Never>] = [:]
    /// Counts commands per connection, so a read that overlapped one doesn't save the state from before it.
    private var commandsSent: [Connection.ID: Int] = [:]
    /// When each connection was last read, to pace the next one.
    private var lastRead: [Connection.ID: ContinuousClock.Instant] = [:]
    /// How many reads in a row a device left unanswered. A missing key isn't one: it may arrive from iCloud any moment.
    private var unanswered: [Connection.ID: Int] = [:]
    /// Connections pushing their changes right now.
    private var streaming: Set<Connection.ID> = []

    /// A device whose address stopped answering is looked for again at most this often.
    static let relocationInterval: Duration = .seconds(600)

    init(
        connections: any ConnectionRepository,
        devices: any DeviceRepository,
        factory: any DeviceProviderFactory,
        hostFinder: (any HostFinding)? = nil,
        retryDelay: Duration = .seconds(1)
    ) {
        self.connections = connections
        self.devices = devices
        self.factory = factory
        self.hostFinder = hostFinder
        self.retryDelay = retryDelay
    }

    /// Returns the connections that failed; their devices stay cached and are marked unreachable.
    func refreshAll() async throws -> [Connection] {
        try await refresh(connections.all())
    }

    /// Re-reads only the connections whose turn it is (`pollInterval`), so polling costs the radios as little as it can.
    func refreshDue() async throws {
        let due = try await connections.all().filter { connection in
            guard let last = lastRead[connection.id] else { return true }
            let interval = Self.pollInterval(for: connection.kind, isStreaming: streaming.contains(connection.id), unanswered: unanswered[connection.id, default: 0])
            // A little early counts: a read that took a moment would otherwise wait for a whole extra round.
            return ContinuousClock.now - last >= interval - .seconds(5)
        }
        guard !due.isEmpty else { return }
        _ = await refresh(due)
    }

    /// How old a reading may get. Pushed changes only need a backstop, connecting over Bluetooth takes seconds of radio
    /// each time, and a device that keeps silent is tried less often.
    static func pollInterval(for kind: ProviderKind, isStreaming: Bool, unanswered: Int) -> Duration {
        if unanswered > 0 { return .seconds(max(kind == .goveeBluetooth ? 120 : 30, 30 << min(unanswered - 1, 2))) }
        if isStreaming { return .seconds(300) }
        return kind == .goveeBluetooth ? .seconds(120) : .seconds(30)
    }

    private func refresh(_ all: [Connection]) async -> [Connection] {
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

    /// Polling, Hue's stream, routines and iCloud can all ask at once; they share one read per connection,
    /// so a device never sees two sessions racing (Tapo's handshake doesn't survive that).
    /// The read runs to the end even if the caller goes away, so a half-done refresh never reads as a failure.
    @discardableResult
    func refresh(_ connection: Connection) async -> Bool {
        if let running = refreshesInFlight[connection.id] { return await running.value }
        let running = Task { await self.performRefresh(connection) }
        refreshesInFlight[connection.id] = running
        let refreshed = await running.value
        refreshesInFlight[connection.id] = nil
        lastRead[connection.id] = .now
        if refreshed { unanswered[connection.id] = nil }
        return refreshed
    }

    private func performRefresh(_ connection: Connection) async -> Bool {
        let started = ContinuousClock.now
        let commandsBefore = commandsSent[connection.id, default: 0]
        do {
            let fetched = try await fetchWithRetry(connection)
            guard commandsSent[connection.id, default: 0] == commandsBefore else {
                Log.hub.info("Skipped a read of '\(connection.name, privacy: .public)' that overlapped a command; the next one picks it up")
                return true
            }
            try await devices.replaceDevices(fetched, forConnection: connection.id)
            Log.hub.info("Refreshed \(connection.kind.rawValue, privacy: .public) '\(connection.name, privacy: .public)' at \(connection.host, privacy: .public): \(fetched.count) devices in \(started.elapsedMilliseconds) ms")
            return true
        } catch {
            // A cancelled read says nothing about the device, so its last state stays.
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return false }
            let issue = DeviceIssue(error)
            Log.hub.error("Refresh failed for \(connection.kind.rawValue, privacy: .public) '\(connection.name, privacy: .public)' at \(connection.host, privacy: .public) after \(started.elapsedMilliseconds) ms (\(issue.rawValue, privacy: .public)): \(String(describing: error), privacy: .public)")
            discardProvider(for: connection.id)
            if issue == .noResponse, await relocate(connection) { return true }
            unanswered[connection.id] = issue == .noResponse ? unanswered[connection.id, default: 0] + 1 : nil
            try? await devices.markUnreachable(connectionID: connection.id, issue: issue)
            return false
        }
    }

    /// One more try after a short pause: a light on power-saving Wi-Fi often drops only the first request.
    private func fetchWithRetry(_ connection: Connection) async throws -> [Device] {
        do {
            return try await provider(for: connection).fetchDevices()
        } catch where DeviceIssue(error) == .noResponse && !(error is CancellationError) {
            discardProvider(for: connection.id)
            try await Task.sleep(for: retryDelay)
            return try await provider(for: connection).fetchDevices()
        }
    }

    /// Looks for the device at another address, in case the router gave it a new one.
    /// It's the same device only if it answers with HomeHub's key or login and with devices already known here.
    private func relocate(_ connection: Connection) async -> Bool {
        guard let hostFinder else { return false }
        if let last = lastRelocation[connection.id], ContinuousClock.now - last < Self.relocationInterval { return false }
        lastRelocation[connection.id] = .now
        let known = Set(((try? await devices.all()) ?? []).filter { $0.connectionID == connection.id }.map(\.nativeID))
        guard !known.isEmpty else { return false }
        let started = ContinuousClock.now
        let candidates = await hostFinder.hosts(answeringAs: connection.kind)
        guard !candidates.isEmpty else { return false }
        // Another connection's address is a candidate too: two devices can swap addresses. The known devices
        // decide whether it's this one, and the other connection finds its own device the same way.
        for host in candidates where host != connection.host {
            var moved = connection
            moved.host = host
            guard let provider = try? factory.makeProvider(for: moved) else { return false }
            guard let fetched = try? await provider.fetchDevices(), !known.isDisjoint(with: fetched.map(\.nativeID)) else {
                provider.close()
                continue
            }
            do {
                try await connections.save(moved)
                try await devices.replaceDevices(fetched, forConnection: moved.id)
            } catch {
                provider.close()
                return false
            }
            discardProvider(for: moved.id)
            providers[moved.id] = (host, provider)
            Log.hub.info("\(connection.kind.rawValue, privacy: .public) '\(connection.name, privacy: .public)' moved from \(connection.host, privacy: .public) to \(host, privacy: .public); found in \(started.elapsedMilliseconds) ms")
            return true
        }
        Log.hub.info("\(connection.kind.rawValue, privacy: .public) '\(connection.name, privacy: .public)' isn't at another address either (\(started.elapsedMilliseconds) ms)")
        return false
    }

    /// Listens to every connection that pushes its changes, reopening dropped streams, until cancelled.
    func streamChanges() async {
        let all = (try? await connections.all()) ?? []
        await withDiscardingTaskGroup { group in
            for connection in all {
                group.addTask { await self.stream(connection.id) }
            }
        }
    }

    private func stream(_ id: Connection.ID) async {
        var failures = 0
        while !Task.isCancelled {
            guard let connection = try? await connections.connection(id: id) else { return }
            do {
                defer { streaming.remove(id) }
                guard let provider = try provider(for: connection) as? any ChangeStreaming else { return }
                try await provider.streamChanges { [weak self] in
                    Task { await self?.streamChanged(id) }
                }
                failures = 0
            } catch {
                if Task.isCancelled { return }
                failures += 1
                Log.hub.error("Change stream for '\(connection.name, privacy: .public)' dropped (\(failures)): \(String(describing: error), privacy: .public)")
            }
            try? await Task.sleep(for: .seconds(min(60, 1 << min(failures, 6))))
        }
    }

    private func streamChanged(_ id: Connection.ID) async {
        streaming.insert(id)
        await refreshSoon(id)
    }

    /// Coalesces a burst of pushed changes (a dimmer being dragged) into one refresh.
    private func refreshSoon(_ id: Connection.ID) async {
        guard pendingRefreshes.insert(id).inserted else { return }
        try? await Task.sleep(for: .milliseconds(250))
        pendingRefreshes.remove(id)
        guard let connection = try? await connections.connection(id: id) else { return }
        await refresh(connection)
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
        commandsSent[connection.id, default: 0] += 1
        do {
            try await provider(for: connection).send(command, to: device)
        } catch {
            Log.hub.error("\(String(describing: command), privacy: .public) → '\(device.name, privacy: .public)' (\(connection.kind.rawValue, privacy: .public)) failed after \(started.elapsedMilliseconds) ms: \(String(describing: error), privacy: .public)")
            throw error
        }
        Log.hub.info("\(String(describing: command), privacy: .public) → '\(device.name, privacy: .public)' (\(connection.kind.rawValue, privacy: .public)) in \(started.elapsedMilliseconds) ms")
        try await devices.updateState(command.applied(to: device.state), deviceID: device.id)
    }

    /// Where to play a camera's live video.
    func liveStream(of device: Device) async throws -> CameraStream {
        try await camera(of: device).liveStream()
    }

    /// A lighter stream, for Home's tiles and for recognizing what the camera sees.
    func analysisStream(of device: Device) async throws -> CameraStream {
        try await camera(of: device).analysisStream()
    }

    /// The camera's motion, from a subscription of its own; ends or throws when the camera stops answering.
    func motionEvents(of device: Device) async throws -> AsyncThrowingStream<Bool, any Error> {
        try await camera(of: device).motionEvents()
    }

    private func camera(of device: Device) async throws -> any CameraProviding {
        guard let connection = try await connections.connection(id: device.connectionID) else { throw DeviceHubError.connectionNotFound }
        guard let camera = try provider(for: connection) as? any CameraProviding else { throw DeviceHubError.unsupported(.video) }
        return camera
    }

    func forget(_ connectionID: Connection.ID) {
        discardProvider(for: connectionID)
        lastRead[connectionID] = nil
        unanswered[connectionID] = nil
    }

    /// Drops every cached provider, so the next command or read makes new ones (after the route to the home changed).
    func forgetAll() {
        for id in Array(providers.keys) { discardProvider(for: id) }
    }

    /// Re-reads one connection; false if it's unknown or didn't answer.
    @discardableResult
    func refresh(connectionID: Connection.ID) async -> Bool {
        guard let connection = try? await connections.connection(id: connectionID) else { return false }
        return await refresh(connection)
    }

    /// A cached provider is reused only while the connection's address is the same (it can change by sync or relocation).
    private func provider(for connection: Connection) throws -> any DeviceProvider {
        if let cached = providers[connection.id], cached.host == connection.host { return cached.provider }
        discardProvider(for: connection.id)
        let provider = try factory.makeProvider(for: connection)
        providers[connection.id] = (connection.host, provider)
        return provider
    }

    private func discardProvider(for connectionID: Connection.ID) {
        providers.removeValue(forKey: connectionID)?.provider.close()
    }
}
