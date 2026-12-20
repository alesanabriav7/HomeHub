import Foundation

/// What the Mac hub answers to the iPhone over Tailscale. Network-free, so it can be tested directly.
///
/// - `GET /v1/status`: health check.
/// - `POST /v1/remote/connections/{id}/refresh`: reads the connection now and returns its devices.
/// - `POST /v1/remote/devices/{id}/commands`: sends one `DeviceCommand`.
nonisolated struct RemoteHubRouter: HTTPRequestHandling {
    let devices: any DeviceRepository
    let hub: DeviceHub
    let token: @Sendable () -> String?

    nonisolated struct DevicesResponse: Codable {
        let refreshed: Bool
        let devices: [Device]
    }

    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        guard let expected = token(), !expected.isEmpty,
              let presented = request.header("authorization"),
              LocalAPIRouter.constantTimeEqual(presented, "Bearer \(expected)")
        else {
            return .error(401, "Missing or wrong token.")
        }
        let path = request.pathSegments
        switch (request.method, path.count) {
        case ("GET", 2) where path == ["v1", "status"]:
            return .json(["name": "HomeHub", "api": 1])
        case ("POST", 5) where path[0...2] == ["v1", "remote", "connections"] && path[4] == "refresh":
            return await refresh(connectionID: path[3])
        case ("POST", 5) where path[0...2] == ["v1", "remote", "devices"] && path[4] == "commands":
            return await send(request.body, toDeviceID: path[3])
        default:
            return .error(404, "Not found.")
        }
    }

    private func refresh(connectionID: Connection.ID) async -> HTTPResponse {
        let refreshed = await hub.refresh(connectionID: connectionID)
        do {
            // The brand's own names: each device keeps the name its user chose, which syncs through iCloud.
            let found = try await devices.all().filter { $0.connectionID == connectionID }.map { device in
                var device = device
                device.name = device.reportedName ?? device.name
                device.reportedName = nil
                return device
            }
            return try Self.encoded(DevicesResponse(refreshed: refreshed, devices: found))
        } catch {
            return .error(500, "Couldn't read the devices.")
        }
    }

    private func send(_ body: Data, toDeviceID id: Device.ID) async -> HTTPResponse {
        guard let command = try? JSONDecoder().decode(DeviceCommand.self, from: body) else {
            return .error(400, "Send a DeviceCommand.")
        }
        guard let device = try? await devices.all().first(where: { $0.id == id }) else {
            return .error(404, "No such device.")
        }
        do {
            try await hub.send(command, to: device)
            return HTTPResponse(status: 204)
        } catch {
            return .error(502, "The device didn't respond.")
        }
    }

    private static func encoded(_ value: some Encodable) throws -> HTTPResponse {
        HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(value))
    }
}
