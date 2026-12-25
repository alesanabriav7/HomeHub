import SwiftUI

struct RoutinesView: View {
    @State private var viewModel: RoutinesViewModel
    let host: RoutineHost
    @State private var editing: Routine?
    @Environment(\.dismiss) private var dismiss

    init(environment: AppEnvironment, host: RoutineHost) {
        _viewModel = State(initialValue: RoutinesViewModel(
            repository: environment.routines,
            devices: environment.devices,
            runner: environment.routineRunner,
            sightings: environment.sightings.repository
        ))
        self.host = host
    }

    var body: some View {
        NavigationStack {
            List {
                if !viewModel.routines.isEmpty {
                    Section {
                        ForEach(viewModel.routines) { routine in
                            RoutineRow(routine: routine, deviceName: { viewModel.device(id: $0)?.name }) { enabled in
                                Task { await viewModel.setEnabled(enabled, for: routine) }
                            }
                            .contentShape(.rect)
                            .onTapGesture { editing = routine }
                            .contextMenu {
                                Button("Run Now", systemImage: "play") { Task { await viewModel.runNow(routine) } }
                                Button("Edit…", systemImage: "pencil") { editing = routine }
                                Button("Delete", systemImage: "trash", role: .destructive) { Task { await viewModel.delete(routine) } }
                            }
                            .swipeActions {
                                Button("Delete", systemImage: "trash", role: .destructive) { Task { await viewModel.delete(routine) } }
                            }
                        }
                    }
                }
                #if targetEnvironment(macCatalyst)
                Section {
                    Toggle("Open HomeHub at Login", isOn: Binding(
                        get: { host.opensAtLogin },
                        set: { host.setOpensAtLogin($0) }
                    ))
                    if host.loginNeedsApproval {
                        Button("Allow in Login Items Settings…") { host.openLoginItemsSettings() }
                    }
                } footer: {
                    Text("Routines run on this Mac while HomeHub is open. HomeHub keeps the Mac from sleeping on its own while a routine is on; the display can still turn off. A run more than 10 minutes late is skipped. If a device doesn't answer, HomeHub tries again for about 5 minutes.")
                }
                #endif
            }
            .overlay {
                if viewModel.hasLoaded, viewModel.routines.isEmpty {
                    ContentUnavailableView {
                        Label("No Routines", systemImage: "clock")
                    } description: {
                        Text("Turn lights, plugs, and TVs on or off at set times, or when a room gets too warm or cold.")
                    } actions: {
                        Button("New Routine") { editing = .new() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .hubBackground()
            .navigationTitle("Routines")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New Routine", systemImage: "plus") { editing = .new() }
                        .keyboardShortcut("n")
                }
            }
            .sheet(item: $editing) { routine in
                RoutineEditorView(routine: routine, devices: viewModel.devices, sensors: viewModel.sensors, cameras: viewModel.cameras, watchedLabels: viewModel.watchedLabels, isNew: !viewModel.routines.contains { $0.id == routine.id }) { saved in
                    Task { await viewModel.save(saved) }
                } delete: { removed in
                    Task { await viewModel.delete(removed) }
                }
            }
            .alert("Something Went Wrong", isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
        .task { await viewModel.observe() }
        #if targetEnvironment(macCatalyst)
        .onAppear { host.readLoginStatus() }
        #endif
    }
}

private struct RoutineRow: View {
    let routine: Routine
    let deviceName: (Device.ID) -> String?
    let setEnabled: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { routine.isEnabled }, set: setEnabled)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(routine.headline(deviceName: deviceName))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(routine.isEnabled ? .primary : .secondary)
                Text(routine.displayName)
                    .font(.body)
                Text("\(routine.daysText) · \(routine.actionsSummary(deviceName: deviceName))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let failures = routine.lastRunFailures, failures > 0 {
                    Label("Last run: \(failures) device(s) didn't respond", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else if let lastRun = routine.lastRunAt {
                    Text("Last ran \(lastRun.formatted(.relative(presentation: .named)))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

extension Routine {
    var displayName: String { name.isEmpty ? String(localized: "Routine") : name }

    /// The time, or for temperature and motion routines the condition, e.g. "Office above 27.0 °C".
    func headline(deviceName: (Device.ID) -> String?) -> String {
        if let motion {
            let camera = deviceName(motion.cameraID) ?? String(localized: "Camera")
            if let label = motion.label {
                return String(localized: "\(SightingLabel.displayName(label)) at \(camera)")
            }
            return String(localized: "Motion at \(camera)")
        }
        guard let trigger = temperature else { return timeText }
        let degrees = trigger.celsius.formatted(.number.precision(.fractionLength(1))) + " °C"
        let sensor = deviceName(trigger.sensorID) ?? String(localized: "Sensor")
        return trigger.isAbove ? String(localized: "\(sensor) above \(degrees)") : String(localized: "\(sensor) below \(degrees)")
    }

    var timeText: String {
        let date = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }

    var daysText: String {
        let calendar = Calendar.current
        if weekdays == Routine.everyDay { return String(localized: "Every day") }
        if weekdays == [2, 3, 4, 5, 6] { return String(localized: "Weekdays") }
        if weekdays == [1, 7] { return String(localized: "Weekends") }
        return Routine.orderedWeekdays(calendar).filter(weekdays.contains)
            .map { calendar.shortWeekdaySymbols[$0 - 1] }
            .joined(separator: " ")
    }

    func actionsSummary(deviceName: (Device.ID) -> String?) -> String {
        let on = actions.filter(\.turnOn).compactMap { deviceName($0.deviceID) }
        let off = actions.filter { !$0.turnOn }.compactMap { deviceName($0.deviceID) }
        return [
            on.isEmpty ? nil : String(localized: "On: \(on.formatted(.list(type: .and)))"),
            off.isEmpty ? nil : String(localized: "Off: \(off.formatted(.list(type: .and)))"),
        ].compactMap { $0 }.joined(separator: " · ")
    }

    /// Weekdays in the locale's order (Monday first where that's the norm).
    static func orderedWeekdays(_ calendar: Calendar) -> [Int] {
        (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
    }
}
