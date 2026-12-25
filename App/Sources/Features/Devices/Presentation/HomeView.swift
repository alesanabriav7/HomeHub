import SwiftUI

struct HomeView: View {
    @AppStorage(HubAppearanceKey.sectionOrder) private var sectionOrder = SectionOrder()
    let environment: AppEnvironment
    @State private var viewModel: HomeViewModel
    @State private var addFlow: AddFlow?
    @AppStorage("didOfferSetup") private var didOfferSetup = false
    @State private var connectionToRemove: Connection?
    @State private var path: [Device.ID] = []
    @State private var showsRoutines = false
    @State private var showsSettings = false
    @State private var sceneEditor: SceneDraft?
    @State private var deviceToRename: Device?
    @State private var newName = ""
    @State private var tapoHubs: [Connection] = []
    @State private var sensorHub: Connection?

    private func startRenaming(_ device: Device) {
        newName = device.name
        deviceToRename = device
    }

    private struct SceneDraft: Identifiable {
        let scene: CustomScene
        let isNew: Bool
        var id: String { scene.id }
    }
    @Environment(RoutineHost.self) private var routineHost
    #if !targetEnvironment(macCatalyst)
    @Environment(RemoteAccessModel.self) private var remoteAccess: RemoteAccessModel?
    #endif
    @Environment(\.isOnScreen) private var isOnScreen

    private struct StreamKey: Equatable {
        let isOnScreen: Bool
        let connections: [Connection.ID]
    }

    private enum AddFlow: String, Identifiable {
        case guided, manual
        var id: Self { self }
    }

