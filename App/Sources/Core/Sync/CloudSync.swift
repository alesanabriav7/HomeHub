import CloudKit
import Foundation

nonisolated enum CloudSyncStatus: Equatable, Sendable {
    case off
    case noAccount
    case syncing
    case upToDate(Date)
    case failed(String)
}

/// Keeps the home's setup (connections, device names, scenes, routines, camera activity) the same on every device signed in
/// to the person's iCloud, through their private CloudKit database. Payloads are end-to-end encrypted.
actor CloudSync: CKSyncEngineDelegate {
    static let zoneID = CKRecordZone.ID(zoneName: "Home")
    private static let payloadKey = "payload"

    private let store: SyncStore
    private let containerIdentifier: String
    /// Reads a connection that arrived from iCloud, so its devices show up.
    private let refresh: @Sendable (Connection.ID) async -> Void
    private let continuation: AsyncStream<CloudSyncStatus>.Continuation
    nonisolated let statuses: AsyncStream<CloudSyncStatus>
    private var engine: CKSyncEngine?
    private var watcher: Task<Void, Never>?

    init(
        store: SyncStore,
        containerIdentifier: String,
        refresh: @escaping @Sendable (Connection.ID) async -> Void
    ) {
        self.store = store
        self.containerIdentifier = containerIdentifier
        self.refresh = refresh
        (statuses, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    private func report(_ status: CloudSyncStatus) {
        continuation.yield(status)
    }

    func start() async {
        guard engine == nil else { return }
        let container = CKContainer(identifier: containerIdentifier)
        if (try? await container.accountStatus()) != .available {
            report(.noAccount)
        }
        let saved = try? await store.engineState().map { try JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        let engine = CKSyncEngine(CKSyncEngine.Configuration(database: container.privateCloudDatabase, stateSerialization: saved, delegate: self))
        self.engine = engine
        if saved == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        }
        Log.sync.info("iCloud sync started")
        watcher = Task { await self.watchLocalChanges() }
    }

    func stop() async {
        watcher?.cancel()
        watcher = nil
        await engine?.cancelOperations()
        engine = nil
        report(.off)
        Log.sync.info("iCloud sync stopped")
    }

    /// Asks iCloud for changes now, e.g. when the app comes to the foreground.
    func fetchNow() async {
        guard let engine else { return }
        do {
            try await engine.fetchChanges()
        } catch let error as CKError where error.code == .notAuthenticated {
            report(.noAccount)
        } catch {
            Log.sync.error("Fetching from iCloud failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func watchLocalChanges() async {
        do {
            for try await changes in store.observeChanges() {
                if !changes.namesReady.isEmpty { try? await store.applyPendingNames() }
                enqueue(changes)
            }
        } catch is CancellationError {
        } catch {
            Log.sync.error("Watching for changes to sync stopped: \(String(describing: error), privacy: .public)")
        }
    }

    private func enqueue(_ changes: SyncChanges) {
        guard let engine, !(changes.saves.isEmpty && changes.deletes.isEmpty) else { return }
        let saves = changes.saves.map { CKSyncEngine.PendingRecordZoneChange.saveRecord(Self.recordID($0)) }
        let deletes = changes.deletes.map { CKSyncEngine.PendingRecordZoneChange.deleteRecord(Self.recordID($0)) }
        // A save replaces a waiting delete of the same record, and the other way round.
        engine.state.remove(pendingRecordZoneChanges: changes.saves.map { .deleteRecord(Self.recordID($0)) })
        engine.state.remove(pendingRecordZoneChanges: changes.deletes.map { .saveRecord(Self.recordID($0)) })
        let waiting = Set(engine.state.pendingRecordZoneChanges)
        engine.state.add(pendingRecordZoneChanges: (saves + deletes).filter { !waiting.contains($0) })
    }

    // MARK: CKSyncEngineDelegate

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            if let data = try? JSONEncoder().encode(update.stateSerialization) {
                try? await store.saveEngineState(data)
            }
        case .accountChange(let change):
            switch change.changeType {
            case .signIn:
                try? await store.forgetCloud()
                report(.syncing)
            case .signOut, .switchAccounts:
                try? await store.forgetCloud()
                report(.noAccount)
            @unknown default:
                break
            }
        case .fetchedDatabaseChanges(let changes):
            if changes.deletions.contains(where: { $0.zoneID == Self.zoneID }) {
                // The person deleted HomeHub's iCloud data: start over from what this device has.
                Log.sync.info("iCloud data was deleted; uploading this device's home again")
                try? await store.forgetCloud()
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            }
        case .fetchedRecordZoneChanges(let changes):
            await apply(changes)
        case .sentRecordZoneChanges(let sent):
            await handle(sent, engine: syncEngine)
        case .willFetchChanges, .willSendChanges:
            report(.syncing)
        case .didFetchChanges, .didSendChanges:
            report(.upToDate(.now))
        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        let names = Set(pending.compactMap { change -> String? in
            if case .saveRecord(let id) = change { id.recordName } else { nil }
        })
        let outgoing = (try? await store.outgoing(names)) ?? [:]
        // Saves of things deleted meanwhile are dropped; the deletion follows on its own.
        let gone = pending.filter { change in
            if case .saveRecord(let id) = change { outgoing[id.recordName] == nil } else { false }
        }
        syncEngine.state.remove(pendingRecordZoneChanges: gone)
        var records: [CKRecord.ID: CKRecord] = [:]
        for (name, entry) in outgoing {
            records[Self.recordID(name)] = Self.record(for: entry.item, systemFields: entry.systemFields)
        }
        let ready = records
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending.filter { !gone.contains($0) }) { ready[$0] }
    }

    // MARK: Applying

    private func apply(_ changes: CKSyncEngine.Event.FetchedRecordZoneChanges) async {
        var refreshed: [Connection.ID] = []
        for modification in changes.modifications {
            let record = modification.record
            guard record.recordID.zoneID == Self.zoneID, let payload = record.encryptedValues[Self.payloadKey] as? Data else { continue }
            do {
                if let id = try await store.applyRemote(recordName: record.recordID.recordName, payload: payload, systemFields: record.systemFieldsData) {
                    refreshed.append(id)
                }
            } catch {
                Log.sync.error("Couldn't apply \(record.recordType, privacy: .public) from iCloud: \(String(describing: error), privacy: .public)")
            }
        }
        for deletion in changes.deletions where deletion.recordID.zoneID == Self.zoneID {
            try? await store.applyRemoteDeletion(recordName: deletion.recordID.recordName)
        }
        if !changes.modifications.isEmpty || !changes.deletions.isEmpty {
            Log.sync.info("From iCloud: \(changes.modifications.count) changed, \(changes.deletions.count) deleted")
        }
        for id in refreshed { await refresh(id) }
    }

    private func handle(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, engine: CKSyncEngine) async {
        if !sent.savedRecords.isEmpty || !sent.deletedRecordIDs.isEmpty || !sent.failedRecordSaves.isEmpty {
            Log.sync.info("To iCloud: \(sent.savedRecords.count) saved, \(sent.deletedRecordIDs.count) deleted, \(sent.failedRecordSaves.count) failed")
        }
        for record in sent.savedRecords {
            let payload = record.encryptedValues[Self.payloadKey] as? Data ?? Data()
            try? await store.didSave(recordName: record.recordID.recordName, payload: payload, systemFields: record.systemFieldsData)
        }
        for id in sent.deletedRecordIDs {
            try? await store.didDelete(recordName: id.recordName)
        }
        for (id, error) in sent.failedRecordDeletes where error.code == .unknownItem {
            try? await store.didDelete(recordName: id.recordName)
        }
        for failure in sent.failedRecordSaves {
            let id = failure.record.recordID
            switch failure.error.code {
            case .serverRecordChanged:
                // Edited on another device too: take iCloud's version tag and save again, so the latest edit wins.
                try? await store.setSystemFields(failure.error.serverRecord?.systemFieldsData, recordName: id.recordName)
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            case .zoneNotFound:
                engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
                try? await store.setSystemFields(nil, recordName: id.recordName)
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            case .unknownItem:
                try? await store.setSystemFields(nil, recordName: id.recordName)
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .requestRateLimited, .notAuthenticated, .accountTemporarilyUnavailable:
                break // The engine tries again on its own.
            default:
                Log.sync.error("iCloud didn't save \(id.recordName, privacy: .private): \(failure.error.code.rawValue, privacy: .public)")
                report(.failed(failure.error.localizedDescription))
            }
        }
    }

    // MARK: Records

    static func recordID(_ recordName: String) -> CKRecord.ID {
        CKRecord.ID(recordName: recordName, zoneID: zoneID)
    }

    static func record(for item: SyncedItem, systemFields: Data?) -> CKRecord {
        let record = systemFields.flatMap(CKRecord.init(systemFieldsData:))
            ?? CKRecord(recordType: item.type.rawValue, recordID: recordID(item.recordName))
        record.encryptedValues[payloadKey] = item.payload
        return record
    }
}

extension CKRecord {
    nonisolated var systemFieldsData: Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    nonisolated convenience init?(systemFieldsData data: Data) {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        self.init(coder: coder)
        coder.finishDecoding()
    }
}
