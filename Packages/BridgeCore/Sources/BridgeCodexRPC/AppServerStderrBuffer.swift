import Foundation

#if os(Windows)
  import WinSDK
#elseif canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

/// The server may write a diagnostic immediately before replying on stdout. The two pipe
/// callbacks can arrive in either order. Serialize reads with snapshots so a pending
/// diagnostic cannot be stranded in a callback or a separate consumer task.
final class AppServerStderrBuffer: @unchecked Sendable {
  private let lock = NSLock()
  private let limit: Int
  private var data = Data()
  private var closed = false

  init(limit: Int) {
    self.limit = limit
  }

  func start(_ handle: FileHandle) {
    handle.readabilityHandler = { [self] pipe in
      let finished = lock.withLock { drain(pipe) }
      if finished { pipe.readabilityHandler = nil }
    }
  }

  func snapshot(from handle: FileHandle?) -> Data {
    lock.withLock {
      if let handle { _ = drain(handle) }
      return data
    }
  }

  func stop(_ handle: FileHandle?) {
    handle?.readabilityHandler = nil
    lock.withLock {
      if let handle { _ = drain(handle) }
      closed = true
    }
  }

  /// The callback can be stale if a snapshot already drained the pipe. A blocking
  /// read here would prevent shutdown. Limit each pass in case the writer never pauses.
  private func drain(_ pipe: FileHandle) -> Bool {
    guard !closed else { return false }
    for _ in 0..<16 {
      #if os(Windows)
        var available: DWORD = 0
        guard PeekNamedPipe(pipe._handle, nil, 0, nil, &available, nil) else { return true }
        guard available > 0 else { return false }
      #else
        var event = pollfd(fd: pipe.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&event, 1, 0) > 0 else { return false }
        guard event.revents & Int16(POLLIN) != 0 else { return true }
      #endif
      let chunk = pipe.availableData
      if chunk.isEmpty { return true }
      append(chunk)
    }
    return false
  }

  private func append(_ chunk: Data) {
    guard limit > 0 else { return }
    if chunk.count >= limit {
      data = Data(chunk.suffix(limit))
      return
    }
    data.append(chunk)
    let overflow = data.count - limit
    if overflow > 0 { data.removeFirst(overflow) }
  }
}
