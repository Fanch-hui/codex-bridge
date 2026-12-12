import BridgeIPC
import BridgeMCP
import BridgeServiceAppCore
import Foundation

extension BridgeServiceAppModel {
  func refreshCollections(
    client: any BridgeServiceClientProtocol,
    includeCatalog: Bool,
    includeProjectResources: Bool,
    forceCatalogRefresh: Bool = false,
    includeSettings: Bool = false
  ) async {
    if workbenchSettingsController.state.enabled == nil || includeSettings {
      await workbenchSettingsController.refresh()
    }
    let workbenchActive = isLightweightMode == false
    let catalogConnectionGeneration = codexModelCatalogRequests.connectionGeneration
    let managementVisible =
      includeCatalog || includeProjectResources || includeSettings
      || navigation == .settings || navigation == .connections || preferencesWindowIsVisible
    await refreshProjectList(using: client)
    if navigation == .projects { await refreshProjectProgress(using: client) }
    // Use two batches of independent reads. Leave room for user commands and apply
    // replies only while they still belong to the same connection.
    async let configuration = optional(when: managementVisible) {
      try await client.directConfiguration()
    }
    async let instructions = optional(when: includeSettings && !includeCatalog) {
      try await client.customInstructions()
    }
    async let directMode = optional { try await client.directApprovalMode() }
    async let taskMode = optional { try await client.taskStartApprovalMode() }
    async let concurrency = optional { try await client.projectWriteConcurrency() }
    async let catalog = optional(when: managementVisible && workbenchActive) {
      try await client.agentCatalog()
    }
    let (
      configurationResult, instructionsResult, directApprovalModeResult,
      taskStartApprovalModeResult, writeConcurrencyResult, agentCatalogResult
    ) =
      await (configuration, instructions, directMode, taskMode, concurrency, catalog)
    guard !stopped, catalogConnectionGeneration == codexModelCatalogRequests.connectionGeneration
    else { return }
    if let value = configurationResult, directConfiguration != value {
      directConfiguration = value
    }
    if let value = instructionsResult, customInstructions != value { customInstructions = value }
    if let value = agentCatalogResult, isLightweightMode == false {
      applyAgentCatalogSnapshot(value)
    }

    let agentMCPScope = selectedAgentMCPScope
    async let taskResult = optional(when: workbenchActive) {
      try await client.tasks(IPCTaskListRequest(limit: 200))
    }
    async let approvalResult = optional(when: workbenchActive) {
      try await client.approvals(taskID: nil)
    }
    async let directApprovalResult = optional { try await client.pendingDirectApprovals() }
    async let mcpClientResult = optional(when: managementVisible) { try await client.mcpClients() }
    async let cloudResult = optional(when: managementVisible) {
      try await client.geminiCloudStatus()
    }
    async let deepSeekHarnessMCPResult = optional(when: managementVisible) {
      try await client.deepSeekHarnessMCPServers(scope: agentMCPScope)
    }

    if let projectID = selectedProjectID, projectDetails[projectID] == nil,
      let detail = await optional({ try await client.projectCommands(projectID: projectID) }),
      selectedProjectID == projectID
    {
      projectDetails[projectID] = detail
    }

    var shouldRefreshProjectResources =
      workbenchActive && (includeProjectResources || threadCatalogRefreshDue())
    if let value = await taskResult, isLightweightMode == false {
      shouldRefreshProjectResources =
        shouldRefreshProjectResources || Self.taskCatalogChanged(from: tasks, to: value)
      applyTaskSnapshot(value)
    }

    if shouldRefreshProjectResources, isLightweightMode == false, let projectID = selectedProjectID
    {
      await refreshProjectResources(client: client, projectID: projectID)
    }

    if let value = await approvalResult, isLightweightMode == false {
      applyApprovalSnapshot(value)
    }
    if let value = await directApprovalResult {
      applyDirectApprovalSnapshot(value)
    }
    if let value = directApprovalModeResult, directApprovalMode != value {
      directApprovalMode = value
    }
    if let value = taskStartApprovalModeResult, taskStartApprovalMode != value {
      taskStartApprovalMode = value
    }
    if let value = writeConcurrencyResult, projectWriteConcurrency != value {
      projectWriteConcurrency = value
    }
    if let value = await cloudResult, geminiCloudStatus != value { geminiCloudStatus = value }
    if let value = await mcpClientResult, mcpClients != value {
      mcpClients = value
    }
    if let value = await deepSeekHarnessMCPResult,
      selectedAgentMCPScope == agentMCPScope,
      deepSeekHarnessMCPServers != value.servers
    {
      deepSeekHarnessMCPServers = value.servers
    }
    if includeCatalog && workbenchActive {
      if catalogConnectionGeneration == codexModelCatalogRequests.connectionGeneration {
        await refreshModelCatalog(client: client, forceRefresh: forceCatalogRefresh)
      }
      for installation in agentInstallations
      where installation.isEnabled && installation.availability == "available" {
        refreshAgentModelCatalog(
          installationID: installation.installationID, providerID: installation.providerID,
          forceRefresh: forceCatalogRefresh)
      }
    }
    scheduleServiceUpgradeIfNeeded()
  }