    init(environment: AppEnvironment) {
        self.environment = environment
        _viewModel = State(initialValue: HomeViewModel(
            connections: environment.connections,
            devices: environment.devices,
            secrets: environment.secrets,
            hub: environment.hub,
            scenes: environment.scenes
        ))
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    #if !targetEnvironment(macCatalyst)
                    if let remoteAccess, !viewModel.isEmpty {
                        RemoteAccessBanner(model: remoteAccess)
                    }
                    #endif
                    if !viewModel.allDevices.isEmpty {
                        HomeSummary(devices: viewModel.allDevices)
                        ScenesRow(
                            devices: viewModel.allDevices,
                            custom: viewModel.customScenes,
                            running: viewModel.runningScene,
                            runningCustom: viewModel.runningCustomScene,
                            run: { scene in Task { await viewModel.run(scene) } },
                            runCustom: { scene in Task { await viewModel.run(scene) } },
                            create: { sceneEditor = SceneDraft(scene: .new(), isNew: true) },
                            edit: { sceneEditor = SceneDraft(scene: $0, isNew: false) },
                            customize: { scene in
                                sceneEditor = SceneDraft(scene: viewModel.customizable(scene, named: String(localized: "My \(String(localized: scene.titleResource))")), isNew: true)
                            },
                            delete: { scene in Task { await viewModel.delete(scene) } }
                        )
                    }
                    ForEach(sectionOrder.kinds, id: \.self) { kind in
                        deviceSection(kind)
                    }
                    .animation(.snappy(duration: 0.35), value: sectionOrder)
                    .sensoryFeedback(.impact(weight: .medium), trigger: sectionOrder)
                    let waiting = viewModel.groups.filter(\.devices.isEmpty).map(\.connection)
                    if !waiting.isEmpty {
                        WaitingSection(connections: waiting, hubs: tapoHubs, account: account(of:), addSensor: { sensorHub = $0 }) { connectionToRemove = $0 }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .hubBackground()
            .overlay {
                if !viewModel.hasLoaded {
                    ProgressView()
                } else if viewModel.isEmpty {
                    ContentUnavailableView {
                        Label("No Devices", systemImage: "house")
                    } description: {
                        Text("HomeHub finds lights, plugs, and TVs on your Wi-Fi and walks you through adding them.")
                    } actions: {
                        Button("Add Devices") { addFlow = .guided }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Home")
            #if !targetEnvironment(macCatalyst)
            .onChange(of: remoteAccess?.status.problem, initial: true) { _, problem in
                viewModel.reachabilityProblem = problem
            }
            #endif
            .navigationDestination(for: Device.ID.self) { id in
                let device = viewModel.device(id: id)
                let connection = device.flatMap(connection(of:))
                DeviceDetailView(
                    device: device,
                    connection: connection,
                    account: connection.flatMap(account(of:)),
                    send: { command, device in await viewModel.send(command, to: device) },
                    liveStream: { try await viewModel.liveStream(of: $0) },
                    sightings: environment.sightings
                )
                .toolbar {
                    if let connection = device.flatMap(connection(of:)) {
                        Menu("Options", systemImage: "ellipsis") {
                            if let device {
                                Button("Rename…", systemImage: "pencil") { startRenaming(device) }
                            }
                            Button("Remove \(connection.name)…", systemImage: "trash", role: .destructive) {
                                connectionToRemove = connection
                            }
                        }
                    }
                }
            }
            .toolbar {
                #if targetEnvironment(macCatalyst)
                Button("Routines", systemImage: "clock") { showsRoutines = true }
                    .keyboardShortcut("t")
                #endif
                Button("Add Devices", systemImage: "plus") { addFlow = .guided }
                    .keyboardShortcut("n")
                Button("Settings", systemImage: "gearshape") { showsSettings = true }
                    .keyboardShortcut(",")
            }
            .sheet(item: $sceneEditor) { draft in
                SceneEditorView(
                    scene: draft.scene,
                    devices: viewModel.allDevices,
                    isNew: draft.isNew,
                    save: { scene in Task { await viewModel.save(scene) } },
                    delete: { scene in Task { await viewModel.delete(scene) } },
                    tryOut: { scene in Task { await viewModel.run(scene) } }
                )
                .hubAppearance()
            }
            .sheet(isPresented: $showsSettings) {
                SettingsView(host: routineHost)
                    .hubAppearance()
            }
            .sheet(isPresented: $showsRoutines) {
                RoutinesView(environment: environment, host: routineHost)
            }
            .background {
                // Keyboard-only: ⌘R on iPad and Mac; pull to refresh covers touch.
                Button("Refresh") { Task { await viewModel.refresh() } }
                    .keyboardShortcut("r")
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .refreshable { await viewModel.refresh() }
            .sheet(item: $addFlow) { flow in
                switch flow {
                case .guided: SetupView(environment: environment) { addFlow = .manual }
                case .manual: AddConnectionView(environment: environment)
                }
            }
            .onChange(of: viewModel.hasLoaded) {
                guard viewModel.hasLoaded, viewModel.isEmpty, !didOfferSetup else { return }
                didOfferSetup = true
                addFlow = .guided
            }
            .onChange(of: connectionToRemove) { _, removing in
                if removing == nil, let id = path.last, viewModel.device(id: id) == nil { path.removeLast() }
            }
            .confirmationDialog(
                "Remove \(connectionToRemove?.name ?? "")?",
                isPresented: Binding(get: { connectionToRemove != nil }, set: { if !$0 { connectionToRemove = nil } }),
                titleVisibility: .visible,
                presenting: connectionToRemove
            ) { connection in
                Button("Remove", role: .destructive) {
                    Task { await viewModel.removeConnection(connection) }
                }
            } message: { _ in
                Text("Its devices disappear from HomeHub. To add it again, you'll need to pair it again.")
            }
            .alert(
                "Something Went Wrong",
                isPresented: Binding(
                    get: { viewModel.errorMessage != nil },
                    set: { if !$0 { viewModel.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
        // On the stack, not its root, so it shows over a device's detail too, where Rename is in the Options menu.
        .alert(
            "Rename Device",
            isPresented: Binding(get: { deviceToRename != nil }, set: { if !$0 { deviceToRename = nil } }),
            presenting: deviceToRename
        ) { device in
            TextField("Name", text: $newName)
                .textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { await viewModel.rename(device, to: newName) } }
                .keyboardShortcut(.defaultAction)
        } message: { _ in
            Text("Leave it empty to use the name from the device.")
        }
        .task { await viewModel.observe() }
        .task { await viewModel.observeScenes() }
        // Coming back restarts it, so Home reads what went out of date meanwhile right away.
        .task(id: isOnScreen) {
            guard isOnScreen else { return }
            await viewModel.keepFresh()
        }
        // Restarts when a connection is added or removed, so its stream opens or closes.
        .task(id: StreamKey(isOnScreen: isOnScreen, connections: viewModel.groups.map(\.id))) {
            guard isOnScreen else { return }
            await viewModel.streamChanges()
        }
        .sheet(item: $sensorHub) { hub in
            NavigationStack {
                TapoSensorPairingView(connection: hub, environment: environment)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done", role: .confirm) { sensorHub = nil }
                        }
                    }
            }
        }
        .task(id: viewModel.groups.map(\.connection.id)) {
            tapoHubs = await TapoSensorPairingViewModel.hubs(connections: environment.connections, secrets: environment.secrets)
        }
        #if DEBUG
        .task {
            if let id = ProcessInfo.processInfo.environment["APP_OPEN_DEVICE"] { path = [id] }
            if ProcessInfo.processInfo.environment["APP_OPEN_SETTINGS"] != nil { showsSettings = true }
            if ProcessInfo.processInfo.environment["APP_NEW_SCENE"] != nil {
                let lights = Fixtures.devices.filter { $0.kind == .light }
                sceneEditor = SceneDraft(scene: .new(name: "Office", symbol: "desktopcomputer", tint: .blue, actions: lights.map {
                    SceneAction(deviceID: $0.id, turnOn: true, brightness: 0.9, color: $0.capabilities.contains(.color) ? HomeScene.coolWhite : nil)
                }), isNew: true)
            }
        }
        #endif
    }
}

private extension HomeView {
    @ViewBuilder
    private func deviceSection(_ kind: DeviceKind) -> some View {
        let devices = viewModel.allDevices.filter { $0.kind == kind }
        if !devices.isEmpty {
            let setAll: ((Bool) -> Void)? = kind == .plug || kind == .sensor || kind == .camera ? nil : { isOn in Task { await viewModel.setPower(isOn, for: devices) } }
            DeviceSection(
                kind: kind,
                title: kind.sectionTitle,
                move: { moved, target in sectionOrder.move(moved, to: target) },
                moveBy: { offset in
                    let visible = sectionOrder.kinds.filter { kind in viewModel.allDevices.contains { $0.kind == kind } }
                    guard let index = visible.firstIndex(of: kind), visible.indices.contains(index + offset) else { return }
                    sectionOrder.move(kind, to: visible[index + offset])
                },
                devices: devices,
                setAll: setAll,
                hubs: kind == .sensor ? tapoHubs : [],
                addSensor: { sensorHub = $0 },
                connection: connection(of:),
                previewStream: { try await viewModel.previewStream(of: $0) },
                toggle: { device in Task { await viewModel.send(.setPower(!device.isOnForDisplay), to: device) } },
                rename: { startRenaming($0) },
                remove: { connectionToRemove = $0 }
            )
        }
    }

    func account(of connection: Connection) -> String? {
        (try? environment.secrets.secret(for: connection.id))?.tapoAccountDescription
    }

    func connection(of device: Device) -> Connection? {
        viewModel.groups.first { $0.id == device.connectionID }?.connection
    }
}

/// Grouped by what things are, like Apple Home's categories; bridges stay an implementation detail.
private struct DeviceSection: View {
    let kind: DeviceKind
    let title: LocalizedStringKey
    let move: (DeviceKind, DeviceKind) -> Void
    let moveBy: (Int) -> Void
    let devices: [Device]
    let setAll: ((Bool) -> Void)?
    var hubs: [Connection] = []
    var addSensor: (Connection) -> Void = { _ in }
    let connection: (Device) -> Connection?
    let previewStream: (Device) async throws -> CameraStream
    let toggle: (Device) -> Void
    let rename: (Device) -> Void
    let remove: (Connection) -> Void

    @ScaledMetric(relativeTo: .subheadline) private var tileWidth: CGFloat = 160
    @AppStorage(HubAppearanceKey.tileSpans) private var tileSpans = TileSpans()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDropTarget = false

    private var anyOn: Bool { devices.contains { $0.isOnForDisplay && $0.canControl } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let setAll, devices.count > 1 {
                    Button(anyOn ? "Turn All Off" : "Turn All On") { setAll(!anyOn) }
                        .font(.subheadline.weight(.medium))
                        .disabled(!devices.contains(where: \.canControl))
                }
                AddSensorButton(hubs: hubs, addSensor: addSensor)
                    .font(.subheadline.weight(.medium))
            }
            // Drag a section by its title and drop it on another to reorder Home.
            .contentShape(.rect)
            .draggable(kind.rawValue) {
                Label(title, systemImage: kind.systemImage)
                    .font(.headline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: .capsule)
            }
            .accessibilityAction(named: Text("Move Up")) { moveBy(-1) }
            .accessibilityAction(named: Text("Move Down")) { moveBy(1) }
            TileGrid(minimumColumnWidth: min(tileWidth, 340)) {
                ForEach(devices) { device in
                    tile(for: device)
                        .tileSpan(tileSpans[device])
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                        .contextMenu {
                            // Touch and hold (or right-click) shows the sizes as a row of icons on top, like Apple Home.
                            Section("Size") {
                                Picker("Size", selection: $tileSpans[device]) {
                                    Label("Small", systemImage: "square").tag(TileSpan.small)
                                    Label("Wide", systemImage: "rectangle").tag(TileSpan.wide)
                                }
                                .pickerStyle(.palette)
                            }
                            if device.canControl && device.capabilities.contains(.power) {
                                Button(device.isOnForDisplay ? "Turn Off" : "Turn On", systemImage: "power") { toggle(device) }
                            }
                            Button("Rename…", systemImage: "pencil") { rename(device) }
                            if let connection = connection(device) {
                                Button("Remove \(connection.name)…", systemImage: "trash", role: .destructive) { remove(connection) }
                            }
                        }
                }
            }
            .animation(.snappy(duration: 0.35), value: tileSpans)
            .animation(.snappy(duration: 0.35), value: devices.map(\.id))
            .sensoryFeedback(.selection, trigger: devices.map { tileSpans[$0] })
        }
        .padding(8)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .background(.tint.opacity(0.06), in: .rect(cornerRadius: 28, style: .continuous))
                .opacity(isDropTarget ? 1 : 0)
        }
        .padding(-8)
        .animation(.snappy(duration: 0.2), value: isDropTarget)
        .dropDestination(for: String.self) { items, _ in
            guard let moved = items.first.flatMap(DeviceKind.init(rawValue:)), moved != kind else { return false }
            move(moved, kind)
            return true
        } isTargeted: { isDropTarget = $0 }
    }

    @ViewBuilder
    private func tile(for device: Device) -> some View {
        if device.kind == .camera {
            CameraTile(device: device, previewStream: previewStream)
        } else {
            DeviceTile(device: device) { toggle(device) }
        }
    }
}

/// What's happening right now, in one line, and a reminder that control stays on the home network:
/// only the setup syncs, end-to-end encrypted through the person's own iCloud.
private struct HomeSummary: View {
    let devices: [Device]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(summary)
                .font(.body)
                .foregroundStyle(.primary)
                .contentTransition(.numericText())
            Label("Private: runs on your Wi-Fi · No HomeHub cloud", systemImage: "lock.shield.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        var parts: [String] = []
        let lightsOn = devices.filter { $0.kind == .light && $0.state.isOn && $0.state.isReachable }.count
        let lights = devices.filter { $0.kind == .light }.count
        if lights > 0 {
            parts.append(lightsOn == 0 ? String(localized: "All lights off") : String(localized: "\(lightsOn) of \(lights) lights on"))
        }
        for tv in devices.filter({ $0.kind == .tv && $0.isOnForDisplay }) {
            parts.append(String(localized: "\(tv.name) on \(tv.status ?? "")"))
        }
        let silent = devices.filter { !$0.state.isReachable && $0.kind != .tv }.count
        if silent > 0 { parts.append(String(localized: "\(silent) not responding")) }
        return parts.formatted(.list(type: .and, width: .narrow))
    }
}

/// Scenes that span brands: one tap drives Hue, Govee, Tapo, and TVs together.
private struct ScenesRow: View {
    let devices: [Device]
    let custom: [CustomScene]
    let running: HomeScene?
    let runningCustom: CustomScene.ID?
    let run: (HomeScene) -> Void
    let runCustom: (CustomScene) -> Void
    let create: () -> Void
    let edit: (CustomScene) -> Void
    let customize: (HomeScene) -> Void
    let delete: (CustomScene) -> Void
    @State private var runs = 0
    @ScaledMetric(relativeTo: .subheadline) private var cardWidth: CGFloat = 128

    private var isBusy: Bool { running != nil || runningCustom != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Scenes")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(custom) { scene in
                        let affected = scene.plan(for: devices).count
                        Button {
                            runs += 1
                            runCustom(scene)
                        } label: {
                            SceneCard(title: Text(scene.name), symbol: scene.symbol, tint: scene.tint.color, isRunning: runningCustom == scene.id, affected: affected, width: cardWidth)
                        }
                        .buttonStyle(TilePressStyle())
                        .disabled(isBusy || affected == 0)
                        .contextMenu {
                            Button("Edit Scene…", systemImage: "pencil") { edit(scene) }
                            Button("Delete Scene", systemImage: "trash", role: .destructive) { delete(scene) }
                        }
                        .accessibilityHint(Text("Changes \(affected) devices"))
                        .accessibilityAction(named: Text("Edit Scene")) { edit(scene) }
                    }
                    ForEach(HomeScene.allCases) { scene in
                        let affected = scene.plan(for: devices).count
                        Button {
                            runs += 1
                            run(scene)
                        } label: {
                            SceneCard(title: Text(scene.title), symbol: scene.symbol, tint: scene.tint, isRunning: running == scene, affected: affected, width: cardWidth)
                        }
                        .buttonStyle(TilePressStyle())
                        .disabled(isBusy || affected == 0)
                        .contextMenu {
                            Button("Customize…", systemImage: "slider.horizontal.3") { customize(scene) }
                        }
                        .accessibilityHint(Text("Changes \(affected) devices"))
                    }
                    Button(action: create) {
                        VStack(alignment: .leading, spacing: 10) {
                            Image(systemName: "plus")
                                .font(.headline)
                                .foregroundStyle(.tint)
                                .frame(width: 36, height: 36)
                                .background(.tint.opacity(0.15), in: .circle)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("New Scene").font(.subheadline.weight(.semibold))
                                Text("Pick devices").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: cardWidth, alignment: .leading)
                        .padding(14)
                        .hubCard(recessed: true)
                    }
                    .buttonStyle(TilePressStyle())
                }
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .padding(.horizontal, -16)
            .sensoryFeedback(.success, trigger: runs)
        }
    }
}

