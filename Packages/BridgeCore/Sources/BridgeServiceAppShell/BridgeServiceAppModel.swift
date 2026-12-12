import AppKit
import BridgeDesktopUI
import BridgeIPC
import BridgeMCP
import BridgeServiceAppCore
import Foundation
import SwiftUI
import WebKit

public enum BridgeServiceNavigation: String, CaseIterable, Identifiable, Sendable {
  case overview
  case workbench
  case projects
  case logs
  case connections
  case settings

  public var id: String { rawValue }

  var title: String {
    switch self {
    case .overview: "概览"
    case .workbench: "工作台"
    case .projects: "项目"
    case .logs: "日志"
    case .connections: "连接"
    case .settings: "设置"
    }
  }

  var symbol: String {
    switch self {
    case .overview: "gauge.with.needle"
    case .workbench: "bubble.left.and.text.bubble.right.fill"
    case .projects: "folder.fill"
    case .logs: "list.dash.header.rectangle"
    case .connections: "point.3.connected.trianglepath.dotted"
    case .settings: "gearshape"
    }
  }
}

public enum BridgeServiceConnectionState: Equatable, Sendable {
  case idle
  case registering
  case connecting
  case connected
  case requiresApproval
  case unavailable

  var label: String {
    switch self {
    case .idle: "未连接"
    case .registering: "正在注册"
    case .connecting: "正在连接"
    case .connected: "已连接"
    case .requiresApproval: "等待系统批准"
    case .unavailable: "不可用"
    }
  }

  var title: String { label }

  var systemImage: String { symbol }

  var symbol: String {
    switch self {
    case .idle: "circle"
    case .registering, .connecting: "arrow.triangle.2.circlepath"
    case .connected: "checkmark.circle.fill"
    case .requiresApproval: "exclamationmark.triangle.fill"
    case .unavailable: "xmark.circle.fill"
    }
  }
}

public typealias BridgeServiceClientFactory =
  @MainActor @Sendable () -> any BridgeServiceClientProtocol

struct AgentModelCatalogScope: Equatable {
  let installationID: String?
  let projectID: String?
  let runtimeKey: String?

  init(installationID: String?, projectID: String?, runtimeKey: String? = nil) {
    self.installationID = installationID
    self.projectID = projectID
    self.runtimeKey = runtimeKey
  }
}

