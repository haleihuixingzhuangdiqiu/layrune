import Foundation

/// A FIFO limit shared by independent callers. Cancellation removes only the caller's waiter.
public actor AsyncRequestLimiter {
    private var limit: Int
    private var active: Set<UUID> = []
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    public init(limit: Int = 4) { self.limit = min(8, max(1, limit)) }

    public func withPermit<Value: Sendable>(limit requestedLimit: Int,
                                            operation: @Sendable () async throws -> Value) async throws -> Value {
        let id = UUID()
        try await acquire(id: id, limit: requestedLimit)
        defer { release(id) }
        try Task.checkCancellation()
        return try await operation()
    }

    private func acquire(id: UUID, limit requestedLimit: Int) async throws {
        try Task.checkCancellation()
        limit = min(8, max(1, requestedLimit))
        drain()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                if active.count < limit && waiters.isEmpty {
                    active.insert(id)
                    continuation.resume()
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: { Task { await self.cancelWaiter(id) } }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
    private func release(_ id: UUID) { active.remove(id); drain() }
    private func drain() {
        while active.count < limit, !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            active.insert(waiter.id)
            waiter.continuation.resume()
        }
    }
}
