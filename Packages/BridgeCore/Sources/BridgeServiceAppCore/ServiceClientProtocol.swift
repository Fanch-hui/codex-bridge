import BridgeIPC
import BridgeMCP
import Foundation

public protocol BridgeTaskConversationClient: Sendable {
  func taskConversation(_ request: IPCTaskConversationRequest) async throws
    -> IPCTaskConversationPage
  func subscribeTaskConversation(
    taskID: String,
    limit: Int
  ) async throws -> (IPCTaskConversationSubscription, AsyncStream<IPCTaskConversationPush>)
  func unsubscribeTaskConversation(taskID: String, subscriptionID: Int) async throws
}

public protocol BridgeServiceClientProtocol: BridgeTaskConversationClient, Sendable {
  func serviceChanges() async -> AsyncStream<Void>
  func directConfiguration() async throws -> IPCDirectConfiguration
  func updateDirectConfiguration(_ value: IPCDirectConfiguration) async throws
    -> IPCDirectConfiguration
  func checkDirectCommand(_ request: IPCDirectCommandCheckRequest) async throws
    -> IPCDirectCommandCheckResult

  func status() async throws -> IPCServiceStatusResponse
  func prepareAppUpdate() async throws -> Bool
  func prepareAppUpdateStatus() async throws -> IPCAppUpdatePreparationResponse
  func cancelAppUpdate() async throws
  func projects() async throws -> [MCPProjectSummary]
  func projectList() async throws -> IPCProjectListResponse
  func projectProgressList() async throws -> IPCProjectProgressListResponse
  func projectProgress(projectID: String) async throws -> BridgeProjectProgressDetail
  func updateProjectPlan(_ request: IPCProjectPlanUpdateRequest) async throws -> MCPProjectPlan
  func registerProject(_ request: IPCProjectRegistrationRequest) async throws -> MCPProjectDetail
  func confirmProjectRootChange(_ request: IPCProjectRootChangeRequest) async throws
  func projectCommands(projectID: String) async throws -> MCPProjectDetail
  func updateProjectCommands(
    projectID: String,
    commands: [IPCWorkspaceCommand],
    commandBlacklist: [IPCBlacklistRule]
  ) async throws -> MCPProjectDetail
  func setProjectCommandMode(projectID: String, commandMode: String) async throws
    -> MCPProjectDetail
  func workbenchWorkspace(_ request: IPCWorkbenchWorkspaceRequest) async throws
    -> IPCWorkbenchWorkspaceResponse
  func providerGateway(_ request: IPCProviderGatewayRequest) async throws
    -> IPCProviderGatewayResponse
  func skillHub(_ request: IPCSkillHubRequest) async throws -> IPCSkillHubResponse
  func embeddedDSH(_ request: IPCEmbeddedDSHRequest) async throws -> IPCEmbeddedDSHResponse
  func workbenchSettings() async throws -> IPCWorkbenchSettings
  func setWorkbenchEnabled(_ enabled: Bool) async throws -> IPCWorkbenchSettings
  func setWorkbenchProject(projectID: String?) async throws
  func setWorkbenchPermissionMode(_ mode: String) async throws
  func agentCatalog() async throws -> IPCAgentCatalogResponse
  func agentCatalog(forceRefresh: Bool) async throws -> IPCAgentCatalogResponse
  func beginAgentSetup(_ request: IPCAgentSetupRequest) async throws -> IPCAgentSetupState
  func agentSetups() async throws -> [IPCAgentSetupState]
  func continueAgentSetup(_ request: IPCAgentSetupContinueRequest) async throws
    -> IPCAgentSetupState
  func probeAgentSetupLogin(operationID: String) async throws -> IPCAgentSetupState
  func cancelAgentSetup(operationID: String) async throws -> IPCAgentSetupState
  func registerAgentInstallation(
    _ request: IPCAgentRegistrationRequest
  ) async throws -> IPCAgentInstallationSummary
  func connectAgentInstallation(
    providerID: String,
    baseURL: String?,
    apiKey: String?
  ) async throws -> IPCAgentInstallationSummary
  func connectAgentInstallation(
    providerID: String,
    baseURL: String?,
    apiKey: String?,
    alwaysProceedConfirmed: Bool
  ) async throws -> IPCAgentInstallationSummary
  func connectAgentInstallation(
    providerID: String,
    baseURL: String?,
    apiKey: String?,
    alwaysProceedConfirmed: Bool,
    qoderDistribution: String?
  ) async throws -> IPCAgentInstallationSummary
  func connectAgentInstallation(
    providerID: String,
    baseURL: String?,
    apiKey: String?,
    alwaysProceedConfirmed: Bool,
    qoderDistribution: String?,
    installationID: String?
  ) async throws -> IPCAgentInstallationSummary
  func connectAgentInstallation(
    providerID: String, baseURL: String?, apiKey: String?,
    alwaysProceedConfirmed: Bool, qoderDistribution: String?, installationID: String?,
    inferenceProtocol: String?, catalogBaseURL: String?
  ) async throws -> IPCAgentInstallationSummary
  func reprobeAgentInstallation(
    installationID: String,
    acceptReplacement: Bool
  ) async throws -> IPCAgentInstallationSummary
  func setAgentInstallationEnabled(
    installationID: String,
    enabled: Bool
  ) async throws -> IPCAgentInstallationSummary
  func removeAgentInstallation(installationID: String) async throws
  func submitAgentTask(_ request: IPCAgentSubmitRequest) async throws -> IPCAgentSubmitResponse
  func taskHandoff(_ request: MCPTaskHandoffRequest) async throws -> MCPTaskHandoffPreview
  func agentModels(installationID: String) async throws -> IPCAgentModelsResponse
  func agentModels(
    installationID: String,
    projectID: String?
  ) async throws -> IPCAgentModelsResponse
  func agentModels(
    installationID: String,
    projectID: String?,
    modelID: String?
  ) async throws -> IPCAgentModelsResponse
  func agentModels(
    installationID: String,
    projectID: String?,
    modelID: String?,
    useStoredDefault: Bool
  ) async throws -> IPCAgentModelsResponse
  func agentModels(
    installationID: String,
    projectID: String?,
    modelID: String?,
    useStoredDefault: Bool,
    forceRefresh: Bool
  ) async throws -> IPCAgentModelsResponse
  func manageAgentNativeSessionDirectory(
    _ request: MCPNativeSessionDirectoryRequest
  ) async throws -> MCPNativeSessionDirectoryResponse
  func manageDeepSeekHarnessDesktop(_ request: DeepSeekHarnessDesktopRequest) async throws
    -> DeepSeekHarnessDesktopState
  func connectAgentInstallation(_ request: IPCAgentConnectRequest) async throws
    -> IPCAgentInstallationSummary
  func agentModelDefault() async throws -> IPCAgentModelDefaultResponse
  func agentModelDefault(providerID: String) async throws -> IPCAgentModelDefaultResponse
  func setAgentModelDefault(_ model: String?) async throws
  func setOpenCodeDefaults(
    model: String?,
    permissionMode: String?,
    effort: String?
  ) async throws -> IPCAgentModelDefaultResponse
  func setAgentDefaults(
    providerID: String,
    model: String?,
    permissionMode: String?,
    effort: String?
  ) async throws -> IPCAgentModelDefaultResponse
  func setQoderRuntimeSettings(
    _ request: IPCAgentQoderRuntimeSettingsRequest
  ) async throws -> IPCAgentQoderRuntimeSettingsRequest
  func agentNativePermissionPolicy(
    installationID: String
  ) async throws -> IPCAgentNativePermissionPolicyResponse
  func updateAgentNativePermissionPolicy(
    _ request: IPCAgentNativePermissionMutationRequest
  ) async throws -> IPCAgentNativePermissionPolicyResponse
  func agentPermissionRemediation(
    _ request: IPCAgentPermissionRemediationRequest
  ) async throws -> IPCAgentPermissionRemediationResponse
  func applyAgentPermissionRemediation(
    _ request: IPCAgentPermissionRemediationApplyRequest
  ) async throws -> IPCAgentNativePermissionPolicyResponse
  func customInstructions() async throws -> String
  func setCustomInstructions(_ instructions: String) async throws
  func setCodexExecutablePath(_ path: String?) async throws -> IPCServiceStatusResponse
  func removeProject(projectID: String) async throws
  func models() async throws -> MCPModelList
  func modelCatalog() async throws -> IPCModelCatalogResponse
  func modelCatalog(forceRefresh: Bool) async throws -> IPCModelCatalogResponse
  func modelPreferences() async throws -> IPCModelPreferences
  func setModelPreferences(_ preferences: IPCModelPreferences) async throws
  func threads(_ request: IPCThreadListRequest) async throws -> MCPThreadPage
  func skills(projectID: String) async throws -> MCPServiceSkillList
  func readThread(_ request: IPCThreadReadRequest) async throws -> MCPThreadReadPage
  func tasks(_ request: IPCTaskListRequest) async throws -> [MCPServiceTaskSnapshot]
  func task(_ request: IPCTaskRequest) async throws -> MCPServiceTaskSnapshot
  func localTaskHistory(_ request: IPCTaskRequest) async throws -> MCPServiceTaskSnapshot
  func stopTask(taskID: String) async throws
  func steerTask(
    taskID: String,
    expectedTurnID: String,
    input: String,
    mode: MCPTaskSteerMode
  ) async throws -> MCPServiceTaskMutationReceipt
  func interruptTask(
    taskID: String,
    expectedTurnID: String
  ) async throws -> MCPServiceTaskMutationReceipt
  func deleteTask(taskID: String) async throws
  func approvals(taskID: String?) async throws -> [IPCApprovalSummary]
  func resolveApproval(_ request: IPCApprovalResolutionRequest) async throws
  func pendingDirectApprovals() async throws -> [IPCPendingDirectApproval]
  func approveDirectApproval(approvalID: String) async throws -> Bool
  func denyDirectApproval(approvalID: String) async throws -> Bool
  func directApprovalMode() async throws -> String
  func setDirectApprovalMode(_ mode: String) async throws
  func taskStartApprovalMode() async throws -> String
  func setTaskStartApprovalMode(_ mode: String) async throws
  func projectWriteConcurrency() async throws -> Int
  func setProjectWriteConcurrency(_ limit: Int) async throws
  func setExposureMode(_ mode: MCPServiceExposureMode) async throws
  func geminiCloudStatus() async throws -> IPCGeminiCloudStatus
  func configureGeminiCloud(_ value: IPCGeminiCloudConfiguration) async throws
    -> IPCGeminiCloudStatus
  func exportGeminiCloudConfiguration(kind: IPCGeminiCloudExportKind) async throws -> String
  func mcpClients() async throws -> [IPCMCPClientStatus]
  func deepSeekHarnessMCPServers() async throws -> IPCDeepSeekHarnessMCPListResponse
  func deepSeekHarnessMCPServers(scope: String?) async throws -> IPCDeepSeekHarnessMCPListResponse
  func saveDeepSeekHarnessMCPServer(
    _ request: IPCDeepSeekHarnessMCPServerInput
  ) async throws -> IPCDeepSeekHarnessMCPServerSummary
  func deleteDeepSeekHarnessMCPServer(id: String) async throws
  func deleteDeepSeekHarnessMCPServer(id: String, scope: String?) async throws
  func setMCPClientEnabled(clientID: String, enabled: Bool) async throws
  func setMCPClientExposureMode(clientID: String, mode: MCPServiceExposureMode) async throws
  func exportMCPClientConfiguration(clientID: String) async throws -> String
  func rotateMCPClientCredential(clientID: String) async throws
  func rotateLocalMCPEndpoint() async throws -> String
  func configureTunnel(_ request: IPCTunnelConfigurationRequest) async throws -> IPCTunnelStatus
  func setTunnelHTTPProxy(_ request: IPCTunnelHTTPProxyRequest) async throws -> IPCTunnelStatus
  func connectTunnel() async throws -> IPCTunnelStatus
  func disconnectTunnel() async throws
  func clearTunnel() async throws
  func messageCenterSecret(_ request: IPCMessageCenterSecretRequest) async throws
    -> IPCMessageCenterSecretResponse
  func close() async
}

