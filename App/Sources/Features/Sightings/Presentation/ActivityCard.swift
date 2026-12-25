import Charts
import SwiftUI

/// On a camera's page: when each watched pet, person or thing shows up, by hour over the last week.
struct ActivityCard: View {
    @State private var viewModel: ActivityViewModel
    @State private var editsWatchList = false
    @State private var inspected: SightingEvidence?

    init(cameraID: Device.ID, services: SightingServices) {
        _viewModel = State(initialValue: ActivityViewModel(cameraID: cameraID, services: services))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Activity")
                        .font(.headline)
                    Text("Last 7 days")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Watch For…", systemImage: "eye") { editsWatchList = true }
                    .font(.subheadline.weight(.medium))
            }

            if !viewModel.hasLoaded {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else if let message = viewModel.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if viewModel.watchList.labels.isEmpty {
                Text("This camera isn't watching for anything. Choose Watch For to add pets, people or anything else.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                if !viewModel.evidence.isEmpty {
                    RecentSightings(viewModel: viewModel, inspected: $inspected)
                    Divider()
                }
                ForEach(viewModel.patterns, id: \.label) { pattern in
                    PatternRow(pattern: pattern)
                    if pattern.label != viewModel.patterns.last?.label { Divider() }
                }
                if !viewModel.hasActivity {
                    Text("Nothing seen yet. Your Mac watches this camera and counts what it recognizes. Keep HomeHub open on the Mac.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .hubCard()
        .task { await viewModel.observe() }
        .sheet(isPresented: $editsWatchList) {
            WatchListEditor(viewModel: viewModel)
        }
        .sheet(item: $inspected) { evidence in
            EvidenceDetail(evidence: evidence, viewModel: viewModel)
        }
    }
}

/// The latest visit large, the moment it's seen, and the ones before it in a row. Tap one to check it.
private struct RecentSightings: View {
    let viewModel: ActivityViewModel
    @Binding var inspected: SightingEvidence?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let latest = viewModel.evidence.first {
                Button { inspected = latest } label: {
                    EvidencePicture(evidence: latest, viewModel: viewModel, showsBox: true)
                        .overlay(alignment: .bottomLeading) { EvidenceCaption(evidence: latest) }
                }
                .buttonStyle(TilePressStyle())
                .contextMenu { NotThisButton(evidence: latest, viewModel: viewModel) }
                .id(latest.id)
                .transition(.asymmetric(insertion: .scale(scale: 0.96).combined(with: .opacity), removal: .opacity))
            }
            let earlier = viewModel.evidence.dropFirst()
            if !earlier.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        ForEach(earlier) { evidence in
                            Button { inspected = evidence } label: {
                                EvidencePicture(evidence: evidence, viewModel: viewModel, showsBox: false)
                                    .frame(width: 112)
                                    .overlay(alignment: .bottomLeading) {
                                        Label(SightingLabel.displayName(evidence.label), systemImage: SightingLabel.symbol(evidence.label))
                                            .labelStyle(.iconOnly)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .padding(5)
                                            .background(.black.opacity(0.5), in: .circle)
                                            .padding(5)
                                    }
                            }
                            .buttonStyle(TilePressStyle())
                            .contextMenu { NotThisButton(evidence: evidence, viewModel: viewModel) }
                            .accessibilityLabel(Text("\(SightingLabel.displayName(evidence.label)), \(evidence.at.formatted(date: .omitted, time: .shortened))"))
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .frame(height: 63)
            }
        }
        .animation(.smooth, value: viewModel.evidence)
        .sensoryFeedback(.impact(weight: .light), trigger: viewModel.evidence.first?.id)
    }
}

/// A sighting's picture, loaded from the Mac's database when it appears, with Vision's box drawn over it.
private struct EvidencePicture: View {
    let evidence: SightingEvidence
    let viewModel: ActivityViewModel
    let showsBox: Bool
    @State private var image: UIImage?

    var body: some View {
        Color.black
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    Image(systemName: SightingLabel.symbol(evidence.label))
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .overlay {
                if showsBox, image != nil, let box = evidence.box {
                    GeometryReader { geometry in
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(.yellow, lineWidth: 2)
                            .frame(width: box.width * geometry.size.width, height: box.height * geometry.size.height)
                            .position(x: box.midX * geometry.size.width, y: box.midY * geometry.size.height)
                    }
                    .accessibilityHidden(true)
                }
            }
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .task(id: evidence.id) {
                guard let data = await viewModel.snapshot(for: evidence) else { return }
                let decoded = UIImage(data: data)
                withAnimation(.smooth(duration: 0.2)) { image = decoded }
            }
    }
}

private struct EvidenceCaption: View {
    let evidence: SightingEvidence

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: SightingLabel.symbol(evidence.label))
            Text(SightingLabel.displayName(evidence.label))
                .fontWeight(.semibold)
            Text("·")
            Text(evidence.at, style: .relative)
                .monospacedDigit()
        }
        .font(.footnote)
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.55), in: .capsule)
        .padding(10)
        .accessibilityElement(children: .combine)
    }
}

private struct NotThisButton: View {
    let evidence: SightingEvidence
    let viewModel: ActivityViewModel
    var onDone: () -> Void = {}

    var body: some View {
        Button(role: .destructive) {
            Task {
                await viewModel.dismiss(evidence)
                onDone()
            }
        } label: {
            Label("Not a \(SightingLabel.displayName(evidence.label))", systemImage: "xmark.circle")
        }
    }
}

