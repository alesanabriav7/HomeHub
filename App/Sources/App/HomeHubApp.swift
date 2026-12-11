import AppIntents
import SwiftUI

@main
struct HomeHubApp: App {
    private let environment: Result<AppEnvironment, any Error>
    @State private var routineHost = RoutineHost()
    #if targetEnvironment(macCatalyst)
    @State private var integrations: IntegrationsController?
    #endif

    init() {
        let usePreviewData = ProcessInfo.processInfo.environment["APP_USE_PREVIEW_DATA"] == "1"
        environment = Result { usePreviewData ? try .preview() : try .live() }
        if case .success(let environment) = environment {
            let control = environment.control
            AppDependencyManager.shared.add(dependency: control)
            #if targetEnvironment(macCatalyst)
            _integrations = State(initialValue: IntegrationsController(control: control, secrets: environment.secrets))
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
                    .task { await SpotlightIndexer.run(control: environment.control, devices: environment.devices, scenes: environment.scenes) }
                    #if targetEnvironment(macCatalyst)
                    .environment(integrations)
                    .task { await integrations?.applyAPISettings() }
                    // This Mac is the hub: it runs routines and stays awake while any is enabled.
                    .task { await environment.routineRunner.run() }
                    .task {
                        do {
                            for try await routines in environment.routines.observeAll() {
                                routineHost.keepAwake(routines.contains(where: \.isEnabled))
                            }
                        } catch {
                            Log.routines.error("Watching routines failed: \(String(describing: error), privacy: .public)")
                        }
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
