import Foundation

/// One connection per camera stream, shared by everyone in the app who wants its video: Home's tile and the pet watcher
/// play the same one. Cameras allow very few connections at a time, and each costs Wi-Fi.
actor CameraFeeds {
    static let shared = CameraFeeds()

    private struct Feed {
        let id = UUID()
        let session: RTSPSession
        var listeners: [UUID: AsyncThrowingStream<H264AccessUnit, any Error>.Continuation] = [:]
        var parameterSets: H264ParameterSets?
        /// Everything since the last key frame, so whoever joins sees a picture right away.
        var recent: [H264AccessUnit] = []
    }

    private var feeds: [CameraStream: Feed] = [:]

    /// The connection opens with the first listener and closes when the last one stops iterating.
    func play(_ stream: CameraStream) -> AsyncThrowingStream<H264AccessUnit, any Error> {
        let (units, continuation) = AsyncThrowingStream<H264AccessUnit, any Error>.makeStream()
        let listener = UUID()
        if feeds[stream] == nil {
            let feed = Feed(session: RTSPSession(stream: stream))
            feeds[stream] = feed
            Task { await self.pump(stream, feed: feed.id, session: feed.session) }
        }
        for (index, unit) in (feeds[stream]?.recent ?? []).enumerated() {
            let sets = index == 0 ? feeds[stream]?.parameterSets : unit.parameterSets
            continuation.yield(H264AccessUnit(nalUnits: unit.nalUnits, timestamp: unit.timestamp, isKeyFrame: unit.isKeyFrame, parameterSets: sets))
        }
        feeds[stream]?.listeners[listener] = continuation
        continuation.onTermination = { _ in Task { await self.leave(stream, listener) } }
        return units
    }

    private func pump(_ stream: CameraStream, feed id: UUID, session: RTSPSession) async {
        var failure: (any Error)?
        do {
            for try await unit in await session.play() {
                guard feeds[stream]?.id == id else { break }
                deliver(unit, on: stream)
            }
        } catch {
            failure = error
        }
        await session.stop()
        guard let feed = feeds[stream], feed.id == id else { return }
        feeds[stream] = nil
        for listener in feed.listeners.values { listener.finish(throwing: failure) }
    }

    private func deliver(_ unit: H264AccessUnit, on stream: CameraStream) {
        if let sets = unit.parameterSets { feeds[stream]?.parameterSets = sets }
        if unit.isKeyFrame { feeds[stream]?.recent = [] }
        if unit.isKeyFrame || feeds[stream]?.recent.isEmpty == false { feeds[stream]?.recent.append(unit) }
        for listener in feeds[stream]?.listeners.values.map(\.self) ?? [] { listener.yield(unit) }
    }

    private func leave(_ stream: CameraStream, _ listener: UUID) async {
        guard feeds[stream]?.listeners.removeValue(forKey: listener) != nil, feeds[stream]?.listeners.isEmpty == true else { return }
        await feeds.removeValue(forKey: stream)?.session.stop()
    }
}
