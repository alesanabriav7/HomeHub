#if DEBUG
import Foundation

/// Debug-only: `APP_IMPORT_CONNECTIONS=<json path>` adds already-paired connections on launch,
/// so the simulator can show real devices without repeating link-button and on-screen pairing.
nonisolated enum DevImport {
    struct Entry: Decodable {
        let kind: ProviderKind
        let name: String
        let host: String
        let secret: ConnectionSecret?
    }

    static func run(path: String, environment: AppEnvironment) async {
        guard let data = FileManager.default.contents(atPath: path),
              let entries = try? JSONDecoder().decode([Entry].self, from: data),
              let existing = try? await environment.connections.all()
        else { return }
        for entry in entries where !existing.contains(where: { $0.kind == entry.kind && $0.host == entry.host }) {
            guard let connection = try? Connection.new(kind: entry.kind, name: entry.name, host: entry.host, now: .now) else { continue }
            try? environment.secrets.setSecret(entry.secret, for: connection.id)
            try? await environment.connections.save(connection)
            await environment.hub.refresh(connection)
        }
    }
}
#endif
