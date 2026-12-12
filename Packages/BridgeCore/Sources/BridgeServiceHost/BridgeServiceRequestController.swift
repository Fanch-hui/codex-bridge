import BridgeIPC
import BridgeSecurity
import BridgeServiceCore
import Foundation

/// Transport-neutral request controller for the background service. Both the
/// macOS XPC exporter and the Windows named pipe listener dispatch decoded
/// request payloads through this type.
public final class BridgeServiceRequestController: @unchecked Sendable {
  let composition: ServiceComposition
  let admission: XPCRequestAdmission
  let longPollAdmission: XPCRequestAdmission?
  let streamSink: (any ServiceStreamSink)?
  let streams = StreamRegistry()
  let conversationStreamGate = AsyncMutex()
  var streamingStopped = false
  var stateChangeForwarder: Task<Void, Never>?

  public init(
    composition: ServiceComposition,
    streamSink: (any ServiceStreamSink)? = nil,
    maximumConcurrentRequests: Int = 8
  ) {
    precondition(maximumConcurrentRequests > 0)
    self.composition = composition
    self.streamSink = streamSink
    self.admission = XPCRequestAdmission(
      maximumConcurrent: maximumConcurrentRequests
    )
    // Keep 20-second long-polls off the regular request pool unless the caller
    // explicitly constrained the controller to a single concurrent request.
    self.longPollAdmission =
      maximumConcurrentRequests > 1 ? XPCRequestAdmission(maximumConcurrent: 8) : nil
  }

  public func stopStreaming() {
    Task { [self] in
      await stopStreamingAsync()
    }
  }

  func stopStreamingAsync() async {
    await conversationStreamGate.acquire()
    defer { conversationStreamGate.release() }
    guard !streamingStopped else { return }
    streamingStopped = true
    stateChangeForwarder?.cancel()
    stateChangeForwarder = nil
    let active = streams.takeAll()
    for (taskID, registration) in active {
      registration.forwarder.cancel()
      await composition.application.serviceUnsubscribeConversation(
        taskID: taskID,
        subscriptionID: registration.subscriptionID
      )
    }
  }

  /// Decodes one encoded request payload and returns the encoded response.
  func dispatch(_ request: Data) async -> Data {
    let decoded: BridgeServiceIPCRequest
    do {
      decoded = try BridgeServiceIPCCodec.decodeRequest(request)
    } catch {
      return Self.fallbackFailure(
        requestID: "invalid",
        code: "invalid_request",
        message: "The XPC request is invalid."
      )
    }
    let kind = Self.requestKind(decoded)
    let gate = kind == .longPoll ? (longPollAdmission ?? admission) : admission
    guard await gate.acquire(background: kind == .background) else {
      return Self.fallbackFailure(
        requestID: decoded.requestID,
        code: "busy",
        message: "The service is busy.",
        retryable: true
      )
    }
    defer { gate.release() }
    if Task.isCancelled {
      return Self.fallbackFailure(
        requestID: decoded.requestID, code: "busy",
        message: "The service request was cancelled.", retryable: true)
    }
    return await handle(decoded)
  }

  enum RequestKind { case interactive, background, longPoll }

  // Cold model and workbench reads can all wait for the same runtime bootstrap.
  // Include those reads in the existing background budget, reserving two slots
  // for user actions, status and cancellation without raising the service limit.
  static func requestKind(_ request: BridgeServiceIPCRequest) -> RequestKind {
    switch request.operation {
    case .listModels, .getModelCatalog, .listAgentModels, .getAgentModelDefault,
      .getAgentCatalog, .listThreads, .listSkills, .getProjectProgress:
      return .background
    case .embeddedDSH:
      let payload = try? BridgeServiceIPCCodec.payload(IPCEmbeddedDSHRequest.self, from: request)
      switch payload?.action {
      case "events", "client.stream.poll": return .longPoll
      case "status", "models.list", "session.list", "session.history", "session.queue",
        "auth.status", "commands.list", "skills.list", "permissions.get", "pending.list",
        "orchestrator.settings.get", "workspace.recovery.list", "subagents.list":
        return .background
      default: return .interactive
      }
    case .providerGateway:
      let payload = try? BridgeServiceIPCCodec.payload(
        IPCProviderGatewayRequest.self, from: request)
      switch payload?.action {
      case "status", "plugins.catalog", "plugins.checkUpdate", "plugins.usage",
        "plugins.authMethods":
        return .background
      default: return .interactive
      }
    default:
      return .interactive
    }
  }

