import SwiftUI

/// How many grid columns a tile covers: small tiles take one, wide tiles two.
enum TileSpan: Int, CaseIterable, Sendable {
    case small = 1
    case wide = 2
}

private struct TileSpanKey: LayoutValueKey {
    static let defaultValue = TileSpan.small
}

extension View {
    func tileSpan(_ span: TileSpan) -> some View {
        layoutValue(key: TileSpanKey.self, value: span)
    }
}

/// The size picked for each tile, kept on this device. Cameras start wide so their video is worth watching.
nonisolated struct TileSpans: Equatable, RawRepresentable, Sendable {
    var overrides: [String: Int]

    init(overrides: [String: Int] = [:]) {
        self.overrides = overrides
    }

    init?(rawValue: String) {
        overrides = (try? JSONDecoder().decode([String: Int].self, from: Data(rawValue.utf8))) ?? [:]
    }

    var rawValue: String {
        (try? JSONEncoder().encode(overrides)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    subscript(device: Device) -> TileSpan {
        get { overrides[device.id].flatMap(TileSpan.init(rawValue:)) ?? (device.kind == .camera ? .wide : .small) }
        set { overrides[device.id] = newValue.rawValue }
    }
}

/// The order of Home's sections, set by dragging their titles. Kinds added to the app later go at the end.
nonisolated struct SectionOrder: Equatable, RawRepresentable, Sendable {
    private(set) var kinds: [DeviceKind]

    init(kinds: [DeviceKind] = DeviceKind.allCases) {
        var seen = Set<DeviceKind>()
        self.kinds = (kinds + DeviceKind.allCases).filter { seen.insert($0).inserted }
    }

    init?(rawValue: String) {
        self.init(kinds: rawValue.split(separator: ",").compactMap { DeviceKind(rawValue: String($0)) })
    }

    var rawValue: String { kinds.map(\.rawValue).joined(separator: ",") }

    /// Puts `kind` where `target` is: before it when moving up, after it when moving down.
    mutating func move(_ kind: DeviceKind, to target: DeviceKind) {
        guard kind != target, let from = kinds.firstIndex(of: kind), let to = kinds.firstIndex(of: target) else { return }
        kinds.remove(at: from)
        kinds.insert(kind, at: to)
    }
}

/// Columns as wide as fit `minimumColumnWidth`, filled left to right. A wide tile covers two columns and moves to the
/// next row when only one is left, so every edge sits on the same grid in every section.
struct TileGrid: Layout {
    var minimumColumnWidth: CGFloat
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimumColumnWidth
        let frames = TileGridMetrics(width: width, minimumColumnWidth: minimumColumnWidth, spacing: spacing)
            .frames(spans: subviews.map { $0[TileSpanKey.self].rawValue }) { index, tileWidth in
                subviews[index].sizeThatFits(ProposedViewSize(width: tileWidth, height: nil)).height
            }
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = TileGridMetrics(width: bounds.width, minimumColumnWidth: minimumColumnWidth, spacing: spacing)
            .frames(spans: subviews.map { $0[TileSpanKey.self].rawValue }) { index, tileWidth in
                subviews[index].sizeThatFits(ProposedViewSize(width: tileWidth, height: nil)).height
            }
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }
}

/// The grid's arithmetic, apart from SwiftUI so it's tested directly.
nonisolated struct TileGridMetrics {
    let columns: Int
    let columnWidth: CGFloat
    let spacing: CGFloat

    init(width: CGFloat, minimumColumnWidth: CGFloat, spacing: CGFloat) {
        self.spacing = spacing
        columns = max(1, Int((width + spacing) / (minimumColumnWidth + spacing)))
        columnWidth = max(0, (width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
    }

    /// Each tile's frame at its own height, top-aligned; the next row starts below the tallest tile.
    func frames(spans: [Int], height: (Int, CGFloat) -> CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var column = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for (index, requested) in spans.enumerated() {
            let span = min(max(requested, 1), columns)
            if column + span > columns {
                y += rowHeight + spacing
                column = 0
                rowHeight = 0
            }
            let width = CGFloat(span) * columnWidth + CGFloat(span - 1) * spacing
            let x = CGFloat(column) * (columnWidth + spacing)
            let tileHeight = height(index, width)
            frames.append(CGRect(x: x, y: y, width: width, height: tileHeight))
            rowHeight = max(rowHeight, tileHeight)
            column += span
        }
        return frames
    }
}