@MainActor
public final class BridgeServiceAppModel: ObservableObject {
  lazy var workbenchSettingsController = makeWorkbenchSettingsController()
  @Published var appUpdateState: BridgeDesktopAppUpdateState?
  lazy var appUpdater = makeAppUpdater()
  @Published var messageCenterState: MessageCenterState?
  var messageCenterVisibilityObservers: [NSObjectProtocol] = []
  lazy var messageCenter = MessageCenterController(
    currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
      as? String ?? "0.0.0",
    platform: "macos",
    secretStorage: ServiceIPCMessageCenterSecretStorage { [weak self] in
      await MainActor.run { self?.client }
    },
    onChange: { [weak self] state in self?.messageCenterState = state }
  )
  @Published public var selection: BridgeServiceNavigation? = .workbench {
    didSet { updateChatBrowserVisibility() }
  }
  @Published var preferencesNavigation: BridgeServiceNavigation = .settings
  @Published var preferencesWindowIsKey = false
  var preferencesWindowIsVisible = false
  @Published var pendingNewConversationRequestID: UUID?
  @Published public internal(set) var registrationStatus: BridgeServiceRegistrationStatus
  @Published public internal(set) var connectionState: BridgeServiceConnectionState = .idle
  @Published public internal(set) var isLightweightMode: Bool?
  @Published public internal(set) var applicationModeTransition: String?
  @Published public internal(set) var applicationModeError: String?
  @Published public internal(set) var isModelGatewayEnabled: Bool?
  @Published public internal(set) var serviceStatus: IPCServiceStatusResponse?
  @Published public internal(set) var projects: [MCPProjectSummary] = []
  @Published public internal(set) var projectPaths: [String: String] = [:]
  @Published public internal(set) var projectRootChanges: [String: IPCProjectRootChange] = [:]
  @Published public internal(set) var projectDetails: [String: MCPProjectDetail] = [:]
  @Published var projectProgress: [BridgeProjectProgressSummary] = []
  @Published var projectProgressDetail: BridgeProjectProgressDetail?
  /// False until the service answers a progress read; older services keep plans read-only.
  @Published var projectProgressSupported = false
  var projectProgressGeneration: UInt64 = 0
  var isReadingProjectProgress = false
  var projectProgressReadPending = false
  @Published var deepSeekDesktopStates: [String: BridgeDesktopDeepSeekHarnessDesktopState] = [:]
  @Published var deepSeekDesktopBusy = false
  var deepSeekDesktopRefreshInFlight = false
  var deepSeekDesktopPairingTask: Task<Void, Never>?
  var deepSeekDesktopPairingGeneration: UInt64 = 0
  @Published public internal(set) var agentProviders: [IPCAgentProviderSummary] = []
  @Published public internal(set) var agentInstallations: [IPCAgentInstallationSummary] = [] {
    didSet {
      if oldValue != agentInstallations { synchronizeAgentModelScopes() }
    }
  }
  @Published public internal(set) var nativeSessionDirectory:
    BridgeDesktopNativeSessionDirectoryState?
  var nativeSessionDirectoryGeneration: UInt64 = 0
  @Published public internal(set) var agentModelOptionsByProvider:
    [String: [IPCAgentModelSummary]] = [:]
  @Published public internal(set) var agentModelRefreshingProviders: Set<String> = []
  @Published public internal(set) var agentModelRefreshErrorsByProvider: [String: String] = [:]
  @Published public internal(set) var agentModelOptions: [IPCAgentModelSummary] = [] {
    didSet { agentModelOptionsByProvider["opencode"] = agentModelOptions }
  }
  @Published public internal(set) var agentModelDefaults: [String: IPCAgentModelDefaultResponse] =
    [:]
  @Published public internal(set) var agentModelHydratingProviders: Set<String> = []
  @Published public internal(set) var agentNativePermissionPolicies:
    [String: IPCAgentNativePermissionPolicyResponse] = [:]
  @Published public internal(set) var agentNativePermissionLoadingInstallations: Set<String> = []
  @Published public internal(set) var agentNativePermissionSavingInstallations: Set<String> = []
  @Published public internal(set) var agentNativePermissionErrors: [String: String] = [:]
  @Published public internal(set) var focusedAgentNativePermissionInstallationID: String?
  @Published public internal(set) var agentPermissionRemediations:
    [String: IPCAgentPermissionRemediationResponse] = [:]
  @Published public internal(set) var agentPermissionRemediationLoadingTaskIDs: Set<String> = []
  @Published public internal(set) var agentPermissionRemediationApplyingTaskIDs: Set<String> = []
  @Published public internal(set) var agentPermissionRemediationAppliedTaskIDs: Set<String> = []
  @Published public internal(set) var agentPermissionRemediationErrors: [String: String] = [:]
  @Published public internal(set) var openCodeDefaultModel: String?
  @Published public internal(set) var openCodeDefaultPermissionMode = "full"
  @Published public internal(set) var openCodeDefaultEffort: String?
  @Published public internal(set) var isManagingAgents = false
  @Published var directConfiguration: IPCDirectConfiguration?
  @Published var isSavingDirectConfiguration = false
  lazy var directCommandChecker = DirectCommandCheckController(
    client: { [weak self] in
      guard let self else { throw BridgeServiceClientError.unavailable }
      return try currentClient()
    },
    onChange: { [weak self] in self?.objectWillChange.send() }
  )
  lazy var workspaceModel = WorkbenchWorkspaceModel(
    client: { [weak self] in
      guard let self else { throw BridgeServiceClientError.unavailable }
      return try self.currentClient()
    },
    onChange: { [weak self] in self?.objectWillChange.send() }
  )
  @Published var agentSetupOperations: [IPCAgentSetupState] = []
  var agentSetupRefreshInFlight = false
  var agentSetupRequestGeneration = 0
  @Published var agentOperationRevision = 0
  var didAttemptServiceUpgrade = false
  @Published public internal(set) var isRefreshingAgentModels = false
  @Published public internal(set) var agentModelRefreshError: String?
  @Published var taskHistorySearch = WorkbenchTaskHistorySearch()
  var taskHistorySearchGeneration: UInt64 = 0
  var selectedHistoryTaskID: String?
  @Published public internal(set) var tasks: [MCPServiceTaskSnapshot] = []
  @Published public internal(set) var approvals: [IPCApprovalSummary] = []
  @Published public internal(set) var directApprovals: [IPCPendingDirectApproval] = []
  @Published public internal(set) var resolvingApprovalKeys: Set<String> = []
  @Published public internal(set) var directApprovalMode = "require"
  @Published public internal(set) var taskStartApprovalMode = "require"
  @Published public internal(set) var projectWriteConcurrency: Int?
  @Published public internal(set) var mcpClients: [IPCMCPClientStatus] = []
  var mcpClientStatusRefreshInFlight = false
  @Published var geminiCloudStatus: IPCGeminiCloudStatus?
  @Published public internal(set) var deepSeekHarnessMCPServers:
    [IPCDeepSeekHarnessMCPServerSummary] = []
  @Published public internal(set) var selectedAgentMCPScope =
    BridgeDesktopAgentMCPScope.deepSeekHarness.rawValue
  @Published public internal(set) var models: [MCPModelSummary] = []
  @Published public internal(set) var modelPreferences: IPCModelPreferences?
  @Published public internal(set) var customInstructions: String?
  @Published public internal(set) var isSavingCustomInstructions = false
  @Published public internal(set) var modelCatalogError: String?
  @Published public internal(set) var threads: [MCPThreadSummary] = []
  @Published public internal(set) var skills: [MCPServiceSkill] = []
  @Published public internal(set) var selectedThread: MCPThreadReadPage?
  @Published public internal(set) var selectedThreadID: String?
  @Published public internal(set) var selectedTaskID: String?
  /// Project the inspector, skills and model catalogs follow; sessions of every project stay listed.
  @Published public internal(set) var selectedProjectID: String? {
    didSet {
      if oldValue != selectedProjectID {
        workspaceModel.selectProject(selectedProjectID)
        synchronizeAgentModelScopes()
      }
    }
  }
  /// Bridge-managed default workspace reported by the service; the fallback project context.
  @Published public internal(set) var defaultProjectID: String?
  @Published var projectListIssue: String?
  var projectReadGeneration: UInt64 = 0
  var isReadingProjects = false
  @Published public internal(set) var workbenchPermissionMode = "full"
  @Published public internal(set) var workbenchCommandReceipt: BridgeDesktopWorkbenchCommandReceipt?
  @Published public internal(set) var embeddedDSHReceipts: [BridgeDesktopEmbeddedDSHReceipt] = []
  @Published var desktopLogSearchText = ""
  @Published var desktopLogProjectID: String?
  @Published var desktopLogKind = "all"
  @Published var desktopSelectedLogID: String?
  let chatBrowserViewport = ChatBrowserViewportState()
  let chatBrowserSessions: ChatBrowserSessions
  @Published public internal(set) var chatBrowserReloadRequest: UInt64 = 0
  @Published public internal(set) var isRefreshing = false
  @Published public internal(set) var isRefreshingModels = false
  @Published public internal(set) var lastRefreshAt: Date?
  @Published public internal(set) var conversation: TaskConversationModel?
  @Published public var errorMessage: String?
  @Published public internal(set) var toast: ToastNotice?
  @Published public var isChatBrowserEnabled: Bool {
    didSet {
      ChatBrowserPreferences(defaults: userDefaults).isEnabled = isChatBrowserEnabled
      if isChatBrowserEnabled {
        updateChatBrowserVisibility()
      } else {
        cancelChatBrowserSleep()
        chatBrowserViewport.update(nil)
        releaseChatWebView()
      }
    }
  }
  @Published public var keepServiceRunningAfterAppExit: Bool {
    didSet {
      userDefaults.set(
        keepServiceRunningAfterAppExit,
        forKey: Self.keepServiceRunningAfterAppExitKey
      )
    }
  }