/// One sighting up close: the picture, when, and why Vision counted it.
private struct EvidenceDetail: View {
    let evidence: SightingEvidence
    let viewModel: ActivityViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    EvidencePicture(evidence: evidence, viewModel: viewModel, showsBox: true)
                        .listRowInsets(EdgeInsets())
                } footer: {
                    Text("Your Mac counted this because Vision found it in \(evidence.frames) of the \(evidence.looked) frames it looked at, \(evidence.confidence.formatted(.percent.precision(.fractionLength(0)))) sure in this one. Pictures stay on the Mac that saw them for 14 days.")
                }
                Section {
                    LabeledContent("Seen", value: evidence.at.formatted(date: .abbreviated, time: .standard))
                    LabeledContent("Frames", value: "\(evidence.frames) of \(evidence.looked)")
                    LabeledContent("Confidence", value: evidence.confidence.formatted(.percent.precision(.fractionLength(0))))
                }
                Section {
                    NotThisButton(evidence: evidence, viewModel: viewModel) { dismiss() }
                } footer: {
                    Text("Removes this visit from the activity and deletes its picture.")
                }
            }
            .navigationTitle(SightingLabel.displayName(evidence.label))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct PatternRow: View {
    let pattern: ActivityPattern

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: SightingLabel.symbol(pattern.label))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(.tint.opacity(0.15)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(SightingLabel.displayName(pattern.label))
                        .font(.subheadline.weight(.semibold))
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(pattern.today, format: .number)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .contentTransition(.numericText())
                    Text("today")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if pattern.total > 0 {
                HourChart(hourly: pattern.hourly, peakStartHour: pattern.peakStartHour)
                    .frame(height: 64)
                    .accessibilityLabel(Text("\(SightingLabel.displayName(pattern.label)) by hour"))
                    .accessibilityValue(Text(peakText ?? summary))
            }
        }
        .animation(.smooth, value: pattern)
    }

    private var summary: String {
        var parts: [String] = []
        if let peakText { parts.append(peakText) }
        if let lastSeen = pattern.lastSeen {
            // Another device's clock can run a little ahead; a visit is never "in 2 minutes".
            parts.append(String(localized: "Last seen \(min(lastSeen, .now).formatted(.relative(presentation: .named)))"))
        } else {
            parts.append(String(localized: "Not seen yet"))
        }
        return parts.joined(separator: " · ")
    }

    private var peakText: String? {
        guard let start = pattern.peakStartHour else { return nil }
        return String(localized: "Most active \(Self.hour(start))–\(Self.hour((start + 2) % 24))")
    }

    static func hour(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: .now) ?? .now
        return date.formatted(.dateTime.hour())
    }
}

/// 24 bars, midnight to midnight; the busiest two hours stand out.
private struct HourChart: View {
    let hourly: [Int]
    let peakStartHour: Int?

    var body: some View {
        Chart(Array(hourly.enumerated()), id: \.offset) { hour, count in
            BarMark(x: .value("Hour", hour), y: .value("Visits", count))
                .foregroundStyle(isPeak(hour) ? Color.accentColor : Color.accentColor.opacity(0.35))
                .cornerRadius(2)
        }
        .chartXScale(domain: -0.5...23.5)
        .chartXAxis {
            AxisMarks(values: [0, 6, 12, 18]) { value in
                AxisValueLabel {
                    if let hour = value.as(Int.self) { Text(PatternRow.hour(hour)) }
                }
            }
        }
        .chartYAxis(.hidden)
    }

    private func isPeak(_ hour: Int) -> Bool {
        guard let peakStartHour else { return false }
        return hour == peakStartHour || hour == (peakStartHour + 1) % 24
    }
}

/// What a camera looks for: pets and people by default, anything from Vision's catalog, and which ones notify.
struct WatchListEditor: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: ActivityViewModel
    @State private var query = ""

    private var watched: Set<String> { Set(viewModel.watchList.labels.map(\.label)) }

    private var suggestions: [String] {
        let available = viewModel.catalog.filter { !watched.contains($0) }
        guard !query.isEmpty else { return Array(available.prefix(30)) }
        return available.filter { SightingLabel.displayName($0).localizedStandardContains(query) || $0.localizedStandardContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if viewModel.watchList.labels.isEmpty {
                        Text("Nothing yet. Add something below.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(viewModel.watchList.labels) { item in
                        Toggle(isOn: Binding(
                            get: { item.notifies },
                            set: { notifies in Task { await viewModel.setNotifies(notifies, for: item.label) } }
                        )) {
                            Label(SightingLabel.displayName(item.label), systemImage: SightingLabel.symbol(item.label))
                        }
                        .swipeActions {
                            Button("Remove", systemImage: "trash", role: .destructive) {
                                Task { await viewModel.remove(item.label) }
                            }
                        }
                    }
                } header: {
                    Text("Watching For")
                } footer: {
                    Text("Turn one on to get a notification when it's seen, on this device and your others. Swipe to stop watching for it.")
                }

                Section("Add") {
                    if viewModel.catalog.isEmpty {
                        ProgressView()
                    } else if suggestions.isEmpty {
                        Text("No match in Vision's catalog.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(suggestions, id: \.self) { label in
                        Button {
                            Task { await viewModel.add(label) }
                        } label: {
                            Label(SightingLabel.displayName(label), systemImage: SightingLabel.symbol(label))
                        }
                        .tint(.primary)
                    }
                }
            }
            .searchable(text: $query, prompt: Text("Pets, people, things…"))
            .hubBackground()
            .navigationTitle("Watch For")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", role: .confirm) { dismiss() }
                }
            }
            .task { await viewModel.loadCatalog() }
            .animation(.snappy, value: viewModel.watchList)
        }
    }
}