  private func handle(_ request: BridgeServiceIPCRequest) async -> Data {
    do {
      return try await handleOperation(request)
    } catch {
      let mapped = Self.map(error)
      return Self.fallbackFailure(
        requestID: request.requestID,
        code: mapped.code,
        message: mapped.message,
        retryable: mapped.retryable,
        diagnosticCode: mapped.diagnosticCode
      )
    }
  }

  func handleOperation(_ request: BridgeServiceIPCRequest) async throws -> Data {
    switch request.operation {
    case .localTaskHistory:
      let payload = try BridgeServiceIPCCodec.payload(IPCTaskRequest.self, from: request)
      let result = try await composition.application.serviceLocalTaskHistory(
        taskID: payload.taskID, recentEventLimit: payload.recentEventLimit,
        deadline: Self.deadline())
      return try BridgeServiceIPCCodec.success(requestID: request.requestID, payload: result)
    case .getDirectConfiguration, .updateDirectConfiguration:
      return try await handleDirectConfiguration(request)
    case .checkDirectCommand:
      return try await handleCheckDirectCommand(request)
    case .status:
      await startStateChanges()
      return try await handleStatus(request)
    case .listProjects:
      return try await handleListProjects(request)
    case .registerProject:
      return try await handleRegisterProject(request)
    case .removeProject:
      return try await handleRemoveProject(request)
    case .confirmProjectRootChange:
      return try await handleConfirmProjectRootChange(request)
    case .getProjectCommands:
      return try await handleGetProjectCommands(request)
    case .listProjectProgress:
      return try await handleListProjectProgress(request)
    case .getProjectProgress:
      return try await handleGetProjectProgress(request)
    case .updateProjectPlan:
      return try await handleUpdateProjectPlan(request)
    case .updateProjectCommands:
      return try await handleUpdateProjectCommands(request)
    case .setProjectCommandMode:
      return try await handleSetProjectCommandMode(request)
    case .workbenchWorkspace:
      return try await handleWorkbenchWorkspace(request)
    case .providerGateway:
      let payload = try BridgeServiceIPCCodec.payload(IPCProviderGatewayRequest.self, from: request)
      let result = try await composition.providerGatewayRequest(payload)
      return try BridgeServiceIPCCodec.success(requestID: request.requestID, payload: result)
    case .skillHub:
      return try await handleSkillHub(request)
    case .embeddedDSH:
      return try await handleEmbeddedDSH(request)
    case .getWorkbenchSettings, .setWorkbenchEnabled:
      return try await handleWorkbenchSettings(request)
    case .setWorkbenchProject:
      return try await handleSetWorkbenchProject(request)
    case .setWorkbenchPermissionMode:
      return try await handleSetWorkbenchPermissionMode(request)
    case .getAgentCatalog:
      return try await handleGetAgentCatalog(request)
    case .beginAgentSetup, .getAgentSetups, .continueAgentSetup, .probeAgentSetupLogin,
      .cancelAgentSetup:
      return try await handleAgentSetup(request)
    case .connectAgentInstallation:
      return try await handleConnectAgentInstallation(request)
    case .registerAgentInstallation:
      return try await handleRegisterAgentInstallation(request)
    case .reprobeAgentInstallation:
      return try await handleReprobeAgentInstallation(request)
    case .setAgentInstallationEnabled:
      return try await handleSetAgentInstallationEnabled(request)
    case .removeAgentInstallation:
      return try await handleRemoveAgentInstallation(request)
    case .getCustomInstructions:
      return try await handleGetCustomInstructions(request)
    case .setCustomInstructions:
      return try await handleSetCustomInstructions(request)
    case .setCodexExecutablePath:
      return try await handleSetCodexExecutablePath(request)
    case .listModels:
      return try await handleListModels(request)
    case .getModelCatalog:
      return try await handleGetModelCatalog(request)
    case .getModelPreferences:
      return try await handleGetModelPreferences(request)
    case .setModelPreferences:
      return try await handleSetModelPreferences(request)
    case .setSupervisorEnabled:
      return try await handleSetSupervisorEnabled(request)
    case .listThreads:
      return try await handleListThreads(request)
    case .listSkills:
      return try await handleListSkills(request)
    case .readThread:
      return try await handleReadThread(request)
    case .listTasks:
      return try await handleListTasks(request)
    case .getTask:
      return try await handleGetTask(request)
    case .stopTask:
      return try await handleStopTask(request)
    case .steerTask:
      return try await handleSteerTask(request)
    case .interruptTask:
      return try await handleInterruptTask(request)
    case .deleteTask:
      return try await handleDeleteTask(request)
    case .getTaskConversation:
      return try await handleGetTaskConversation(request)
    case .subscribeTaskConversation:
      return try await handleSubscribeTaskConversation(request)
    case .unsubscribeTaskConversation:
      return try await handleUnsubscribeTaskConversation(request)
    case .listApprovals:
      return try await handleListApprovals(request)
    case .resolveApproval:
      return try await handleResolveApproval(request)
    case .listDirectApprovals:
      return try await handleListDirectApprovals(request)
    case .approveDirectApproval:
      return try await handleApproveDirectApproval(request)
    case .denyDirectApproval:
      return try await handleDenyDirectApproval(request)
    case .getDirectApprovalMode:
      return try await handleGetDirectApprovalMode(request)
    case .setDirectApprovalMode:
      return try await handleSetDirectApprovalMode(request)
    case .getTaskStartApprovalMode:
      return try await handleGetTaskStartApprovalMode(request)
    case .setTaskStartApprovalMode:
      return try await handleSetTaskStartApprovalMode(request)
    case .getProjectWriteConcurrency:
      return try await handleGetProjectWriteConcurrency(request)
    case .setProjectWriteConcurrency:
      return try await handleSetProjectWriteConcurrency(request)
    case .submitAgentTask:
      return try await handleSubmitAgentTask(request)
    case .taskHandoff:
      return try await handleTaskHandoff(request)
    case .listAgentModels:
      return try await handleListAgentModels(request)
    case .getAgentModelDefault:
      return try await handleGetAgentModelDefault(request)
    case .setAgentModelDefault:
      return try await handleSetAgentModelDefault(request)
    case .setQoderRuntimeSettings:
      return try await handleSetQoderRuntimeSettings(request)
    case .manageAgentNativeSessionDirectory:
      return try await handleManageAgentNativeSessionDirectory(request)
    case .manageDeepSeekHarnessDesktop:
      return try await handleManageDeepSeekHarnessDesktop(request)
    case .getAgentNativePermissionPolicy:
      return try await handleGetAgentNativePermissionPolicy(request)
    case .updateAgentNativePermissionPolicy:
      return try await handleUpdateAgentNativePermissionPolicy(request)
    case .getAgentPermissionRemediation:
      return try await handleGetAgentPermissionRemediation(request)
    case .applyAgentPermissionRemediation:
      return try await handleApplyAgentPermissionRemediation(request)
    case .listDeepSeekHarnessMCPServers:
      return try await handleListDeepSeekHarnessMCPServers(request)
    case .saveDeepSeekHarnessMCPServer:
      return try await handleSaveDeepSeekHarnessMCPServer(request)
    case .deleteDeepSeekHarnessMCPServer:
      return try await handleDeleteDeepSeekHarnessMCPServer(request)
    case .setExposureMode:
      return try await handleSetExposureMode(request)
    case .listMCPClients:
      return try await handleListMCPClients(request)
    case .setMCPClientEnabled:
      return try await handleSetMCPClientEnabled(request)
    case .setMCPClientExposureMode:
      return try await handleSetMCPClientExposureMode(request)
    case .exportMCPClientConfiguration:
      return try await handleExportMCPClientConfiguration(request)
    case .getLocalMCPConnection:
      return try await handleGetLocalMCPConnection(request)
    case .exportCodexGatewayCredential:
      return try await handleExportCodexGatewayCredential(request)
    case .getGeminiCloudStatus, .configureGeminiCloud, .exportGeminiCloudConfiguration:
      return try await handleGeminiCloud(request)
    case .rotateMCPClientCredential:
      return try await handleRotateMCPClientCredential(request)
    case .rotateLocalMCPEndpoint:
      return try await handleRotateLocalMCPEndpoint(request)
    case .configureTunnel:
      return try await handleConfigureTunnel(request)
    case .setTunnelHTTPProxy:
      return try await handleSetTunnelHTTPProxy(request)
    case .connectTunnel:
      return try await handleConnectTunnel(request)
    case .disconnectTunnel:
      return try await handleDisconnectTunnel(request)
    case .clearTunnel:
      return try await handleClearTunnel(request)
    case .prepareAppUpdate:
      return try await handlePrepareAppUpdate(request)
    case .cancelAppUpdate:
      return try await handleCancelAppUpdate(request)
    case .messageCenterSecret:
      return try handleMessageCenterSecret(request)
    case .shutdownServiceIfIdle:
      #if os(Linux)
        return try await handleShutdownServiceIfIdle(request)
      #else
        return try BridgeServiceIPCCodec.failure(
          requestID: request.requestID,
          error: .init(
            code: "unsupported_operation",
            message: "Conditional service shutdown is unavailable on this platform."
          )
        )
      #endif
    case .shutdownService:
      #if os(Windows) || os(Linux)
        return try handleShutdownService(request)
      #else
        return try BridgeServiceIPCCodec.failure(
          requestID: request.requestID,
          error: .init(
            code: "unsupported_operation",
            message: "Service shutdown is unavailable on this platform."
          )
        )
      #endif
    }
  }

