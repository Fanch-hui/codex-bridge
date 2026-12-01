import Foundation

public enum BridgeServiceClientError: Error, Equatable, LocalizedError, Sendable {
  case unavailable
  case invalidRemoteProxy
  case responseFailed
  case serviceRestartRequired

  public var errorDescription: String? {
    switch self {
    case .unavailable:
      "Codex Bridge Service is unavailable."
    case .invalidRemoteProxy:
      "Codex Bridge Service returned an invalid XPC proxy."
    case .responseFailed:
      "Codex Bridge Service did not return a valid response."
    case .serviceRestartRequired:
      "当前后台服务需要重新启动，才能安装 App 更新。"
    }
  }
}

public actor BridgeServiceClient {
  private let transport: any ServiceRequestTransport
  let serviceChangeHub = ServiceChangeStreamHub()
  let streamHub = CodexBridgeTaskStreamHub()
  var invalidated = false
  var conversationStreamTokens: [String: [Int: UUID]] = [:]
  var activeModelReads = 0
  var pendingModelReads: [ModelReadWaiter] = []

  public init(transport: any ServiceRequestTransport) {
    self.transport = transport
    transport.streamHandler = { [streamHub, serviceChangeHub] payload in
      serviceChangeHub.push(payload)
      streamHub.push(payload)
    }
  }

  #if os(macOS)
    public init(machServiceName: String = BridgeServiceIPC.machServiceName) {
      precondition(!machServiceName.isEmpty)
      self.init(transport: XPCServiceTransport(machServiceName: machServiceName))
    }

    public init(endpoint: NSXPCListenerEndpoint) {
      self.init(transport: XPCServiceTransport(endpoint: endpoint))
    }
  #endif

  public func invalidate() {
    guard !invalidated else { return }
    invalidated = true
    failPendingModelReads()
    transport.invalidate()
    conversationStreamTokens.removeAll(keepingCapacity: false)
    streamHub.clear()
    serviceChangeHub.clear()
  }

  func call<Payload: Encodable, Response: Decodable>(
    operation: BridgeServiceIPCOperation,
    payload: Payload?
  ) async throws -> Response {
    guard !invalidated else { throw BridgeServiceClientError.unavailable }
    let requestID = UUID().uuidString.lowercased()
    let data = try BridgeServiceIPCCodec.request(
      operation: operation,
      payload: payload,
      requestID: requestID
    )
    if operation == .listModels || operation == .getModelCatalog || operation == .listAgentModels
      || operation == .getAgentModelDefault
    {
      return try await performModelRead(data, requestID: requestID)
    }
    let response: Data
    if let timeout = operation.workbenchReadResponseTimeout,
      let timedTransport = transport as? any IPCReadDeadlineTransport
    {
      response = try await timedTransport.perform(data, readResponseTimeout: timeout)
    } else {
      response = try await perform(data)
    }
    return try BridgeServiceIPCCodec.decodeResponse(
      Response.self,
      data: response,
      requestID: requestID
    )
  }

  func perform(_ data: Data) async throws -> Data {
    try await transport.perform(data)
  }
}