  let registration: any BridgeServiceRegistrationManaging
  let clientFactory: BridgeServiceClientFactory
  let userDefaults: UserDefaults
  let pollInterval: Duration?
  let connectionRetryDelay: Duration
  let maximumConnectionAttempts: Int
  let chatBrowserSleepDelay: Duration
  let threadCatalogRefreshInterval: TimeInterval = 60
  let idlePollInterval: Duration = .seconds(10)
  var client: (any BridgeServiceClientProtocol)?
  var conversationPresentationCache = TaskConversationPresentationCache()
  var desktopConversationPresentationCache = BridgeDesktopConversationPresentationCache()
  /// Split-view panes of the web workbench, each with its own live conversation.
  lazy var paneConversations = WorkbenchPaneConversations { [weak self] in
    self?.objectWillChange.send()
  }
  var panePresentationCaches: [String: BridgeDesktopConversationPresentationCache] = [:]
  var stateChangesTask: Task<Void, Never>?
  var pollingTask: Task<Void, Never>?
  var refreshInProgress = false
  var pendingRefresh = false
  /// A task the user asked to open before it reached the local task list, such as one just
  /// submitted while another refresh was in flight; it opens once a snapshot contains it.
  var pendingOpenTaskID: String?
  var pendingVisibleRefresh = false
  var pendingCatalogRefresh = false
  var pendingSettingsRefresh = false
  var pendingForceCatalogRefresh = false
  var codexModelCatalogRequests = CodexModelCatalogRequestState()
  var chatWebViewSleepTask: Task<Void, Never>?
  var toastDismissTask: Task<Void, Never>?
  var workbenchPermissionModeSyncTask: Task<Void, Never>?
  var workbenchPermissionModeSyncGeneration: UInt64 = 0
  var confirmedWorkbenchPermissionMode = "full"
  var agentModelCatalogGenerations: [String: UInt64] = [:]
  var agentModelCatalogScopes: [String: AgentModelCatalogScope] = [:]
  /// Providers whose catalog read for the current scope has completed, including an empty list.
  /// Emptiness alone cannot tell "never loaded" from "loaded, nothing to show".
  var agentModelCatalogLoadedProviders: Set<String> = []
  var agentModelHydrationGenerations: [String: UInt64] = [:]
  var agentModelRefreshGenerations: [String: UInt64] = [:]
  var agentModelDefaultLoadGenerations: [String: UInt64] = [:]
  var agentModelDefaultRevisions: [String: UInt64] = [:]
  var agentModelDefaultMutationTasks: [String: Task<Void, Never>] = [:]
  /// What the service last confirmed for a provider whose saves are still pending. The published
  /// defaults show the pending choice meanwhile; a failed save returns to this value.
  var agentModelConfirmedDefaults: [String: IPCAgentModelDefaultResponse] = [:]
  var agentNativePermissionGenerations: [String: UInt64] = [:]
  var resolvedTaskApprovalKeys: Set<String> = []
  var resolvedDirectApprovalKeys: Set<String> = []
  var lastThreadCatalogRefreshAt: Date?
  var started = false
  var stopped = false
  var completeExitPrepared = false
  var completeExitServicePrepared = false
  var completeExitInProgress = false

