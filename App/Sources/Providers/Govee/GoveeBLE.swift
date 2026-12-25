import CoreBluetooth
import Foundation
import os

/// Govee's Bluetooth protocol: 20-byte frames (opcode, command, payload, zero padding, XOR checksum)
/// written to 2B11; queries (0xAA) are answered on the 2B10 notify characteristic with the same command byte.
nonisolated enum GoveeBLEPacket {
    static var service: CBUUID { CBUUID(string: "00010203-0405-0607-0809-0A0B0C0D1910") }
    static var writeCharacteristic: CBUUID { CBUUID(string: "00010203-0405-0607-0809-0A0B0C0D2B11") }
    static var notifyCharacteristic: CBUUID { CBUUID(string: "00010203-0405-0607-0809-0A0B0C0D2B10") }

    static let power: UInt8 = 0x01
    static let brightness: UInt8 = 0x04
    static let mode: UInt8 = 0x05

    static func frame(_ bytes: [UInt8]) -> Data {
        var frame = Array(bytes.prefix(19)) + Array(repeating: 0, count: max(0, 19 - bytes.count))
        frame.append(frame.reduce(0, ^))
        return Data(frame)
    }

    static func query(_ command: UInt8) -> Data { frame([0xAA, command]) }

    /// RGBIC models (segmented strips and floor lamps) take 0–100 brightness and a per-segment color frame.
    static func encode(_ command: DeviceCommand, model: String?) throws -> Data {
        switch command {
        case .setPower(let isOn):
            return frame([0x33, power, isOn ? 0x01 : 0x00])
        case .setBrightness(let level):
            let clamped = min(max(level, 0), 1)
            let value = isLegacy(model) ? UInt8((clamped * 255).rounded()) : UInt8((clamped * 100).rounded())
            return frame([0x33, brightness, max(value, 1)])
        case .setColor(let color):
            let rgb = [color.red, color.green, color.blue].map { UInt8((min(max($0, 0), 1) * 255).rounded()) }
            return isLegacy(model)
                ? frame([0x33, mode, 0x02] + rgb)
                : frame([0x33, mode, 0x15, 0x01] + rgb + [0, 0, 0, 0, 0, 0xFF, 0xFF])
        default:
            throw DeviceHubError.unsupported(command.requiredCapability)
        }
    }

    static func isOn(_ reply: Data) -> Bool? {
        isReply(reply, to: power) ? reply[reply.startIndex + 2] == 0x01 : nil
    }

    static func brightness(_ reply: Data, model: String?) -> Double? {
        guard isReply(reply, to: brightness) else { return nil }
        let raw = Double(reply[reply.startIndex + 2])
        return min(raw / (isLegacy(model) ? 255 : 100), 1)
    }

    static func isReply(_ data: Data, to command: UInt8) -> Bool {
        data.count == 20 && data[data.startIndex] == 0xAA && data[data.startIndex + 1] == command
    }

    /// "Govee_H6076_1A2B" → "H6076".
    static func model(fromName name: String) -> String? {
        let parts = name.split(separator: "_")
        return parts.count >= 2 ? String(parts[1]) : nil
    }

    /// Older single-color-zone bulbs and strips use the 0–255 scale and the simple color frame.
    private static let legacyModels: Set<String> = ["H6001", "H6002", "H6003", "H6008", "H6102", "H6107", "H6113", "H6127", "H6159", "H6160", "H6163", "H6125", "H6138", "H613B", "H613D"]

    private static func isLegacy(_ model: String?) -> Bool {
        model.map(legacyModels.contains) ?? false
    }
}

nonisolated struct GoveeBLEAdvert: Sendable, Hashable {
    let id: UUID
    let name: String
    let rssi: Int
}

nonisolated enum GoveeBLEError: Error, Equatable {
    case bluetoothUnavailable
    case notFound
    case connectFailed
    case noReply
}

