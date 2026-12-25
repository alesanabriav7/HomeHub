import CoreVideo
import VideoToolbox

/// Where a picture changed, as normalized rectangles with a top-left origin, the biggest first.
nonisolated struct PictureChange: Equatable, Sendable {
    var areas: [CGRect] = []
    /// Most of the picture changed at once: the camera turned, or the light or night mode switched.
    var isWholePicture = false
}

/// Tells where the picture changed since it was last looked at, so Vision doesn't analyze the same still room over
/// and over. Compares tiny grayscale copies, which costs a fraction of one Vision request.
actor PictureChangeDetector {
    private static let width = 160, height = 90, cell = 5
    private static let columns = width / cell, rows = height / cell
    /// Brightness steps (of 255) that count as a change in one cell, above a night picture's noise.
    private static let threshold = 8

    private var session: VTPixelTransferSession?
    private var small: CVPixelBuffer?
    private var reference: [Int]?
    /// The latest picture's cells, which become the reference once it's looked at.
    private var latest: [Int]?
    /// How often each cell has been different over the last minutes (0 to 1). The clock printed on the picture never rests.
    private var restlessness = [Double](repeating: 0, count: columns * rows)
    private var lastLook: ContinuousClock.Instant?
    /// Looks anyway after this long, in case something was too small or faint to notice.
    private let longestWait: Duration

    init(longestWait: Duration = .seconds(3)) {
        self.longestWait = longestWait
    }

    /// Where to look closer when the frame is worth analyzing, which then becomes the one the next are compared with; nil
    /// when nothing changed.
    func areasWorthLooking(in frame: VideoFrame) -> [CGRect]? {
        let change = change(in: frame)
        let now = ContinuousClock.now
        if let change, !change.isWholePicture, change.areas.isEmpty, let lastLook, now - lastLook < longestWait { return nil }
        lastLook = now
        looked()
        return change?.areas ?? []
    }

    /// What's different from the picture last marked with `looked()`. Nil if there's none yet or the frame can't be read.
    func change(in frame: VideoFrame) -> PictureChange? {
        guard let cells = cells(of: frame.pixelBuffer) else { return nil }
        latest = cells
        guard let reference else { return nil }
        var changed = Set<Int>()
        for index in cells.indices {
            let isDifferent = abs(cells[index] - reference[index]) >= Self.threshold
            restlessness[index] += ((isDifferent ? 1 : 0) - restlessness[index]) * 0.002
            if isDifferent, restlessness[index] < 0.1 { changed.insert(index) }
        }
        if changed.count > cells.count * 6 / 10 { return PictureChange(isWholePicture: true) }
        return PictureChange(areas: Self.areas(of: changed))
    }

    func looked() {
        if let latest { reference = latest }
    }

    /// Groups cells that touch, or nearly, into rectangles. One lone cell is noise or a digit of the camera's clock.
    private static func areas(of changed: Set<Int>) -> [CGRect] {
        var left = changed
        var groups: [[Int]] = []
        while let first = left.popFirst() {
            var group = [first]
            var next = 0
            while next < group.count {
                let (row, column) = group[next].quotientAndRemainder(dividingBy: columns)
                next += 1
                for y in max(0, row - 2)...min(rows - 1, row + 2) {
                    for x in max(0, column - 2)...min(columns - 1, column + 2) where left.remove(y * columns + x) != nil {
                        group.append(y * columns + x)
                    }
                }
            }
            if group.count > 1 { groups.append(group) }
        }
        return groups.sorted { $0.count > $1.count }.map { group in
            let xs = group.map { $0 % columns }, ys = group.map { $0 / columns }
            return CGRect(
                x: Double(xs.min()!) / Double(columns), y: Double(ys.min()!) / Double(rows),
                width: Double(xs.max()! - xs.min()! + 1) / Double(columns), height: Double(ys.max()! - ys.min()! + 1) / Double(rows)
            )
        }
    }

    /// Mean brightness of each cell; nil if the frame can't be read.
    private func cells(of buffer: CVPixelBuffer) -> [Int]? {
        if session == nil { VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) }
        if small == nil {
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
            CVPixelBufferCreate(nil, Self.width, Self.height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes, &small)
        }
        guard let session, let small, VTPixelTransferSessionTransferImage(session, from: buffer, to: small) == noErr,
              CVPixelBufferLockBaseAddress(small, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(small, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(small, 0) else { return nil }
        let luma = base.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(small, 0)
        var sums = [Int](repeating: 0, count: Self.columns * Self.rows)
        for y in 0..<Self.height {
            for x in 0..<Self.width { sums[y / Self.cell * Self.columns + x / Self.cell] += Int(luma[y * stride + x]) }
        }
        return sums.map { $0 / (Self.cell * Self.cell) }
    }
}