  private static let keepServiceRunningAfterAppExitKey =
    "keepServiceRunningAfterAppExit"

  public convenience init() {
    self.init(
      registration: SystemBridgeServiceRegistration(),
      clientFactory: { BridgeServiceClient() }
    )
  }

  public init(
    registration: any BridgeServiceRegistrationManaging,
    clientFactory: @escaping BridgeServiceClientFactory,
    pollInterval: Duration? = .seconds(2),
    connectionRetryDelay: Duration = .milliseconds(200),
    maximumConnectionAttempts: Int = 20,
    chatBrowserSleepDelay: Duration = .seconds(180),
    userDefaults: UserDefaults = .standard
  ) {
    precondition(maximumConnectionAttempts > 0)
    self.registration = registration
    self.clientFactory = clientFactory
    self.pollInterval = pollInterval
    self.connectionRetryDelay = connectionRetryDelay
    self.maximumConnectionAttempts = maximumConnectionAttempts
    self.chatBrowserSleepDelay = chatBrowserSleepDelay
    self.userDefaults = userDefaults
    self.chatBrowserSessions = ChatBrowserSessions(defaults: userDefaults)
    registrationStatus = registration.status
    isChatBrowserEnabled = ChatBrowserPreferences(defaults: userDefaults).isEnabled
    keepServiceRunningAfterAppExit =
      userDefaults.object(forKey: Self.keepServiceRunningAfterAppExitKey)
      as? Bool ?? true
  }