  private func handleMessageCenterSecret(_ request: BridgeServiceIPCRequest) throws -> Data {
    let payload = try BridgeServiceIPCCodec.payload(
      IPCMessageCenterSecretRequest.self, from: request)
    guard payload.reference.hasPrefix("message-center-feedback.") else {
      throw ServiceStoreError.invalidArgument("message_center.secret_reference")
    }
    let reference = try SecretReference(validating: payload.reference)
    switch payload.action {
    case "load":
      do {
        let data = try composition.secretStore.load(reference)
        guard let value = String(data: data, encoding: .utf8), !value.isEmpty else {
          throw SecretStoreError.invalidStoredValue
        }
        return try BridgeServiceIPCCodec.success(
          requestID: request.requestID, payload: IPCMessageCenterSecretResponse(value: value))
      } catch SecretStoreError.notFound {
        return try BridgeServiceIPCCodec.success(
          requestID: request.requestID, payload: IPCMessageCenterSecretResponse(value: nil))
      }
    case "store":
      guard let value = payload.value, !value.isEmpty, value.utf8.count <= 1_024 else {
        throw ServiceStoreError.invalidArgument("message_center.secret_value")
      }
      try composition.secretStore.store(Data(value.utf8), for: reference)
      return try BridgeServiceIPCCodec.success(
        requestID: request.requestID, payload: IPCMessageCenterSecretResponse(value: nil))
    case "remove":
      do { try composition.secretStore.remove(reference) } catch SecretStoreError.notFound {}
      return try BridgeServiceIPCCodec.success(
        requestID: request.requestID, payload: IPCMessageCenterSecretResponse(value: nil))
    default:
      throw ServiceStoreError.invalidArgument("message_center.secret_action")
    }
  }

}