extension BridgeServiceClient: BridgeServiceClientProtocol {
  public func close() async {
    invalidate()
  }
}

extension BridgeServiceClientProtocol {
  public func projectProgressList() async throws -> IPCProjectProgressListResponse {
    throw BridgeServiceClientError.serviceRestartRequired
  }

  public func projectProgress(projectID: String) async throws -> BridgeProjectProgressDetail {
    throw BridgeServiceClientError.serviceRestartRequired
  }

  public func updateProjectPlan(_ request: IPCProjectPlanUpdateRequest) async throws
    -> MCPProjectPlan
  {
    throw BridgeServiceClientError.serviceRestartRequired
  }

  public func confirmProjectRootChange(_ request: IPCProjectRootChangeRequest) async throws {
    throw BridgeServiceClientError.serviceRestartRequired
  }

  public func messageCenterSecret(_ request: IPCMessageCenterSecretRequest) async throws
    -> IPCMessageCenterSecretResponse
  {
    throw BridgeServiceClientError.serviceRestartRequired
  }
  public func workbenchSettings() async throws -> IPCWorkbenchSettings {
    throw BridgeServiceClientError.serviceRestartRequired
  }

  public func setWorkbenchEnabled(_ enabled: Bool) async throws -> IPCWorkbenchSettings {
    throw BridgeServiceClientError.serviceRestartRequired
  }