private struct SceneCard: View {
    let title: Text
    let symbol: String
    let tint: Color
    let isRunning: Bool
    let affected: Int
    let width: CGFloat
    @ScaledMetric(relativeTo: .headline) private var iconSize: CGFloat = 36

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                Circle().fill(tint.gradient)
                if isRunning {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: symbol)
                        .font(.headline)
                        .foregroundStyle(.white)
                }
            }
            .frame(width: iconSize, height: iconSize)
            VStack(alignment: .leading, spacing: 1) {
                title
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                (affected == 0 ? Text("Already set") : Text("^[\(affected) device](inflect: true)"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: width, alignment: .leading)
        .padding(14)
        .hubCard()
    }
}

private extension HomeScene {
    var title: LocalizedStringKey {
        switch self {
        case .bright: "Bright"
        case .relax: "Relax"
        case .movieNight: "Movie Night"
        case .goodNight: "Good Night"
        }
    }

    var symbol: String {
        switch self {
        case .bright: "sun.max.fill"
        case .relax: "sofa.fill"
        case .movieNight: "popcorn.fill"
        case .goodNight: "moon.stars.fill"
        }
    }

    var tint: Color {
        switch self {
        case .bright: .yellow
        case .relax: .orange
        case .movieNight: .purple
        case .goodNight: .indigo
        }
    }
}

