import Foundation

/// Shares only an in-flight GET. The caller still applies its own authorization and cache policy.
actor CodexOfficialCatalogRequests {
  struct Key: Hashable, Sendable {
    let account: CodexOfficialModelCache.Key
    let url: URL
    let userAgent: String?
    let timeout: TimeInterval
  }

  typealias Reply = ModelGatewayUpstreamRelay.Reply
  private typealias Waiter = CheckedContinuation<Reply, any Error>

  private struct Request {
    let id: UUID
    let task: Task<Void, Never>
    var waiters: [UUID: Waiter]
  }

  private var active: [Key: Request] = [:]

  func waiterCount(for key: Key) -> Int { active[key]?.waiters.count ?? 0 }

  func fetch(_ key: Key, operation: @escaping @Sendable () async throws -> Reply) async throws
    -> Reply
  {
    let waiter = UUID()
    let reply = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: Waiter) in
        guard !Task.isCancelled else {
          continuation.resume(throwing: CancellationError())
          return
        }
        if active[key] != nil {
          active[key]?.waiters[waiter] = continuation
          return
        }
        let id = UUID()
        let task = Task {
          do {
            finish(key, id: id, result: .success(try await operation()))
          } catch {
            finish(key, id: id, result: .failure(error))
          }
        }
        active[key] = Request(id: id, task: task, waiters: [waiter: continuation])
      }
    } onCancel: {
      Task { await self.cancel(key, waiter: waiter) }
    }
    try Task.checkCancellation()
    return reply
  }

  private func finish(_ key: Key, id: UUID, result: Result<Reply, any Error>) {
    guard active[key]?.id == id, let request = active.removeValue(forKey: key) else { return }
    for continuation in request.waiters.values { continuation.resume(with: result) }
  }

  private func cancel(_ key: Key, waiter: UUID) {
    guard let continuation = active[key]?.waiters.removeValue(forKey: waiter) else { return }
    if active[key]?.waiters.isEmpty == true {
      active.removeValue(forKey: key)?.task.cancel()
    }
    continuation.resume(throwing: CancellationError())
  }
}