  public func projectList() async throws -> IPCProjectListResponse {
    IPCProjectListResponse(projects: try await projects())
  }

  public func connectAgentInstallation(_ request: IPCAgentConnectRequest) async throws
    -> IPCAgentInstallationSummary
  {
    guard request.connectionMode == nil || request.connectionMode == "acp" else {
      throw BridgeServiceClientError.unavailable
    }
    return try await connectAgentInstallation(
      providerID: request.providerID,
      baseURL: request.baseURL, apiKey: request.apiKey,
      alwaysProceedConfirmed: request.alwaysProceedConfirmed,
      qoderDistribution: request.qoderDistribution, installationID: request.installationID,
      inferenceProtocol: request.inferenceProtocol, catalogBaseURL: request.catalogBaseURL)
  }
  public func manageDeepSeekHarnessDesktop(_: DeepSeekHarnessDesktopRequest) async throws
    -> DeepSeekHarnessDesktopState
  {
    throw BridgeServiceClientError.unavailable
  }
  public func manageAgentNativeSessionDirectory(
    _: MCPNativeSessionDirectoryRequest
  ) async throws -> MCPNativeSessionDirectoryResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func taskHandoff(_ request: MCPTaskHandoffRequest) async throws -> MCPTaskHandoffPreview {
    throw BridgeServiceClientError.serviceRestartRequired
  }