/// Owns the one CBCentralManager. Every CoreBluetooth call and every piece of state lives on `queue`.
/// Connections stay open briefly between commands, then close so the Govee app can still connect.
nonisolated final class GoveeBLECentral: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    private struct Link {
        var peripheral: CBPeripheral
        var write: CBCharacteristic?
        var connectWaiters: [UUID: (Bool) -> Void] = [:]
        var replyWaiters: [UInt8: [UUID: CheckedContinuation<Data?, Never>]] = [:]
        var idle: DispatchWorkItem?
    }

    private let queue = DispatchQueue(label: "homehub.govee-ble")
    private var central: CBCentralManager?
    private var readyWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var adverts: [UUID: GoveeBLEAdvert] = [:]
    private var links: [UUID: Link] = [:]
    private let idleDisconnect: TimeInterval

    init(idleDisconnect: TimeInterval = 20) {
        self.idleDisconnect = idleDisconnect
        super.init()
    }

    /// Created on first use (on `queue`), so the Bluetooth permission prompt appears only when Bluetooth is needed.
    private var manager: CBCentralManager {
        if let central { return central }
        let created = CBCentralManager(delegate: self, queue: queue, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        central = created
        return created
    }

    // MARK: Public API

    func scan(for duration: Duration) async -> [GoveeBLEAdvert] {
        guard await ready() else { return [] }
        queue.sync {
            adverts = [:]
            manager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
        try? await Task.sleep(for: duration)
        let found = queue.sync {
            manager.stopScan()
            return Array(adverts.values)
        }
        Log.goveeBluetooth.info("Scan: \(found.map { "\($0.name) \($0.rssi) dBm" }.joined(separator: ", "), privacy: .public)")
        return found
    }

    /// The model is read from the name Govee advertises ("Govee_H6076_1A2B").
    func model(of id: UUID) -> String? {
        queue.sync {
            let name = adverts[id]?.name ?? links[id]?.peripheral.name ?? manager.retrievePeripherals(withIdentifiers: [id]).first?.name
            return name.flatMap(GoveeBLEPacket.model(fromName:))
        }
    }

    func send(_ frame: Data, to id: UUID) async throws {
        try await connect(id)
        queue.sync { write(frame, to: id) }
    }

    func query(_ command: UInt8, from id: UUID, timeout: Duration = .seconds(2)) async throws -> Data {
        try await connect(id)
        let token = UUID()
        let reply: Data? = await withCheckedContinuation { continuation in
            queue.async { [self] in
                links[id]?.replyWaiters[command, default: [:]][token] = continuation
                write(GoveeBLEPacket.query(command), to: id)
                queue.asyncAfter(deadline: .now() + timeout.seconds) { [self] in
                    guard let waiter = links[id]?.replyWaiters[command]?.removeValue(forKey: token) else { return }
                    Log.goveeBluetooth.error("No reply to query 0x\(String(command, radix: 16), privacy: .public) from \(id.uuidString, privacy: .public)")
                    waiter.resume(returning: nil)
                }
            }
        }
        guard let reply else { throw GoveeBLEError.noReply }
        return reply
    }

    /// Lets go of a light that was only read, instead of holding the radio in case a command follows.
    func releaseSoon(_ id: UUID) {
        queue.async { [self] in
            if links[id]?.write != nil { touch(id, idleAfter: 2) }
        }
    }

    func disconnectAll() {
        queue.sync {
            for link in links.values { central?.cancelPeripheralConnection(link.peripheral) }
            links = [:]
        }
    }

    // MARK: Connection

    private func ready() async -> Bool {
        let token = UUID()
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                switch manager.state {
                case .poweredOn: continuation.resume(returning: true)
                case .unknown, .resetting:
                    readyWaiters[token] = continuation
                    queue.asyncAfter(deadline: .now() + 3) { [self] in
                        readyWaiters.removeValue(forKey: token)?.resume(returning: false)
                    }
                default: continuation.resume(returning: false)
                }
            }
        }
    }

    private func connect(_ id: UUID, timeout: TimeInterval = 8) async throws {
        guard await ready() else { throw GoveeBLEError.bluetoothUnavailable }
        let token = UUID()
        let outcome: Result<Void, GoveeBLEError> = await withCheckedContinuation { continuation in
            queue.async { [self] in
                if links[id]?.write != nil {
                    touch(id)
                    continuation.resume(returning: .success(()))
                    return
                }
                guard let peripheral = links[id]?.peripheral ?? manager.retrievePeripherals(withIdentifiers: [id]).first else {
                    Log.goveeBluetooth.error("Unknown peripheral \(id.uuidString, privacy: .public): scan again on this device")
                    continuation.resume(returning: .failure(.notFound))
                    return
                }
                if links[id] == nil {
                    Log.goveeBluetooth.info("Connecting to \(peripheral.name ?? id.uuidString, privacy: .public)")
                    peripheral.delegate = self
                    links[id] = Link(peripheral: peripheral)
                    manager.connect(peripheral)
                }
                links[id]?.connectWaiters[token] = { connected in
                    continuation.resume(returning: connected ? .success(()) : .failure(.connectFailed))
                }
                queue.asyncAfter(deadline: .now() + timeout) { [self] in
                    guard let waiter = links[id]?.connectWaiters.removeValue(forKey: token) else { return }
                    Log.goveeBluetooth.error("Connect to \(id.uuidString, privacy: .public) timed out after \(Int(timeout)) s (out of range, or another app holds the light)")
                    waiter(false)
                    if links[id]?.write == nil, let peripheral = links.removeValue(forKey: id)?.peripheral {
                        manager.cancelPeripheralConnection(peripheral)
                    }
                }
            }
        }
        try outcome.get()
    }

    private func write(_ frame: Data, to id: UUID) {
        guard let link = links[id], let characteristic = link.write else {
            Log.goveeBluetooth.error("Write to \(id.uuidString, privacy: .public) dropped: not connected")
            return
        }
        Log.goveeBluetooth.debug("→ \(link.peripheral.name ?? "?", privacy: .public) \(Self.hex(frame), privacy: .public)")
        link.peripheral.writeValue(frame, for: characteristic, type: .withoutResponse)
        touch(id)
    }

    private func touch(_ id: UUID, idleAfter delay: TimeInterval? = nil) {
        links[id]?.idle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let link = links.removeValue(forKey: id) else { return }
            manager.cancelPeripheralConnection(link.peripheral)
        }
        links[id]?.idle = work
        queue.asyncAfter(deadline: .now() + (delay ?? idleDisconnect), execute: work)
    }

    private func finishConnecting(_ id: UUID, success: Bool) {
        guard let waiters = links[id]?.connectWaiters else { return }
        links[id]?.connectWaiters = [:]
        if !success { links[id] = nil }
        for waiter in waiters.values { waiter(success) }
        if success { touch(id) }
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Log.goveeBluetooth.info("Bluetooth state \(central.state.rawValue) (5 = on, 3 = unauthorized, 4 = off), authorization \(CBManager.authorization.rawValue)")
        guard central.state != .unknown, central.state != .resetting else { return }
        let waiters = readyWaiters
        readyWaiters = [:]
        for waiter in waiters.values { waiter.resume(returning: central.state == .poweredOn) }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        guard name.hasPrefix("Govee_") || name.hasPrefix("ihoment_") else { return }
        adverts[peripheral.identifier] = GoveeBLEAdvert(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([GoveeBLEPacket.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        Log.goveeBluetooth.error("Failed to connect \(peripheral.name ?? "?", privacy: .public): \(String(describing: error), privacy: .public)")
        finishConnecting(peripheral.identifier, success: false)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        let id = peripheral.identifier
        Log.goveeBluetooth.info("Disconnected \(peripheral.name ?? "?", privacy: .public)\(error.map { ": \($0)" } ?? "", privacy: .public)")
        finishConnecting(id, success: false)
        if let waiters = links.removeValue(forKey: id)?.replyWaiters {
            for waiter in waiters.values.flatMap(\.values) { waiter.resume(returning: nil) }
        }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == GoveeBLEPacket.service }) else {
            finishConnecting(peripheral.identifier, success: false)
            return
        }
        peripheral.discoverCharacteristics([GoveeBLEPacket.writeCharacteristic, GoveeBLEPacket.notifyCharacteristic], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        let characteristics = service.characteristics ?? []
        if let notify = characteristics.first(where: { $0.uuid == GoveeBLEPacket.notifyCharacteristic }) {
            peripheral.setNotifyValue(true, for: notify)
        }
        guard let write = characteristics.first(where: { $0.uuid == GoveeBLEPacket.writeCharacteristic }) else {
            finishConnecting(peripheral.identifier, success: false)
            return
        }
        links[peripheral.identifier]?.write = write
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        Log.goveeBluetooth.info("Ready: \(peripheral.name ?? "?", privacy: .public)")
        finishConnecting(peripheral.identifier, success: links[peripheral.identifier]?.write != nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard let value = characteristic.value, value.count == 20, value.first == 0xAA else { return }
        let command = value[value.startIndex + 1]
        Log.goveeBluetooth.debug("← \(peripheral.name ?? "?", privacy: .public) \(Self.hex(value), privacy: .public)")
        guard let waiters = links[peripheral.identifier]?.replyWaiters.removeValue(forKey: command) else { return }
        for waiter in waiters.values { waiter.resume(returning: value) }
    }
}

extension GoveeBLECentral {
    nonisolated static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
}

private extension Duration {
    nonisolated var seconds: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