  func refreshProjectList(using client: any BridgeServiceClientProtocol) async {
    guard !isReadingProjects else { return }
    isReadingProjects = true
    let generation = projectReadGeneration
    defer { if generation == projectReadGeneration { isReadingProjects = false } }
    do {
      let snapshot = try await client.projectList()
      guard generation == projectReadGeneration else { return }
      applyProjectSnapshot(snapshot)
    } catch {
      guard generation == projectReadGeneration else { return }
      let issue = "项目查询失败：\(Self.message(error))"
      if projectListIssue != issue { projectListIssue = issue }
    }
  }

  func applyProjectSnapshot(_ snapshot: IPCProjectListResponse) {
    let issue = ProjectAgentPresentation.workbenchProjectIssue(snapshot)
    if projectListIssue != issue { projectListIssue = issue }
    let value = snapshot.projects
    let paths = snapshot.projectPaths ?? [:]
    if projectPaths != paths { projectPaths = paths }
    let changes = snapshot.rootChanges ?? [:]
    if projectRootChanges != changes { projectRootChanges = changes }
    if defaultProjectID != snapshot.defaultProjectID {
      defaultProjectID = snapshot.defaultProjectID
    }
    guard projects != value else { return }
    projects = value
    reconcileProjectSelection()
    if selectedProjectID == nil {
      selectedProjectID =
        value.first(where: { $0.projectID == snapshot.defaultProjectID })?.projectID
        ?? value.first?.projectID
    }
  }

  func applyAgentCatalogSnapshot(_ value: IPCAgentCatalogResponse) {
    if agentProviders != value.providers { agentProviders = value.providers }
    if agentInstallations != value.installations { agentInstallations = value.installations }
    refreshDeepSeekDesktopStates()
  }

  func applyTaskSnapshot(_ refreshed: [MCPServiceTaskSnapshot]) {
    let value = WorkbenchTaskHistorySearch.retainingSelection(
      in: refreshed, prior: tasks, selectedTaskID: selectedTaskID,
      historyTaskID: selectedHistoryTaskID)
    let selectedTaskBeforeRefresh = selectedTaskID.flatMap { selectedTaskID in
      tasks.first(where: { $0.taskID == selectedTaskID })
    }
    if tasks != value {
      tasks = value
      reconcileTaskSelection()
      paneConversations.sync(tasks: value, client: client)
    }
    if let pendingOpenTaskID, value.contains(where: { $0.taskID == pendingOpenTaskID }) {
      openTask(pendingOpenTaskID)
      return
    }
    if let selectedTaskBeforeRefresh,
      !selectedTaskBeforeRefresh.isTerminal,
      value.first(where: { $0.taskID == selectedTaskBeforeRefresh.taskID })?.isTerminal == true,
      let conversation,
      conversation.taskID == selectedTaskBeforeRefresh.taskID
    {
      openTask(selectedTaskBeforeRefresh.taskID)
    }
    guard selectedTaskID == nil, selectedThreadID == nil, conversation == nil else { return }
    guard let selectedProjectID else { return }
    if let activeAgentTask = value.first(where: {
      $0.projectID == selectedProjectID && $0.isExternalAgentTask && $0.isActive
    }),
      conversation?.taskID != activeAgentTask.taskID
    {
      selectedTaskID = activeAgentTask.taskID
      selectedThreadID = nil
      selectedThread = nil
      openConversation(taskID: activeAgentTask.taskID)
    } else if let activeTask = value.first(where: {
      $0.projectID == selectedProjectID && $0.isRunning
    }),
      let threadID = activeTask.threadID,
      conversation?.taskID != activeTask.taskID
    {
      selectedTaskID = activeTask.taskID
      selectedThreadID = threadID
      selectedThread = nil
      openConversation(taskID: activeTask.taskID)
    }
  }

  private func refreshProjectResources(
    client: any BridgeServiceClientProtocol,
    projectID: String
  ) async {
    lastThreadCatalogRefreshAt = Date()
    let skillResult = await optional { try await client.skills(projectID: projectID) }
    if selectedProjectID == projectID, let value = skillResult, skills != value.skills {
      skills = value.skills
    }
  }

  private func threadCatalogRefreshDue(now: Date = Date()) -> Bool {
    guard let lastThreadCatalogRefreshAt else { return true }
    return
      now.timeIntervalSince(lastThreadCatalogRefreshAt) >= threadCatalogRefreshInterval
  }

  private func reconcileProjectSelection() {
    guard let selectedProjectID,
      !projects.contains(where: { $0.projectID == selectedProjectID })
    else { return }
    self.selectedProjectID = nil
    selectedTaskID = nil
    threads = []
    selectedThread = nil
  }

  private static func taskCatalogChanged(
    from previous: [MCPServiceTaskSnapshot],
    to current: [MCPServiceTaskSnapshot]
  ) -> Bool {
    taskCatalogSignature(previous) != taskCatalogSignature(current)
  }

  private static func taskCatalogSignature(
    _ values: [MCPServiceTaskSnapshot]
  ) -> [TaskCatalogKey] {
    values
      .map {
        TaskCatalogKey(
          taskID: $0.taskID,
          projectID: $0.projectID,
          status: $0.status,
          threadID: $0.threadID
        )
      }
      .sorted { $0.taskID < $1.taskID }
  }
}

private struct TaskCatalogKey: Equatable {
  let taskID: String
  let projectID: String
  let status: String
  let threadID: String?
}

private func optional<Value: Sendable>(
  when enabled: Bool = true,
  _ operation: @escaping @Sendable () async throws -> Value
) async -> Value? {
  guard enabled else { return nil }
  return try? await operation()
}
