import AppIntents
import CoreSpotlight

/// Keeps Spotlight and Siri's phrase list in step with your devices and scenes.
nonisolated enum SpotlightIndexer {
    static func run(control: HomeControl, devices: any DeviceRepository, scenes: any SceneRepository) async {
        async let devicesIndexed: Void = keepIndexed(devices.observeAll()) { _ in
            try await control.allDevices().filter(DeviceEntity.controls).map(DeviceEntity.init)
        } shown: {
            "\($0.name)|\($0.kind)|\($0.isOn)|\($0.isReachable)|\($0.brightnessPercent ?? -1)"
        }
        async let sensorsIndexed: Void = keepIndexed(devices.observeAll()) { _ in
            try await control.allDevices().filter(SensorEntity.reads).map(SensorEntity.init)
        } shown: {
            "\($0.name)|\($0.isReachable)|\($0.climate?.formatted ?? "")"
        }
        async let scenesIndexed: Void = keepIndexed(scenes.observeAll()) { _ in
            try await control.allScenes().map(SceneEntity.init)
        } shown: {
            "\($0.name)|\($0.symbol)"
        }
        _ = await (devicesIndexed, sensorsIndexed, scenesIndexed)
    }

    private static func keepIndexed<Element: Sendable, Entity: IndexedEntity>(
        _ changes: any AsyncSequence<Element, any Error>,
        entities: @escaping @Sendable (Element) async throws -> [Entity],
        shown: @escaping @Sendable (Entity) -> String
    ) async where Entity.ID: Sendable {
        /// What Spotlight shows for each entity, so a change in one device doesn't index them all again.
        var last: [Entity.ID: String]?
        do {
            for try await change in changes {
                let current = try await entities(change)
                let now = Dictionary(current.map { ($0.id, shown($0)) }) { first, _ in first }
                let index = CSSearchableIndex.default()
                if let last {
                    let removed = Set(last.keys).subtracting(now.keys)
                    if !removed.isEmpty { try await index.deleteAppEntities(identifiedBy: Array(removed), ofType: Entity.self) }
                } else {
                    try await index.deleteAppEntities(ofType: Entity.self)
                }
                let changed = current.filter { last?[$0.id] != now[$0.id] }
                if !changed.isEmpty { try await index.indexAppEntities(changed) }
                if last.map({ Set($0.keys) }) != Set(now.keys) { HomeHubShortcuts.updateAppShortcutParameters() }
                last = now
            }
        } catch is CancellationError {
        } catch {
            Log.home.error("Spotlight indexing stopped: \(String(describing: error), privacy: .public)")
        }
    }
}
