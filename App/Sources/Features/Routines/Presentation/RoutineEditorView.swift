import SwiftUI

struct RoutineEditorView: View {
    @State private var routine: Routine
    let devices: [Device]
    let isNew: Bool
    let save: (Routine) -> Void
    let delete: (Routine) -> Void
    @Environment(\.dismiss) private var dismiss

    init(routine: Routine, devices: [Device], isNew: Bool, save: @escaping (Routine) -> Void, delete: @escaping (Routine) -> Void) {
        _routine = State(initialValue: routine)
        self.devices = devices
        self.isNew = isNew
        self.save = save
        self.delete = delete
    }

    private var time: Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: routine.hour, minute: routine.minute, second: 0, of: .now) ?? .now },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                routine.hour = parts.hour ?? 0
                routine.minute = parts.minute ?? 0
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $routine.name, prompt: Text("Evening Lights"))
                    DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                }
                Section {
                    WeekdayPicker(selection: $routine.weekdays)
                } header: {
                    Text("Repeat")
                } footer: {
                    if routine.weekdays.isEmpty { Text("Choose at least one day.") }
                }
                Section {
                    ForEach(devices) { device in
                        Picker(selection: action(for: device)) {
                            Text("No Change").tag(Bool?.none)
                            Text("Turn On").tag(Bool?.some(true))
                            Text("Turn Off").tag(Bool?.some(false))
                        } label: {
                            Label(device.name, systemImage: device.kind.systemImage)
                        }
                    }
                } header: {
                    Text("Devices")
                } footer: {
                    if devices.isEmpty { Text("Add devices first.") }
                }
                if !isNew {
                    Section {
                        Button("Delete Routine", role: .destructive) {
                            delete(routine)
                            dismiss()
                        }
                    }
                }
            }
            .hubBackground()
            .navigationTitle(isNew ? "New Routine" : "Edit Routine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Save") {
                        save(routine)
                        dismiss()
                    }
                    .disabled(!routine.isValid)
                }
            }
        }
    }

    private func action(for device: Device) -> Binding<Bool?> {
        Binding(
            get: { routine.actions.first { $0.deviceID == device.id }?.turnOn },
            set: { turnOn in
                routine.actions.removeAll { $0.deviceID == device.id }
                if let turnOn { routine.actions.append(RoutineAction(deviceID: device.id, turnOn: turnOn)) }
            }
        )
    }
}

private struct WeekdayPicker: View {
    @Binding var selection: Set<Int>

    var body: some View {
        let calendar = Calendar.current
        HStack(spacing: 6) {
            ForEach(Routine.orderedWeekdays(calendar), id: \.self) { day in
                let isOn = selection.contains(day)
                Button {
                    if isOn { selection.remove(day) } else { selection.insert(day) }
                } label: {
                    Text(calendar.veryShortWeekdaySymbols[day - 1])
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.tertiarySystemFill)), in: .circle)
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(calendar.weekdaySymbols[day - 1])
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}
