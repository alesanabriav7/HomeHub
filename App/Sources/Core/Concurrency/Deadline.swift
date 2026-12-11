import Synchronization

/// Returns the operation's result, or `fallback` once `duration` passes, whichever comes first.
/// The operation is cancelled at the deadline; even one that ignores cancellation can no longer block the caller.
nonisolated func withDeadline<T: Sendable>(
    _ duration: Duration,
    fallback: T,
    _ operation: @escaping @Sendable () async -> T
) async -> T {
    let settled = Mutex(false)
    return await withCheckedContinuation { continuation in
        let settle: @Sendable (T) -> Void = { value in
            guard settled.withLock({ done in defer { done = true }; return !done }) else { return }
            continuation.resume(returning: value)
        }
        let work = Task { settle(await operation()) }
        Task {
            try? await Task.sleep(for: duration)
            work.cancel()
            settle(fallback)
        }
    }
}