/// Connections that haven't reported any device yet (asleep TV, unplugged bridge).
private struct WaitingSection: View {
    let connections: [Connection]
    let hubs: [Connection]
    let account: (Connection) -> String?
    let addSensor: (Connection) -> Void
    let remove: (Connection) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Waiting for Devices")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(connections) { connection in
                HStack(spacing: 10) {
                    Image(systemName: connection.kind.systemImage)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .background(.fill.secondary, in: .circle)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(connection.name)
                            .font(.subheadline.weight(.semibold))
                        Text(account(connection).map { "\($0) · \(String(localized: "Pull down to refresh"))" } ?? String(localized: "Pull down to refresh"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if hubs.contains(connection) {
                        Button("Add Sensor", systemImage: "plus") { addSensor(connection) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    Menu {
                        Button("Remove \(connection.name)…", systemImage: "trash", role: .destructive) { remove(connection) }
                    } label: {
                        Label("Options for \(connection.name)", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .tint(.secondary)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 68)
                .hubCard(recessed: true)
            }
        }
    }
}

/// Adds a sensor to a Tapo hub; with several hubs, asks which one.
private struct AddSensorButton: View {
    let hubs: [Connection]
    let addSensor: (Connection) -> Void

    var body: some View {
        if hubs.count == 1, let hub = hubs.first {
            Button("Add Sensor", systemImage: "plus") { addSensor(hub) }
        } else if hubs.count > 1 {
            Menu("Add Sensor", systemImage: "plus") {
                ForEach(hubs) { hub in
                    Button(hub.name) { addSensor(hub) }
                }
            }
        }
    }
}

/// Apple Home-style accessory tile: the icon toggles power, the rest of the tile opens its controls.
private struct DeviceTile: View {
    let device: Device
    let toggle: () -> Void
    @State private var taps = 0
    /// What a tap asked for, shown at once; cleared when the device confirms it, or after a few seconds if it never does.
    @State private var pendingOn: Bool?
    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 44

    private var shownOn: Bool { pendingOn ?? device.isOnForDisplay }
    private var isOn: Bool { shownOn && device.state.isReachable }
    /// A lit tile glows in the device's color, brighter as the light gets brighter.
    private var glow: Double { isOn ? 0.35 + 0.65 * (device.state.brightness ?? 1) : 0 }

    var body: some View {
        ZStack(alignment: .leading) {
            NavigationLink(value: device.id) {
                HubCardFill(isRecessed: !isOn)
                    .overlay {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(RadialGradient(colors: [tint.opacity(0.3), tint.opacity(0)], center: .leading, startRadius: 0, endRadius: 240))
                            .opacity(glow)
                    }
            }
            .buttonStyle(TilePressStyle())
            .accessibilityLabel(Text("\(device.name), \(statusText)"))
            .accessibilityHint(Text("Shows controls"))

            HStack(spacing: 10) {
                Button {
                    taps += 1
                    let target = !shownOn
                    withAnimation(.snappy(duration: 0.3)) { pendingOn = target }
                    toggle()
                } label: {
                    Image(systemName: device.kind.systemImage)
                        .symbolVariant(isOn ? .fill : .none)
                        .font(.title3)
                        .foregroundStyle(isOn ? tint : Color.secondary)
                        .frame(width: iconSize, height: iconSize)
                        .background(Circle().fill(isOn ? AnyShapeStyle(tint.opacity(0.18)) : AnyShapeStyle(.fill.secondary)))
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: taps)
                }
                .buttonStyle(.plain)
                .disabled(!device.canControl || !device.capabilities.contains(.power))
                .accessibilityLabel(Text(shownOn ? "Turn Off \(device.name)" : "Turn On \(device.name)"))
                .sensoryFeedback(trigger: taps) { _, _ in .impact(weight: shownOn ? .medium : .light) }

                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isOn ? .primary : .secondary)
                        .lineLimit(2)
                    HStack(spacing: 3) {
                        if !device.state.isReachable && device.kind != .tv {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .imageScale(.small)
                                .transition(.scale.combined(with: .opacity))
                        }
                        Text(statusText)
                            .lineLimit(1)
                            .contentTransition(.numericText())
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
        }
        .frame(minHeight: 68)
        .animation(.smooth(duration: 0.35), value: device.state)
        .onChange(of: device.state.isOn) { pendingOn = nil }
        .task(id: pendingOn) {
            guard pendingOn != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            withAnimation(.snappy) { pendingOn = nil }
        }
    }

    private var tint: Color {
        device.state.color.map(Color.init) ?? device.kind.onTint
    }

    private var statusText: String {
        if let status = device.status { return status }
        if shownOn, let brightness = device.state.brightness {
            return brightness.formatted(.percent.precision(.fractionLength(0)))
        }
        return shownOn ? String(localized: "On") : String(localized: "Off")
    }
}

struct TilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

extension Device {
    /// A TV that doesn't answer is off (or asleep); a light that doesn't answer keeps its last known state.
    var isOnForDisplay: Bool {
        state.isOn && (state.isReachable || kind != .tv)
    }

    /// Secondary line for lists: why it can't be used, what a TV is showing, or a sensor's reading.
    var status: String? {
        if kind == .sensor, state.isReachable, let climate = state.climate {
            return climate.formatted
        }
        if kind == .tv {
            guard state.isReachable, state.isOn else { return String(localized: "Off") }
            let sources = (state.media?.inputs ?? []) + (state.media?.apps ?? [])
            return sources.first { $0.id == state.media?.currentSourceID }?.name ?? String(localized: "On")
        }
        return state.isReachable ? nil : state.issue?.status ?? String(localized: "No Response")
    }
}

extension DeviceIssue {
    /// Short, for a tile or a list row.
    var status: String {
        switch self {
        case .noResponse: String(localized: "No Response")
        case .missingCredentials: String(localized: "Waiting for Key")
        case .credentialsRejected: String(localized: "Sign-In Needed")
        }
    }

    /// What to do about it, for the device's detail.
    var advice: String {
        switch self {
        case .noResponse:
            String(localized: "This device isn't responding. Make sure it's powered and on the same Wi-Fi network. HomeHub keeps trying, and finds it again if the router gave it a new address.")
        case .missingCredentials:
            String(localized: "This device's key isn't on this device yet. If you set it up on another device, it arrives with iCloud Keychain and HomeHub connects on its own; otherwise remove it and add it again.")
        case .credentialsRejected:
            String(localized: "The device turned down HomeHub's key or TP-Link login. Remove it and add it again to pair it anew.")
        }
    }
}

extension DeviceKind {
    var systemImage: String {
        switch self {
        case .light: "lightbulb"
        case .plug: "powerplug"
        case .tv: "tv"
        case .sensor: "thermometer.medium"
        case .camera: "video"
        }
    }
}

extension DeviceKind {
    var sectionTitle: LocalizedStringKey {
        switch self {
        case .light: "Lights"
        case .plug: "Plugs"
        case .tv: "TVs"
        case .sensor: "Sensors"
        case .camera: "Cameras"
        }
    }

    var onTint: Color {
        switch self {
        case .tv: .blue
        case .sensor: .orange
        case .camera: .green
        case .light, .plug: .yellow
        }
    }
}

extension ProviderKind {
    var systemImage: String {
        switch self {
        case .hue: "light.beacon.max"
        case .govee, .goveeBluetooth: "light.strip.2"
        case .tapo: "powerplug"
        case .tapoCamera: "video"
        case .lgWebOS, .samsungTizen: "tv"
        }
    }
}

extension Color {
    init(_ color: RGBColor) {
        self.init(red: color.red, green: color.green, blue: color.blue)
    }
}