  public func serviceChanges() async -> AsyncStream<Void> {
    AsyncStream { $0.finish() }
  }
  public func prepareAppUpdate() async throws -> Bool {
    throw BridgeServiceClientError.serviceRestartRequired
  }

  public func prepareAppUpdateStatus() async throws -> IPCAppUpdatePreparationResponse {
    IPCAppUpdatePreparationResponse(canInstall: try await prepareAppUpdate())
  }

  public func cancelAppUpdate() async throws {
    throw BridgeServiceClientError.serviceRestartRequired
  }

  public func directConfiguration() async throws -> IPCDirectConfiguration {
    throw BridgeServiceClientError.unavailable
  }
  public func updateDirectConfiguration(_ value: IPCDirectConfiguration) async throws
    -> IPCDirectConfiguration
  { throw BridgeServiceClientError.unavailable }
  public func checkDirectCommand(_ request: IPCDirectCommandCheckRequest) async throws
    -> IPCDirectCommandCheckResult
  { throw BridgeServiceClientError.serviceRestartRequired }

  public func modelCatalog(forceRefresh: Bool) async throws -> IPCModelCatalogResponse {
    guard !forceRefresh else { throw BridgeServiceClientError.unavailable }
    return try await modelCatalog()
  }

  public func agentNativePermissionPolicy(
    installationID _: String
  ) async throws -> IPCAgentNativePermissionPolicyResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func updateAgentNativePermissionPolicy(
    _: IPCAgentNativePermissionMutationRequest
  ) async throws -> IPCAgentNativePermissionPolicyResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func agentPermissionRemediation(
    _: IPCAgentPermissionRemediationRequest
  ) async throws -> IPCAgentPermissionRemediationResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func applyAgentPermissionRemediation(
    _: IPCAgentPermissionRemediationApplyRequest
  ) async throws -> IPCAgentNativePermissionPolicyResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func agentCatalog(forceRefresh: Bool) async throws -> IPCAgentCatalogResponse {
    guard !forceRefresh else { throw BridgeServiceClientError.unavailable }
    return try await agentCatalog()
  }

