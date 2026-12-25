import Foundation

/// A Govee light reached over Bluetooth LE: no Wi-Fi, no "LAN Control", no cloud. `host` holds the peripheral identifier.
nonisolated struct GoveeBLEProvider: DeviceProvider {
    let connection: Connection
    let central: GoveeBLECentral

    func fetchDevices() async throws -> [Device] {
        let id = try peripheralID()
        let model = central.model(of: id)
        defer { central.releaseSoon(id) }
        let power = try await central.query(GoveeBLEPacket.power, from: id)
        let brightness = try? await central.query(GoveeBLEPacket.brightness, from: id)
        return [
            Device(
                connectionID: connection.id,
                nativeID: id.uuidString,
                name: connection.name,
                kind: .light,
                capabilities: [.power, .brightness, .color],
                state: DeviceState(
                    isOn: GoveeBLEPacket.isOn(power) ?? false,
                    brightness: brightness.flatMap { GoveeBLEPacket.brightness($0, model: model) }
                ),
                info: DeviceInfo(model: model ?? GoveeModel.find(in: connection.name))
            ),
        ]
    }

    func send(_ command: DeviceCommand, to device: Device) async throws {
        let id = try peripheralID()
        try await central.send(GoveeBLEPacket.encode(command, model: central.model(of: id)), to: id)
    }

    private func peripheralID() throws -> UUID {
        guard let id = UUID(uuidString: connection.host) else { throw GoveeBLEError.notFound }
        return id
    }
}

/// Govee lights advertising nearby. Weak signals are left out: they're usually the neighbors'.
nonisolated struct GoveeBLEScanner: LocalDeviceScanning {
    let central: GoveeBLECentral
    var minimumRSSI = -80

    func scan() async -> [DiscoveredDevice] {
        await central.scan(for: .seconds(4))
            .filter { $0.rssi >= minimumRSSI }
            .sorted { $0.rssi > $1.rssi }
            .map { DiscoveredDevice(kind: .goveeBluetooth, host: $0.id.uuidString, name: Self.displayName(for: $0.name)) }
    }

    /// "Govee_H6076_1A2B" → "Govee H6076 1A2B".
    static func displayName(for advertisedName: String) -> String {
        advertisedName.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "ihoment", with: "Govee")
    }
}
