import Foundation

public final class CodexBridgeTaskStreamHub: @unchecked Sendable {
  public struct Registration: Sendable {
    public let token: UUID
    public let stream: AsyncStream<IPCTaskConversationPush>
  }

  private let lock = NSLock()
  private var streams: [String: [UUID: AsyncStream<IPCTaskConversationPush>.Continuation]] = [:]

  public init() {}

  deinit { clear() }

  public func register(taskID: String) -> AsyncStream<IPCTaskConversationPush> {
    registerWithToken(taskID: taskID).stream
  }

  public func registerWithToken(taskID: String) -> Registration {
    let token = UUID()
    let (stream, continuation) = AsyncStream<IPCTaskConversationPush>.makeStream(
      bufferingPolicy: .bufferingNewest(128))
    continuation.onTermination = { [weak self] _ in
      _ = self?.remove(taskID: taskID, token: token)
    }
    lock.withLock { streams[taskID, default: [:]][token] = continuation }
    return Registration(token: token, stream: stream)
  }

  public func unregister(taskID: String, token: UUID) {
    remove(taskID: taskID, token: token)?.finish()
  }

  private func remove(
    taskID: String, token: UUID
  ) -> AsyncStream<IPCTaskConversationPush>.Continuation? {
    lock.withLock {
      let continuation = streams[taskID]?.removeValue(forKey: token)
      if streams[taskID]?.isEmpty == true { streams[taskID] = nil }
      return continuation
    }
  }

  public func unregisterAll(taskID: String) {
    let removed = lock.withLock { streams.removeValue(forKey: taskID) }
    for continuation in removed?.values ?? [:].values {
      continuation.finish()
    }
  }

  public func clear() {
    let removed = lock.withLock {
      let active = streams
      streams.removeAll(keepingCapacity: false)
      return active
    }
    for task in removed.values {
      for continuation in task.values {
        continuation.finish()
      }
    }
  }

  public func push(_ payload: Data) {
    guard
      lock.withLock({ !streams.isEmpty }),
      let push = try? JSONDecoder().decode(IPCTaskConversationPush.self, from: payload)
    else {
      return
    }
    lock.lock()
    let active = Array(streams[push.taskID]?.values ?? [:].values)
    lock.unlock()
    for continuation in active {
      continuation.yield(push)
    }
  }
}

#if os(macOS)
  public final class CodexBridgeTaskStreamBridge: NSObject, CodexBridgeTaskStreamListener {
    private let hub: CodexBridgeTaskStreamHub

    public init(hub: CodexBridgeTaskStreamHub) {
      self.hub = hub
      super.init()
    }

    public func push(_ payload: Data) {
      hub.push(payload)
    }
  }
#endif
