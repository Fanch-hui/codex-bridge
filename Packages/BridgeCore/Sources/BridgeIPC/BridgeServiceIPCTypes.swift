import BridgeMCP
import Foundation

public enum BridgeServiceIPCOperation: String, Codable, CaseIterable, Sendable {
  case status
  case getDirectConfiguration = "get_direct_configuration"
  case updateDirectConfiguration = "update_direct_configuration"
  case checkDirectCommand = "check_direct_command"
  case listProjects = "list_projects"
  case registerProject = "register_project"
  case removeProject = "remove_project"
  case confirmProjectRootChange = "confirm_project_root_change"
  case getProjectCommands = "get_project_commands"
  case updateProjectCommands = "update_project_commands"
  case setProjectCommandMode = "set_project_command_mode"
  case listProjectProgress = "list_project_progress"
  case getProjectProgress = "get_project_progress"
  case updateProjectPlan = "update_project_plan"
  case workbenchWorkspace = "workbench_workspace"
  case embeddedDSH = "embedded_dsh"
  case providerGateway = "provider_gateway"
  case getWorkbenchSettings = "get_workbench_settings"
  case setWorkbenchEnabled = "set_workbench_enabled"
  case setWorkbenchProject = "set_workbench_project"
  case setWorkbenchPermissionMode = "set_workbench_permission_mode"
  case getAgentCatalog = "get_agent_catalog"
  case connectAgentInstallation = "connect_agent_installation"
  case beginAgentSetup = "begin_agent_setup"
  case getAgentSetups = "get_agent_setups"
  case continueAgentSetup = "continue_agent_setup"
  case probeAgentSetupLogin = "probe_agent_setup_login"
  case cancelAgentSetup = "cancel_agent_setup"
  case registerAgentInstallation = "register_agent_installation"
  case reprobeAgentInstallation = "reprobe_agent_installation"
  case setAgentInstallationEnabled = "set_agent_installation_enabled"
  case removeAgentInstallation = "remove_agent_installation"
  case getCustomInstructions = "get_custom_instructions"
  case setCustomInstructions = "set_custom_instructions"
  case setCodexExecutablePath = "set_codex_executable_path"
  case listModels = "list_models"
  case getModelCatalog = "get_model_catalog"
  case getModelPreferences = "get_model_preferences"
  case setModelPreferences = "set_model_preferences"
  case setSupervisorEnabled = "set_supervisor_enabled"
  case listThreads = "list_threads"
  case listSkills = "list_skills"
  case skillHub = "skill_hub"
  case readThread = "read_thread"
  case listTasks = "list_tasks"
  case getTask = "get_task"
  case localTaskHistory = "local_task_history"
  case stopTask = "stop_task"
  case steerTask = "steer_task"
  case interruptTask = "interrupt_task"
  case deleteTask = "delete_task"
  case getTaskConversation = "get_task_conversation"
  case subscribeTaskConversation = "subscribe_task_conversation"
  case unsubscribeTaskConversation = "unsubscribe_task_conversation"
  case listApprovals = "list_approvals"
  case resolveApproval = "resolve_approval"
  case listDirectApprovals = "list_direct_approvals"
  case approveDirectApproval = "approve_direct_approval"
  case denyDirectApproval = "deny_direct_approval"
  case getDirectApprovalMode = "get_direct_approval_mode"
  case setDirectApprovalMode = "set_direct_approval_mode"
  case getTaskStartApprovalMode = "get_task_start_approval_mode"
  case setTaskStartApprovalMode = "set_task_start_approval_mode"
  case getProjectWriteConcurrency = "get_project_write_concurrency"
  case setProjectWriteConcurrency = "set_project_write_concurrency"
  case setExposureMode = "set_exposure_mode"
  case submitAgentTask = "submit_agent_task"
  case taskHandoff = "task_handoff"
  case listAgentModels = "list_agent_models"
  case getAgentModelDefault = "get_agent_model_default"
  case setAgentModelDefault = "set_agent_model_default"
  case setQoderRuntimeSettings = "set_qoder_runtime_settings"
  case manageAgentNativeSessionDirectory = "manage_agent_native_session_directory"
  case manageDeepSeekHarnessDesktop = "manage_deepseek_harness_desktop"
  case getAgentNativePermissionPolicy = "get_agent_native_permission_policy"
  case updateAgentNativePermissionPolicy = "update_agent_native_permission_policy"
  case getAgentPermissionRemediation = "get_agent_permission_remediation"
  case applyAgentPermissionRemediation = "apply_agent_permission_remediation"
  case listDeepSeekHarnessMCPServers = "list_deepseek_harness_mcp_servers"
  case saveDeepSeekHarnessMCPServer = "save_deepseek_harness_mcp_server"
  case deleteDeepSeekHarnessMCPServer = "delete_deepseek_harness_mcp_server"
  case listMCPClients = "list_mcp_clients"
  case setMCPClientEnabled = "set_mcp_client_enabled"
  case setMCPClientExposureMode = "set_mcp_client_exposure_mode"
  case exportMCPClientConfiguration = "export_mcp_client_configuration"
  case getLocalMCPConnection = "get_local_mcp_connection"
  case exportCodexGatewayCredential = "export_codex_gateway_credential"
  case getGeminiCloudStatus = "get_gemini_cloud_status"
  case configureGeminiCloud = "configure_gemini_cloud"
  case exportGeminiCloudConfiguration = "export_gemini_cloud_configuration"
  case rotateMCPClientCredential = "rotate_mcp_client_credential"
  case rotateLocalMCPEndpoint = "rotate_local_mcp_endpoint"
  case configureTunnel = "configure_tunnel"
  case setTunnelHTTPProxy = "set_tunnel_http_proxy"
  case connectTunnel = "connect_tunnel"
  case disconnectTunnel = "disconnect_tunnel"
  case clearTunnel = "clear_tunnel"
  case prepareAppUpdate = "prepare_app_update"
  case cancelAppUpdate = "cancel_app_update"
  case messageCenterSecret = "message_center_secret"
  case shutdownService = "shutdown_service"
  case shutdownServiceIfIdle = "shutdown_service_if_idle"
}

