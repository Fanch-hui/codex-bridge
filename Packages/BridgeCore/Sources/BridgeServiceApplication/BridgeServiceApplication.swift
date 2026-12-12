import BridgeAgentCore
import BridgeCodexService
import BridgeDirectCommand
import BridgeDomain
import BridgeFiles
import BridgeMCP
import BridgeProjects
import BridgeSecurity
import BridgeServiceCore
import BridgeSkills
import Foundation

public struct ServiceModelCatalog: Equatable, Sendable {
  public let models: MCPModelList
  public let preferences: ServiceModelPreferences

  public init(models: MCPModelList, preferences: ServiceModelPreferences) {
    self.models = models
    self.preferences = preferences
  }
}

public actor BridgeServiceApplication: BridgeMCPServiceAPI {
  let appVersion: String
  let gitStatusCache = ProjectGitStatusCache()
  let projects: ServiceProjectService
  let tasks: ServiceTaskManager
  let settings: ServiceSettings
  let defaultWorkspace: ServiceDefaultWorkspace?
  let agentRegistry: ServiceAgentRegistry?
  let agentCredentials: ServiceAgentCredentialEnvironment?
  let deepSeekDesktop: (any DeepSeekHarnessDesktopControlling)?
  let installDeepSeekDesktopConnector: (@Sendable (AgentInstallation) async throws -> Void)?
  let isDeepSeekDesktopConnectorUpdateAvailable: @Sendable (AgentInstallation) -> Bool
  let isDeepSeekDesktopConnectorInstalled: @Sendable (AgentInstallation) -> Bool
  let coordinator: ServiceExecutionCoordinator
  let catalog: ServiceCodexCatalog
  let files: RestrictedProjectFileService
  let mutations: RestrictedProjectMutationService
  let runtimeStatus: ServiceRuntimeStatus
  let workspaceGate: ServiceWorkspaceMutationGate
  let directMutationOperations: DirectMutationOperationStore
  let fileUploads = ServiceFileUploadStore()
  var chatFileImports: [String: ChatFileImportCacheEntry] = [:]
  var chatFileImportDownloads = Set<String>()
  var fileExportGrants: [String: Date] = [:]
  var appUpdatePreparationTask: Task<Bool, Error>?
  public let commandPolicy: DirectCommandPolicy
  public let directCommands: DirectCommandSessionManager
  public let approvals: DirectActionApprovalCenter
  let skillScanner: SkillScanner
  public nonisolated let skillHub: ServiceSkillHub?
  var taskQueueProcessor: Task<Void, Never>?
  var taskQueueDrain: Task<Void, Never>?
  var taskQueueDrainRequested = false
  var handoffOperations = Set<String>()
  var unscopedWorkbenchExecutions: [String: String] = [:]
  var workbenchMaintenanceAdmissions: [String: String] = [:]
  public let iso8601 = ISO8601DateFormatter()

  public init(
    appVersion: String,
    projects: ServiceProjectService,
    tasks: ServiceTaskManager,
    settings: ServiceSettings,
    coordinator: ServiceExecutionCoordinator,
    catalog: ServiceCodexCatalog,
    runtimeStatus: ServiceRuntimeStatus,
    defaultWorkspace: ServiceDefaultWorkspace? = nil,
    agentRegistry: ServiceAgentRegistry? = nil,
    agentCredentials: ServiceAgentCredentialEnvironment? = nil,
    deepSeekDesktop: (any DeepSeekHarnessDesktopControlling)? = nil,
    installDeepSeekDesktopConnector: (@Sendable (AgentInstallation) async throws -> Void)? = nil,
    isDeepSeekDesktopConnectorInstalled: @escaping @Sendable (AgentInstallation) -> Bool = { _ in
      false
    },
    isDeepSeekDesktopConnectorUpdateAvailable: @escaping @Sendable (AgentInstallation) -> Bool = {
      _ in false
    },
    files: RestrictedProjectFileService? = nil,
    mutations: RestrictedProjectMutationService? = nil,
    workspaceGate: ServiceWorkspaceMutationGate? = nil,
    commandPolicy: DirectCommandPolicy = DirectCommandPolicy(),
    directCommands: DirectCommandSessionManager = DirectCommandSessionManager(),
    approvals: DirectActionApprovalCenter = DirectActionApprovalCenter(),
    skillScanner: SkillScanner = SkillScanner(),
    skillHub: ServiceSkillHub? = nil
  ) {
    precondition(!appVersion.isEmpty)
    self.appVersion = appVersion
    self.projects = projects
    self.tasks = tasks
    self.settings = settings
    self.defaultWorkspace = defaultWorkspace
    self.agentRegistry = agentRegistry
    self.agentCredentials = agentCredentials
    self.deepSeekDesktop = deepSeekDesktop
    self.installDeepSeekDesktopConnector = installDeepSeekDesktopConnector
    self.isDeepSeekDesktopConnectorInstalled = isDeepSeekDesktopConnectorInstalled
    self.isDeepSeekDesktopConnectorUpdateAvailable = isDeepSeekDesktopConnectorUpdateAvailable
    self.coordinator = coordinator
    self.catalog = catalog
    self.runtimeStatus = runtimeStatus
    let repository = ServiceProjectRepositoryAdapter(projects: projects)
    self.files =
      files
      ?? RestrictedProjectFileService(repository: repository)
    self.mutations =
      mutations
      ?? RestrictedProjectMutationService(repository: repository)
    let workspaceGate = workspaceGate ?? ServiceWorkspaceMutationGate()
    workspaceGate.setRecoveryLookup { projectID in
      try await tasks.workspaceMergeRecoveries(projectID: projectID).map(\.workspaceID)
    }
    self.workspaceGate = workspaceGate
    self.directMutationOperations = DirectMutationOperationStore()
    self.appUpdatePreparationTask = nil
    self.commandPolicy = commandPolicy
    self.directCommands = directCommands
    self.approvals = approvals
    self.skillScanner = skillScanner
    self.skillHub = skillHub
    self.taskQueueProcessor = nil
  }
}
