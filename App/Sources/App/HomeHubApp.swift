import AppIntents
import SwiftUI

@main
struct HomeHubApp: App {
    private let environment: Result<AppEnvironment, any Error>
    @State private var routineHost = RoutineHost()
    @State private var cloudSync: CloudSyncController?
    @Environment(\.scenePhase) private var scenePhase
    #if targetEnvironment(macCatalyst)
    @State private var integrations: IntegrationsController?
    @State private var remoteHub: RemoteHubHost?
    #else
    @State private var remoteAccess: RemoteAccessModel?
    #endif

    init() {
        let usePreviewData = ProcessInfo.processInfo.environment["APP_USE_PREVIEW_DATA"] == "1"
        environment = Result { usePreviewData ? try .preview() : try .live() }
        if case .success(let environment) = environment {
            let control = environment.control
            AppDependencyManager.shared.add(dependency: control)
            _cloudSync = State(initialValue: CloudSyncController(sync: environment.cloudSync))
            #if targetEnvironment(macCatalyst)
            _integrations = State(initialValue: IntegrationsController(control: control, secrets: environment.secrets))
            _remoteHub = State(initialValue: RemoteHubHost(devices: environment.devices, hub: environment.hub, secrets: environment.secrets))
            #else
            _remoteAccess = State(initialValue: environment.remoteAccess.map { RemoteAccessModel(monitor: $0, hub: environment.hub) })
            #endif
        }
    }

    var body: some Scene {
        WindowGroup {
            switch environment {
            case .success(let environment):
                HomeView(environment: environment)
                    .environment(routineHost)
                    .hubAppearance()
                    .modifier(OnScreenTracking())
                    .task { await SpotlightIndexer.run(control: environment.control, devices: environment.devices, scenes: environment.scenes) }
                    // On every device: notifies when a watched pet or person is seen, here or through iCloud.
                    .task { await environment.sightingNotifier.run() }
                    .environment(cloudSync)
                    .task {
                        // Pushes from iCloud tell this device when another one changed something.
                        if cloudSync?.isAvailable == true { UIApplication.shared.registerForRemoteNotifications() }
                        await cloudSync?.run()
                    }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active { Task { await cloudSync?.fetchNow() } }
                    }
                    #if targetEnvironment(macCatalyst)
                    .environment(integrations)
                    .task { await integrations?.applyAPISettings() }
                    .environment(remoteHub)
                    .task { await remoteHub?.run() }
                    // This Mac is the hub: it runs routines, watches the cameras and stays awake for them.
                    .task { await environment.routineRunner.run() }
                    .task { await routineHost.run(routines: environment.routines, devices: environment.devices) }
                    #else
                    .environment(remoteAccess)
                    // Checked while in the foreground: on launch, on return, on network changes and every 30 seconds.
                    .task(id: scenePhase == .active) {
                        if scenePhase == .active { await remoteAccess?.run() }
                    }
                    #endif
                    #if DEBUG
                    .task {
                        if let path = ProcessInfo.processInfo.environment["APP_IMPORT_CONNECTIONS"] {
                            await DevImport.run(path: path, environment: environment)
                        }
                    }
                    #endif
            case .failure:
                ContentUnavailableView(
                    "Can't Open Your Home",
                    systemImage: "externaldrive.badge.exclamationmark",
                    description: Text("Restart the app. If this keeps happening, reinstall it.")
                )
            }
        }
    }
}
