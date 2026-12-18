import SwiftUI

/// What a device really is: its own name, type, model, brand, and the identifiers used to reach it.
struct DeviceFacts {
    struct Fact: Identifiable {
        let label: LocalizedStringKey
        let value: String
        var isIdentifier = false
        var id: String { "\(label)" }
    }

    let facts: [Fact]

    init(device: Device, connection: Connection?, account: String? = nil) {
        var facts: [Fact] = []
        if let reported = device.reportedName {
            facts.append(Fact(label: "Name on Device", value: reported))
        }
        facts.append(Fact(label: "Type", value: String(localized: device.productType.title)))
        if let model = device.info.model {
            facts.append(Fact(label: "Model", value: model, isIdentifier: true))
        }
        if let connection {
            facts.append(Fact(label: "Brand", value: connection.kind.displayName))
            if connection.kind == .hue {
                facts.append(Fact(label: "Bridge", value: connection.name))
            }
            if let account {
                facts.append(Fact(label: "Account", value: account))
            }
            facts.append(Fact(
                label: connection.kind == .goveeBluetooth ? "Bluetooth ID" : "IP Address",
                value: connection.host,
                isIdentifier: true
            ))
        }
        if device.nativeID != connection?.host {
            facts.append(Fact(label: "Device ID", value: device.nativeID, isIdentifier: true))
        }
        self.facts = facts
    }
}

/// The facts as a card, for the light and plug detail screen.
struct DeviceInfoCard: View {
    let facts: DeviceFacts

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Info").font(.headline).padding(.bottom, 10)
            ForEach(Array(facts.facts.enumerated()), id: \.element.id) { index, fact in
                if index > 0 { Divider().padding(.vertical, 10) }
                DeviceFactRow(fact: fact)
            }
        }
        .padding()
        .hubCard()
    }
}

struct DeviceFactRow: View {
    let fact: DeviceFacts.Fact

    var body: some View {
        LabeledContent(fact.label) {
            Text(fact.value)
                .font(fact.isIdentifier ? .callout.monospaced() : .body)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }
}

extension ProductType {
    var title: LocalizedStringResource {
        switch self {
        case .strip: "Light Strip"
        case .bulb: "Bulb"
        case .floorLamp: "Floor Lamp"
        case .lamp: "Lamp"
        case .ceiling: "Ceiling Light"
        case .spot: "Spotlight"
        case .light: "Light"
        case .plug: "Smart Plug"
        case .tv: "TV"
        case .sensor: "Temperature Sensor"
        case .camera: "Camera"
        }
    }
}