  public func agentCatalog() async throws -> IPCAgentCatalogResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func registerAgentInstallation(
    _ request: IPCAgentRegistrationRequest
  ) async throws -> IPCAgentInstallationSummary {
    throw BridgeServiceClientError.unavailable
  }

  public func connectAgentInstallation(
    providerID _: String,
    baseURL _: String?,
    apiKey _: String?
  ) async throws -> IPCAgentInstallationSummary {
    throw BridgeServiceClientError.unavailable
  }

  public func connectAgentInstallation(
    providerID: String,
    baseURL: String?,
    apiKey: String?,
    alwaysProceedConfirmed: Bool
  ) async throws -> IPCAgentInstallationSummary {
    guard !alwaysProceedConfirmed else { throw BridgeServiceClientError.unavailable }
    return try await connectAgentInstallation(
      providerID: providerID,
      baseURL: baseURL,
      apiKey: apiKey
    )
  }

  public func connectAgentInstallation(
    providerID: String,
    baseURL: String?,
    apiKey: String?,
    alwaysProceedConfirmed: Bool,
    qoderDistribution: String?
  ) async throws -> IPCAgentInstallationSummary {
    guard qoderDistribution == nil else { throw BridgeServiceClientError.unavailable }
    return try await connectAgentInstallation(
      providerID: providerID,
      baseURL: baseURL,
      apiKey: apiKey,
      alwaysProceedConfirmed: alwaysProceedConfirmed,
      qoderDistribution: qoderDistribution,
      installationID: nil
    )
  }

  public func connectAgentInstallation(
    providerID: String,
    baseURL: String?,
    apiKey: String?,
    alwaysProceedConfirmed: Bool,
    qoderDistribution: String?,
    installationID: String?
  ) async throws -> IPCAgentInstallationSummary {
    guard qoderDistribution == nil, installationID == nil else {
      throw BridgeServiceClientError.unavailable
    }
    return try await connectAgentInstallation(
      providerID: providerID,
      baseURL: baseURL,
      apiKey: apiKey,
      alwaysProceedConfirmed: alwaysProceedConfirmed
    )
  }

  public func reprobeAgentInstallation(
    installationID: String,
    acceptReplacement: Bool
  ) async throws -> IPCAgentInstallationSummary {
    throw BridgeServiceClientError.unavailable
  }

  public func setAgentInstallationEnabled(
    installationID: String,
    enabled: Bool
  ) async throws -> IPCAgentInstallationSummary {
    throw BridgeServiceClientError.unavailable
  }

  public func removeAgentInstallation(installationID: String) async throws {
    throw BridgeServiceClientError.unavailable
  }

  public func submitAgentTask(
    _ request: IPCAgentSubmitRequest
  ) async throws -> IPCAgentSubmitResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func steerTask(
    taskID _: String,
    expectedTurnID _: String,
    input _: String,
    mode _: MCPTaskSteerMode
  ) async throws -> MCPServiceTaskMutationReceipt {
    throw BridgeServiceClientError.unavailable
  }

  public func interruptTask(
    taskID _: String,
    expectedTurnID _: String
  ) async throws -> MCPServiceTaskMutationReceipt {
    throw BridgeServiceClientError.unavailable
  }

  public func agentModels(installationID: String) async throws -> IPCAgentModelsResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func agentModels(
    installationID: String,
    projectID: String?
  ) async throws -> IPCAgentModelsResponse {
    guard projectID == nil else { throw BridgeServiceClientError.unavailable }
    return try await agentModels(installationID: installationID)
  }

  public func agentModels(
    installationID: String,
    projectID: String?,
    modelID: String?
  ) async throws -> IPCAgentModelsResponse {
    guard modelID == nil else { throw BridgeServiceClientError.unavailable }
    return try await agentModels(installationID: installationID, projectID: projectID)
  }

