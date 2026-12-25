import CoreVideo
import Foundation
import GRDB
import Synchronization
import Testing
@testable import HomeHub

/// What keeps HomeHub cheap to leave running: no work repeated when nothing changed.
struct PollingTests {
    let database: AppDatabase
    let connections: GRDBConnectionRepository
    let devices: GRDBDeviceRepository

    init() async throws {
        database = try AppDatabase.inMemory()
        connections = GRDBConnectionRepository(database: database)
        devices = GRDBDeviceRepository(database: database)
        try await connections.save(Fixtures.hueBridge)
    }

    @Test func pollingReadsAConnectionOnlyWhenItsDue() async throws {
        let factory = SlowCountingFactory()
        let hub = DeviceHub(connections: connections, devices: devices, factory: factory)
        try await hub.refreshDue()
        try await hub.refreshDue()
        #expect(factory.fetches.withLock { $0 } == 1)
        // Pull to refresh always reads.
        _ = try await hub.refreshAll()
        #expect(factory.fetches.withLock { $0 } == 2)
    }

    @Test func pushedBluetoothAndSilentDevicesAreReadLessOften() {
        #expect(DeviceHub.pollInterval(for: .tapo, isStreaming: false, unanswered: 0) == .seconds(30))
        #expect(DeviceHub.pollInterval(for: .hue, isStreaming: true, unanswered: 0) == .seconds(300))
        #expect(DeviceHub.pollInterval(for: .hue, isStreaming: false, unanswered: 0) == .seconds(30))
        #expect(DeviceHub.pollInterval(for: .goveeBluetooth, isStreaming: false, unanswered: 0) == .seconds(120))
        #expect([1, 2, 3, 9].map { DeviceHub.pollInterval(for: .tapo, isStreaming: false, unanswered: $0) } == [.seconds(30), .seconds(60), .seconds(120), .seconds(120)])
    }

    @Test func readingTheSameStateDoesntWriteToTheDatabase() async throws {
        let writes = { [database] in try await database.reader.read { try Int.fetchOne($0, sql: "SELECT total_changes()") ?? 0 } }
        try await devices.replaceDevices(Fixtures.devices, forConnection: Fixtures.hueBridge.id)
        let before = try await writes()

        try await devices.replaceDevices(Fixtures.devices.reversed(), forConnection: Fixtures.hueBridge.id)
        #expect(try await writes() == before)

        var changed = Fixtures.devices
        changed[0].state.isOn.toggle()
        try await devices.replaceDevices(changed, forConnection: Fixtures.hueBridge.id)
        #expect(try await writes() > before)
        #expect(try await devices.all().first { $0.id == changed[0].id }?.state.isOn == changed[0].state.isOn)
    }
}

struct PictureChangeTests {
    /// A gray room with an optional bright square, in points of a 640×360 picture.
    private func frame(square: CGRect? = nil) throws -> VideoFrame {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &created)
        let buffer = try #require(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        memset(base, 90, CVPixelBufferGetDataSize(buffer))
        if let square {
            for y in Int(square.minY)..<Int(square.maxY) {
                memset(base + y * CVPixelBufferGetBytesPerRow(buffer) + Int(square.minX) * 4, 200, Int(square.width) * 4)
            }
        }
        return VideoFrame(pixelBuffer: buffer)
    }

    @Test func aStillPictureIsLookedAtOnceAndAMovingPetEveryTime() async throws {
        let changes = PictureChangeDetector(longestWait: .seconds(60))
        #expect(await changes.areasWorthLooking(in: try frame()) != nil)
        #expect(await changes.areasWorthLooking(in: try frame()) == nil)
        // The camera's clock ticking over in a corner isn't worth a look.
        #expect(await changes.areasWorthLooking(in: try frame(square: CGRect(x: 4, y: 4, width: 10, height: 14))) == nil)
        #expect(await changes.areasWorthLooking(in: try frame(square: CGRect(x: 300, y: 200, width: 50, height: 40))) != nil)
        #expect(await changes.areasWorthLooking(in: try frame(square: CGRect(x: 340, y: 200, width: 50, height: 40))) != nil)
    }

    @Test func aStillPictureIsLookedAtAgainAfterAWhile() async throws {
        let changes = PictureChangeDetector(longestWait: .zero)
        #expect(await changes.areasWorthLooking(in: try frame()) != nil)
        #expect(await changes.areasWorthLooking(in: try frame()) != nil)
    }
}
