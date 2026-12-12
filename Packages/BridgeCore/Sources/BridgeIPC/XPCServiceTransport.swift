#if os(macOS)
  import BridgeAgentCore
  import Foundation

  final class XPCStreamBridge: NSObject, CodexBridgeTaskStreamListener, @unchecked Sendable {
    private weak var transport: XPCServiceTransport?

    init(transport: XPCServiceTransport) {
      self.transport = transport
      super.init()
    }

    func push(_ payload: Data) {
      transport?.deliverStreamPush(payload)
    }
  }

  final class XPCServiceTransport: IPCReadDeadlineTransport, IPCTypedRequestTransport,
    @unchecked Sendable
  {
    private let connection: NSXPCConnection
    private let lock = NSLock()
    private var streamHandlerStore: (@Sendable (Data) -> Void)?
    private var invalidated = false

    var streamHandler: (@Sendable (Data) -> Void)? {
      get {
        lock.lock()
        defer { lock.unlock() }
        return streamHandlerStore
      }
      set {
        lock.lock()
        streamHandlerStore = newValue
        lock.unlock()
      }
    }

    init(machServiceName: String) {
      precondition(!machServiceName.isEmpty)
      let connection = NSXPCConnection(machServiceName: machServiceName)
      self.connection = connection
      configure(connection: connection)
      connection.resume()
    }

    init(endpoint: NSXPCListenerEndpoint) {
      let connection = NSXPCConnection(listenerEndpoint: endpoint)
      self.connection = connection
      configure(connection: connection)
      connection.resume()
    }

    deinit {
      connection.invalidate()
    }

    private func configure(connection: NSXPCConnection) {
      connection.remoteObjectInterface = NSXPCInterface(
        with: CodexBridgeServiceXPCProtocol.self
      )
      connection.exportedInterface = NSXPCInterface(
        with: CodexBridgeTaskStreamListener.self
      )
      connection.exportedObject = XPCStreamBridge(transport: self)
    }

    func deliverStreamPush(_ payload: Data) {
      streamHandler?(payload)
    }

    func perform(_ data: Data) async throws -> Data {
      try await perform(data, readResponseTimeout: nil)
    }

    func perform(_ data: Data, readResponseTimeout: TimeInterval?) async throws -> Data {
      try await perform(
        data, readResponseTimeout: readResponseTimeout,
        fallbackTimeout: { Self.responseTimeout(for: data) })
    }

    func perform(_ data: Data, request: IPCClientRequestMetadata) async throws -> Data {
      try await perform(
        data, readResponseTimeout: request.operation.workbenchReadResponseTimeout,
        fallbackTimeout: { Self.responseTimeout(for: request) })
    }

    private func perform(
      _ data: Data, readResponseTimeout: TimeInterval?, fallbackTimeout: () -> TimeInterval
    ) async throws -> Data {
      try await withCheckedThrowingContinuation { continuation in
        let completion = IPCResponseCompletion(continuation)
        if let readResponseTimeout {
          completion.scheduleTimeout(after: readResponseTimeout, throwing: ServiceResponseTimeout())
        } else {
          completion.scheduleTimeout(
            after: fallbackTimeout(), throwing: BridgeServiceClientError.unavailable
          ) {
            [weak self] in self?.invalidate()
          }
        }
        guard
          let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in
            completion.resume(throwing: BridgeServiceClientError.unavailable)
          }) as? CodexBridgeServiceXPCProtocol
        else {
          completion.resume(throwing: BridgeServiceClientError.invalidRemoteProxy)
          return
        }
        proxy.perform(data) { response in
          completion.resume(returning: response)
        }
      }
    }

    static func responseTimeout(for data: Data) -> TimeInterval {
      guard let request = try? BridgeServiceIPCCodec.decodeRequest(data) else { return 120 }
      var metadata = IPCClientRequestMetadata(operation: request.operation)
      switch request.operation {
      case .providerGateway:
        metadata.providerAction =
          (try? BridgeServiceIPCCodec.payload(
            IPCProviderGatewayRequest.self, from: request))?.action
      case .manageDeepSeekHarnessDesktop:
        metadata.installsDesktopConnector =
          (try? BridgeServiceIPCCodec.payload(
            DeepSeekHarnessDesktopRequest.self, from: request))?.action == .installConnector
      default:
        break
      }
      return responseTimeout(for: metadata)
    }

    static func responseTimeout(for request: IPCClientRequestMetadata) -> TimeInterval {
      if request.operation == .status { return 3 }
      if request.operation == .providerGateway, let action = request.providerAction {
        switch action {
        case "plugins.install", "plugins.update":
          // Installation can prepare Bun and install a package sequentially.
          return 2100
        case let action where action.hasPrefix("plugins."):
          return 1800
        case "provider.call", "models.refresh":
          // A cold supplier host validates its bundled runtime before starting.
          return 600
        default:
          break
        }
      }
      guard request.operation == .manageDeepSeekHarnessDesktop,
        request.installsDesktopConnector
      else { return 120 }
      // Include installation preflight and receipt delivery after the subprocess deadline.
      return TimeInterval(AgentSetupProcessLimits.maximumConnectorRunSeconds + 60)
    }

    func invalidate() {
      lock.lock()
      guard !invalidated else {
        lock.unlock()
        return
      }
      invalidated = true
      lock.unlock()
      connection.invalidate()
    }
  }

#endif