  public func agentModels(
    installationID: String,
    projectID: String?,
    modelID: String?,
    useStoredDefault: Bool
  ) async throws -> IPCAgentModelsResponse {
    guard useStoredDefault else { throw BridgeServiceClientError.unavailable }
    return try await agentModels(
      installationID: installationID,
      projectID: projectID,
      modelID: modelID
    )
  }

  public func agentModels(
    installationID: String,
    projectID: String?,
    modelID: String?,
    useStoredDefault: Bool,
    forceRefresh: Bool
  ) async throws -> IPCAgentModelsResponse {
    guard !forceRefresh else { throw BridgeServiceClientError.unavailable }
    return try await agentModels(
      installationID: installationID,
      projectID: projectID,
      modelID: modelID,
      useStoredDefault: useStoredDefault
    )
  }

  public func agentModelDefault() async throws -> IPCAgentModelDefaultResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func agentModelDefault(providerID: String) async throws -> IPCAgentModelDefaultResponse {
    guard providerID == "opencode" else { throw BridgeServiceClientError.unavailable }
    return try await agentModelDefault()
  }

  public func setAgentModelDefault(_: String?) async throws {
    throw BridgeServiceClientError.unavailable
  }

  public func setOpenCodeDefaults(
    model _: String?,
    permissionMode _: String?,
    effort _: String?
  ) async throws -> IPCAgentModelDefaultResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func setAgentDefaults(
    providerID: String,
    model: String?,
    permissionMode: String?,
    effort: String?
  ) async throws -> IPCAgentModelDefaultResponse {
    guard providerID == "opencode" else { throw BridgeServiceClientError.unavailable }
    return try await setOpenCodeDefaults(
      model: model,
      permissionMode: permissionMode,
      effort: effort
    )
  }

  public func setQoderRuntimeSettings(
    _: IPCAgentQoderRuntimeSettingsRequest
  ) async throws -> IPCAgentQoderRuntimeSettingsRequest {
    throw BridgeServiceClientError.unavailable
  }

  public func customInstructions() async throws -> String {
    throw BridgeServiceClientError.unavailable
  }

  public func setCustomInstructions(_ instructions: String) async throws {
    throw BridgeServiceClientError.unavailable
  }

  public func setCodexExecutablePath(_ path: String?) async throws -> IPCServiceStatusResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func mcpClients() async throws -> [IPCMCPClientStatus] {
    throw BridgeServiceClientError.unavailable
  }

  public func deepSeekHarnessMCPServers() async throws -> IPCDeepSeekHarnessMCPListResponse {
    throw BridgeServiceClientError.unavailable
  }

  public func deepSeekHarnessMCPServers(scope: String?) async throws
    -> IPCDeepSeekHarnessMCPListResponse
  {
    guard scope == nil else { throw BridgeServiceClientError.unavailable }
    return try await deepSeekHarnessMCPServers()
  }

  public func saveDeepSeekHarnessMCPServer(
    _: IPCDeepSeekHarnessMCPServerInput
  ) async throws -> IPCDeepSeekHarnessMCPServerSummary {
    throw BridgeServiceClientError.unavailable
  }

  public func deleteDeepSeekHarnessMCPServer(id _: String) async throws {
    throw BridgeServiceClientError.unavailable
  }

  public func deleteDeepSeekHarnessMCPServer(id: String, scope: String?) async throws {
    guard scope == nil else { throw BridgeServiceClientError.unavailable }
    try await deleteDeepSeekHarnessMCPServer(id: id)
  }

  public func setMCPClientEnabled(clientID: String, enabled: Bool) async throws {
    throw BridgeServiceClientError.unavailable
  }

  public func setMCPClientExposureMode(
    clientID: String,
    mode: MCPServiceExposureMode
  ) async throws {
    throw BridgeServiceClientError.unavailable
  }

  public func exportMCPClientConfiguration(clientID: String) async throws -> String {
    throw BridgeServiceClientError.unavailable
  }

  public func rotateMCPClientCredential(clientID: String) async throws {
    throw BridgeServiceClientError.unavailable
  }

  public func rotateLocalMCPEndpoint() async throws -> String {
    throw BridgeServiceClientError.unavailable
  }
}
