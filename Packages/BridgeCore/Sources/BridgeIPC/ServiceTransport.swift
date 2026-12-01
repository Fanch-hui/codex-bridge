import Dispatch
import Foundation

/// Wire-level request/response transport between the desktop shell and the
/// background service. macOS uses XPC; Windows uses a named pipe.
public protocol ServiceRequestTransport: AnyObject, Sendable {
  /// Frames pushed by the service outside of a request/response exchange,
  /// such as live conversation stream updates.
  var streamHandler: (@Sendable (Data) -> Void)? { get set }
  func perform(_ data: Data) async throws -> Data
  func invalidate()
}

protocol IPCReadDeadlineTransport: ServiceRequestTransport {
  func perform(_ data: Data, readResponseTimeout: TimeInterval?) async throws -> Data
}

/// Server-side channel for pushing stream frames to one connected shell.
public protocol ServiceStreamSink: AnyObject, Sendable {
  func push(_ payload: Data)
}

/// Creates the platform default transport for talking to the background
/// service: launchd Mach XPC on macOS, the local named pipe on Windows.
public enum ServiceTransportFactory {
  public static func defaultTransport() -> any ServiceRequestTransport {
    #if os(macOS)
      return XPCServiceTransport(machServiceName: BridgeServiceIPC.machServiceName)
    #elseif os(Windows)
      return NamedPipeServiceTransport(pipeName: BridgeServiceIPC.windowsPipeName)
    #elseif os(Linux)
      return LinuxSocketServiceTransport()
    #else
      fatalError("Service transport is unavailable on this platform.")
    #endif
  }
}

extension BridgeServiceIPCOperation {
  var workbenchReadResponseTimeout: TimeInterval? {
    switch self {
    case .listProjects:
      // Git checks can use the full work budget; leave time for admission and response delivery.
      TimeInterval(BridgeServiceIPC.requestWorkBudgetSeconds + 10)
    case .getWorkbenchSettings: 10
    default: nil
    }
  }
}

struct ServiceResponseTimeout: LocalizedError {
  var errorDescription: String? { "后台服务响应超时，请重试。" }
}

final class IPCResponseCompletion: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Data, any Error>?

  init(_ continuation: CheckedContinuation<Data, any Error>) {
    self.continuation = continuation
  }

  func resume(returning data: Data) {
    takeContinuation()?.resume(returning: data)
  }

  func resume(throwing error: any Error) {
    takeContinuation()?.resume(throwing: error)
  }

  func scheduleTimeout(
    after seconds: TimeInterval,
    throwing error: any Error,
    onTimeout: @escaping @Sendable () -> Void = {}
  ) {
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
      guard let continuation = self?.takeContinuation() else { return }
      onTimeout()
      continuation.resume(throwing: error)
    }
  }

  private func takeContinuation() -> CheckedContinuation<Data, any Error>? {
    lock.withLock {
      let pending = continuation
      continuation = nil
      return pending
    }
  }
}