  deinit {
    stateChangesTask?.cancel()
    pollingTask?.cancel()
    chatWebViewSleepTask?.cancel()
    toastDismissTask?.cancel()
    workbenchPermissionModeSyncTask?.cancel()
    for task in agentModelDefaultMutationTasks.values {
      task.cancel()
    }
  }

  public func projectName(for projectID: String) -> String {
    projects.first(where: { $0.projectID == projectID })?.name ?? projectID
  }

  public var runningTaskCount: Int {
    tasks.lazy.filter(\.isRunning).count
  }

  public var navigation: BridgeServiceNavigation {
    get { selection ?? .workbench }
    set { selection = newValue }
  }

  func agentModelDefault(for providerID: String) -> IPCAgentModelDefaultResponse {
    agentModelDefaults[providerID]
      ?? IPCAgentModelDefaultResponse(
        providerID: providerID,
        model: providerID == "opencode" ? openCodeDefaultModel : nil,
        permissionMode:
          providerID == "opencode" ? openCodeDefaultPermissionMode : "full",
        effort: providerID == "opencode" ? openCodeDefaultEffort : nil
      )
  }

  func agentModelOptions(for providerID: String) -> [IPCAgentModelSummary] {
    agentModelOptionsByProvider[providerID]
      ?? (providerID == "opencode" ? agentModelOptions : [])
  }

  func agentSelectedModel(for providerID: String) -> IPCAgentModelSummary? {
    let options = agentModelOptions(for: providerID)
    return AgentModelCatalogResolver.modelForSelection(
      modelID: agentModelDefault(for: providerID).model, models: options)
  }

  func isRefreshingAgentModels(for providerID: String) -> Bool {
    agentModelRefreshingProviders.contains(providerID)
      || agentModelHydratingProviders.contains(providerID)
  }

  func agentModelRefreshError(for providerID: String) -> String? {
    agentModelRefreshErrorsByProvider[providerID]
  }

  public var exposureMode: MCPServiceExposureMode {
    serviceStatus?.exposureMode ?? .readOnly
  }

  var applicationMode: String? {
    isLightweightMode.map { $0 ? "lite" : "full" }
  }

  public var safeLocalMCPDescription: String? {
    guard let raw = serviceStatus?.localMCPURL,
      let components = URLComponents(string: raw),
      let host = components.host
    else { return nil }
    let port = components.port.map { ":\($0)" } ?? ""
    return "\(components.scheme ?? "http")://\(host)\(port)/mcp"
  }

  public func start() {
    Task { [weak self] in
      await self?.startAsync()
    }
  }

  public func stopClient() {
    Task { [weak self] in
      await self?.shutdownUI()
    }
  }

  public func registerService() {
    Task { [weak self] in
      await self?.enableBackgroundService()
    }
  }

  public func unregisterService() {
    Task { [weak self] in
      await self?.disableBackgroundService()
    }
  }

  public func openSystemSettings() {
    registration.openSystemSettings()
  }

  public func refresh() {
    Task { [weak self] in
      await self?.refreshCurrentPage()
    }
  }

  public func refreshModels() {
    Task { [weak self] in
      await self?.refreshCodexModels()
    }
  }

  public func postToast(
    _ message: String,
    symbol: String = "checkmark.circle.fill",
    tone: StatusTone = .success,
    title: String? = nil,
    duration: Duration = .seconds(2.5)
  ) {
    toastDismissTask?.cancel()
    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
      toast = ToastNotice(message: message, symbol: symbol, tone: tone, title: title)
    }
    toastDismissTask = Task { [weak self] in
      try? await Task.sleep(for: duration)
      guard !Task.isCancelled else { return }
      withAnimation(.easeInOut(duration: 0.25)) {
        self?.toast = nil
      }
    }
  }

  public func clearToast() {
    toastDismissTask?.cancel()
    withAnimation(.easeInOut(duration: 0.2)) {
      toast = nil
    }
  }
}

public struct ToastNotice: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let message: String
  public let symbol: String
  public let tone: StatusTone
  public let title: String?

  public init(
    id: UUID = UUID(),
    message: String,
    symbol: String = "checkmark.circle.fill",
    tone: StatusTone = .success,
    title: String? = nil
  ) {
    self.id = id
    self.message = message
    self.symbol = symbol
    self.tone = tone
    self.title = title
  }
}
