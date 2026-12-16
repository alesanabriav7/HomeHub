import AppIntents
import CoreSpotlight

/// Keeps Spotlight and Siri's phrase list in step with your devices and scenes.
nonisolated enum SpotlightIndexer {
    static func run(control: HomeControl, devices: any DeviceRepository, scenes: any SceneRepository) async {
        async let devicesIndexed: Void = keepIndexed(devices.observeAll()) { _ in
            try await control.allDevices().filter(DeviceEntity.controls).map(DeviceEntity.init)
        }
        async let sensorsIndexed: Void = keepIndexed(devices.observeAll()) { _ in
            try await control.allDevices().filter(SensorEntity.reads).map(SensorEntity.init)
        }
        async let scenesIndexed: Void = keepIndexed(scenes.observeAll()) { _ in
            try await control.allScenes().map(SceneEntity.init)
        }
        _ = await (devicesIndexed, sensorsIndexed, scenesIndexed)
    }

    private static func keepIndexed<Element: Sendable, Entity: IndexedEntity>(
        _ changes: any AsyncSequence<Element, any Error>,
        entities: @escaping @Sendable (Element) async throws -> [Entity]
    ) async {
        var lastIDs: [Entity.ID]?
        do {
            for try await change in changes {
                let current = try await entities(change)
                let ids = current.map(\.id)
                let index = CSSearchableIndex.default()
                if let lastIDs {
                    let removed = Set(lastIDs).subtracting(ids)
                    if !removed.isEmpty { try await index.deleteAppEntities(identifiedBy: Array(removed), ofType: Entity.self) }
                } else {
                    try await index.deleteAppEntities(ofType: Entity.self)
                }
                try await index.indexAppEntities(current)
                if lastIDs.map(Set.init) != Set(ids) { HomeHubShortcuts.updateAppShortcutParameters() }
                lastIDs = ids
            }
        } catch is CancellationError {
        } catch {
            Log.home.error("Spotlight indexing stopped: \(String(describing: error), privacy: .public)")
        }
    }
}