public struct BridgeServiceIPCRequest: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let requestID: String
  public let operation: BridgeServiceIPCOperation
  public let payload: Data?

  public init(
    requestID: String,
    operation: BridgeServiceIPCOperation,
    payload: Data? = nil,
    schemaVersion: Int = BridgeServiceIPC.schemaVersion
  ) {
    self.schemaVersion = schemaVersion
    self.requestID = requestID
    self.operation = operation
    self.payload = payload
  }

  private enum CodingKeys: String, CodingKey {
    case schemaVersion = "schema_version"
    case requestID = "request_id"
    case operation
    case payload
  }
}

public struct BridgeServiceIPCError: Codable, Equatable, Sendable {
  public let code: String
  public let message: String
  public let retryable: Bool
  public let owner: String?
  public let taskID: String?
  public let operationID: String?
  public let sessionID: String?
  public let diagnosticCode: String?

  public init(
    code: String,
    message: String,
    retryable: Bool = false,
    owner: String? = nil,
    taskID: String? = nil,
    operationID: String? = nil,
    sessionID: String? = nil,
    diagnosticCode: String? = nil
  ) {
    self.code = code
    self.message = message
    self.retryable = retryable
    self.owner = owner
    self.taskID = taskID
    self.operationID = operationID
    self.sessionID = sessionID
    self.diagnosticCode = diagnosticCode
  }

  private enum CodingKeys: String, CodingKey {
    case code
    case message
    case retryable
    case owner
    case taskID = "task_id"
    case operationID = "operation_id"
    case sessionID = "session_id"
    case diagnosticCode = "diagnostic_code"
  }
}

public struct BridgeServiceIPCResponse: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let requestID: String
  public let payload: Data?
  public let error: BridgeServiceIPCError?

  public init(
    requestID: String,
    payload: Data? = nil,
    error: BridgeServiceIPCError? = nil,
    schemaVersion: Int = BridgeServiceIPC.schemaVersion
  ) {
    self.schemaVersion = schemaVersion
    self.requestID = requestID
    self.payload = payload
    self.error = error
  }

  private enum CodingKeys: String, CodingKey {
    case schemaVersion = "schema_version"
    case requestID = "request_id"
    case payload
    case error
  }
}

public struct IPCMutationResponse: Codable, Equatable, Sendable {
  public let accepted: Bool

  public init(accepted: Bool = true) {
    self.accepted = accepted
  }
}

public struct IPCServiceShutdownResponse: Codable, Equatable, Sendable {
  public let processID: UInt32
  public let imagePath: String

  public init(processID: UInt32, imagePath: String = "") {
    self.processID = processID
    self.imagePath = imagePath
  }

  private enum CodingKeys: String, CodingKey {
    case processID = "process_id"
    case imagePath = "image_path"
  }
}

public struct IPCAppUpdateBlocker: Codable, Equatable, Sendable {
  public let kind: String
  public let id: String
  public let projectID: String?
  public let label: String

  public init(kind: String, id: String, projectID: String? = nil, label: String) {
    self.kind = kind
    self.id = id
    self.projectID = projectID
    self.label = label
  }

  private enum CodingKeys: String, CodingKey {
    case kind, id, label
    case projectID = "project_id"
  }
}

public struct IPCAppUpdatePreparationResponse: Codable, Equatable, Sendable {
  public let canInstall: Bool

  public let waitingReason: String?
  public let blockers: [IPCAppUpdateBlocker]?

  public init(
    canInstall: Bool, waitingReason: String? = nil, blockers: [IPCAppUpdateBlocker]? = nil
  ) {
    self.canInstall = canInstall
    self.waitingReason = waitingReason
    self.blockers = blockers
  }

  private enum CodingKeys: String, CodingKey {
    case canInstall = "can_install"
    case waitingReason = "waiting_reason"
    case blockers
  }
}

public struct IPCCustomInstructions: Codable, Equatable, Sendable {
  public let instructions: String

  public init(instructions: String) {
    self.instructions = instructions
  }
}

public struct IPCCodexExecutablePath: Codable, Equatable, Sendable {
  /// Absolute path to the Codex executable; absent or nil restores automatic
  /// discovery.
  public let path: String?

  public init(path: String? = nil) {
    self.path = path
  }
}
