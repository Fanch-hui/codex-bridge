#if os(Windows) || os(Linux)
  import BridgeDesktopUI
  import BridgeIPC
  import BridgeMCP
  import BridgeServiceAppCore

  @MainActor
  final class WindowsManagementModel {
    let client: any BridgeServiceClientProtocol
    let displayBox: ManagementDisplayBox
    let feedback: WindowsDesktopFeedbackStore

    private(set) var connectionState: WindowsWorkbenchDisplay.ConnectionState = .idle
    private(set) var projects: [MCPProjectSummary] = []
    private(set) var projectPaths: [String: String] = [:]
    private(set) var projectRootChanges: [String: IPCProjectRootChange] = [:]
    private(set) var defaultProjectID: String?
    private(set) var agentProviders: [IPCAgentProviderSummary] = []
    private(set) var agentInstallations: [IPCAgentInstallationSummary] = []
    var selectedProjectID: String? {
      didSet { if oldValue != selectedProjectID { progress.selectionDidChange() } }
    }
    var selectedProviderID: String?
    var selectedInstallationID: String?
    private var projectLoading = false
    private var agentLoading = false
    var projectBusy = false
    var agentBusy = false
    var deepSeekDesktopStates: [String: BridgeDesktopDeepSeekHarnessDesktopState] = [:]
    var deepSeekDesktopRefreshInFlight = false
    var deepSeekDesktopPairingTask: Task<Void, Never>?
    var deepSeekDesktopPairingGeneration: UInt64 = 0
    var agentSetupOperations: [IPCAgentSetupState] = []
    var agentSetupRefreshInFlight = false
    var agentSetupRequestGeneration = 0
    var agentOperationRevision = 0
    /// True while the projects page is showing; service pushes only re-read progress then.
    var isProjectsPageActive: @MainActor () -> Bool = { false }
    private(set) lazy var progress = WindowsProjectProgressModel(
      client: client,
      selectedProjectID: { [weak self] in self?.selectedProjectID },
      isActive: { [weak self] in self?.isProjectsPageActive() ?? false },
      onChange: { [weak self] in self?.publishDisplay() }
    )
    private var projectStatusText = "尚未加载项目。"
    private var projectListIssue: String?
    private var agentStatusText = "尚未加载 Agent 目录。"

    init(
      client: any BridgeServiceClientProtocol,
      feedback: WindowsDesktopFeedbackStore
    ) {
      self.client = client
      self.feedback = feedback
      let emptyProject = WindowsProjectManagementDisplay(
        rows: [],
        selectedIndex: nil,
        detailText: "请选择项目。",
        registerEnabled: false,
        removeEnabled: false,
        statusText: "尚未加载项目。"
      )
      let emptyAgent = WindowsAgentManagementDisplay(
        providerRows: [],
        providerIDs: [],
        selectedProviderIndex: nil,
        providerDetailText: "暂无 Provider。",
        providerRequiresConfiguration: false,
        installationRows: [],
        selectedInstallationIndex: nil,
        installationDetailText: "请选择安装记录。",
        registerEnabled: false,
        enableEnabled: false,
        disableEnabled: false,
        reprobeEnabled: false,
        acceptReplacementEnabled: false,
        removeEnabled: false,
        statusText: "尚未加载 Agent 目录。"
      )
      displayBox = ManagementDisplayBox(
        value: WindowsManagementDisplay(
          connectionState: .idle,
          availableAgentCount: 0,
          project: emptyProject,
          agent: emptyAgent
        )
      )
    }

    func refresh() async {
      guard !projectLoading, !agentLoading else { return }
      projectStatusText = "正在检查后台 Service…"
      agentStatusText = "正在检查后台 Service…"
      publishDisplay()
      do {
        _ = try await client.status()
        connectionState = .connected
      } catch {
        connectionState = .unavailable
        let message = BridgeServiceErrorMessage.message(error)
        projectStatusText = "项目读取失败：\(message)"
        agentStatusText = "Agent 目录读取失败：\(message)"
        publishDisplay()
        return
      }
      await refreshProjects()
      await refreshAgents()
    }

    func refreshProjects() async {
      guard !projectLoading else { return }
      projectLoading = true
      publishDisplay()
      let result: Result<IPCProjectListResponse, any Error>
      do {
        result = .success(try await client.projectList())
      } catch {
        result = .failure(error)
      }
      projectLoading = false
      applyProjectList(result)
    }

    func applyProjectList(_ result: Result<IPCProjectListResponse, any Error>) {
      switch result {
      case .success(let snapshot):
        projects = snapshot.projects
        projectPaths = snapshot.projectPaths ?? [:]
        projectRootChanges = snapshot.rootChanges ?? [:]
        defaultProjectID = snapshot.defaultProjectID
        connectionState = .connected
        reconcileProjectSelection()
        projectStatusText = "已加载 \(projects.count) 个项目。"
        projectListIssue = ProjectAgentPresentation.workbenchProjectIssue(snapshot)
      case .failure(let error):
        projectStatusText = "项目读取失败：\(BridgeServiceErrorMessage.message(error))"
        projectListIssue = projectStatusText
      }
      publishDisplay()
    }

    func refreshAgents(forceRefresh: Bool = false) async {
      guard !agentLoading, !agentBusy else { return }
      agentLoading = true
      if forceRefresh { agentStatusText = "正在扫描本机 Agent…" }
      publishDisplay()
      do {
        let catalog = try await client.agentCatalog(forceRefresh: forceRefresh)
        connectionState = .connected
        agentProviders = catalog.providers
        agentInstallations = catalog.installations
        reconcileAgentSelection()
        let discoveredCount = catalog.providers.filter { $0.discoveryState == "discovered" }.count
        agentStatusText =
          forceRefresh
          ? "扫描完成，发现 \(discoveredCount) 个本机 Agent。"
          : "已加载 \(agentInstallations.count) 条安装记录。"
      } catch {
        agentStatusText = "Agent 目录读取失败：\(BridgeServiceErrorMessage.message(error))"
      }
      agentLoading = false
      publishDisplay()
      await refreshDeepSeekDesktopStates()
      await refreshAgentSetups()
    }

    func selectProject(at index: Int) {
      guard projects.indices.contains(index) else { return }
      selectedProjectID = projects[index].projectID
      projectStatusText = "已选择项目：\(projects[index].name)"
      publishDisplay()
    }

    func selectProvider(at index: Int) {
      guard agentProviders.indices.contains(index) else { return }
      selectedProviderID = agentProviders[index].providerID
      agentStatusText = "已选择 Provider：\(agentProviders[index].displayName)"
      publishDisplay()
    }

    func selectInstallation(at index: Int) {
      guard agentInstallations.indices.contains(index) else { return }
      selectedInstallationID = agentInstallations[index].installationID
      agentStatusText = "已选择安装：\(agentInstallations[index].displayName)"
      publishDisplay()
    }

    func refreshDisplaySnapshot() {
      publishDisplay()
    }

    func publishDisplay() {
      let projectPresentations = projects.map(ProjectAgentPresentation.project)
      let selectedProjectIndex = selectedProjectID.flatMap { id in
        projects.firstIndex { $0.projectID == id }
      }
      let selectedProject = selectedProjectIndex.flatMap { projectPresentations[$0] }
      let projectItems = projects.map { project in
        BridgeDesktopProjectRow(
          projectID: project.projectID,
          name: project.name,
          path: projectPaths[project.projectID],
          rootChange: projectRootChanges[project.projectID],
          gitState: project.gitState,
          selected: project.projectID == selectedProjectID,
          isDefault: project.projectID == defaultProjectID
        )
      }
      let providerPresentations = agentProviders.map(ProjectAgentPresentation.provider)
      let selectedProviderIndex = selectedProviderID.flatMap { id in
        agentProviders.firstIndex { $0.providerID == id }
      }
      let selectedProvider = selectedProviderIndex.flatMap { providerPresentations[$0] }
      let installationPresentations = agentInstallations.map { installation in
        let providerName = agentProviders.first { $0.providerID == installation.providerID }?
          .displayName
        return ProjectAgentPresentation.installation(installation, providerName: providerName)
      }
      let selectedInstallationIndex = selectedInstallationID.flatMap { id in
        agentInstallations.firstIndex { $0.installationID == id }
      }
      let selectedInstallation = selectedInstallationIndex.flatMap { installationPresentations[$0] }
      let connected = connectionState == .connected
      let projectActions = connected && !projectBusy && !projectLoading
      let agentActions = connected && !agentBusy && !agentLoading
      let desktopProviderItems = agentProviders.map { provider in
        let candidates = agentInstallations.filter { $0.providerID == provider.providerID }
        let desktop =
          candidates.first { $0.isActive == true }
          .flatMap { deepSeekDesktopStates[$0.installationID] }
          ?? candidates.compactMap { deepSeekDesktopStates[$0.installationID] }.first
        return WindowsDesktopAgentPresentation.provider(provider, desktop: desktop)
      }
      let desktopInstallationItems = agentInstallations.map { installation in
        let canToggle =
          agentActions && (installation.isEnabled || installation.availability == "available")
        return BridgeDesktopConnectionPresentation.installation(
          installation,
          canToggle: canToggle,
          canReprobe: agentActions,
          canRemove: agentActions
        )
      }
      let selectedAgent = selectedInstallationIndex.flatMap { agentInstallations[$0] }
      let canEnable =
        selectedAgent.map {
          !$0.isEnabled && $0.availability == "available"
        } ?? false
      let canDisable = selectedAgent?.isEnabled ?? false
      let projectDisplay = WindowsProjectManagementDisplay(
        rows: projectPresentations.map(\.rowText),
        selectedIndex: selectedProjectIndex,
        detailText: selectedProject?.detailText ?? "请选择项目。",
        registerEnabled: projectActions,
        removeEnabled: projectActions && selectedProject != nil
          && selectedProjectID != defaultProjectID,
        statusText: projectStatusText,
        projectItems: projectItems, projectListIssue: projectListIssue,
        progress: progress.summaries, progressDetail: progress.detail,
        canEditPlan: connected && progress.canEditPlan
      )
      let agentDisplay = WindowsAgentManagementDisplay(
        providerRows: providerPresentations.map(\.rowText),
        providerIDs: desktopProviderItems.map(\.providerID),
        selectedProviderIndex: selectedProviderIndex,
        providerDetailText: selectedProvider?.detailText ?? "请选择 Provider。",
        providerRequiresConfiguration: selectedProvider?.requiresConfiguration ?? false,
        installationRows: installationPresentations.map(\.rowText),
        selectedInstallationIndex: selectedInstallationIndex,
        installationDetailText: selectedInstallation?.detailText ?? "请选择安装记录。",
        registerEnabled: agentActions && selectedProvider != nil,
        enableEnabled: agentActions && canEnable,
        disableEnabled: agentActions && canDisable,
        reprobeEnabled: agentActions && selectedAgent != nil,
        acceptReplacementEnabled: agentActions && selectedAgent?.availability == "needs_review",
        removeEnabled: agentActions && selectedAgent != nil,
        statusText: agentStatusText,
        providerItems: desktopProviderItems,
        installationItems: desktopInstallationItems,
        isManagingAgents: agentBusy || agentLoading,
        agentOperationRevision: agentOperationRevision,
        setupOperations: agentSetupOperations.map(BridgeDesktopConnectionPresentation.agentSetup)
      )
      displayBox.store(
        WindowsManagementDisplay(
          connectionState: connectionState,
          availableAgentCount: agentInstallations.filter {
            BridgeDesktopAgentAvailability.resolve(
              providerID: $0.providerID, enabled: $0.isEnabled, availability: $0.availability,
              desktop: deepSeekDesktopStates[$0.installationID]) == .available
          }.count,
          project: projectDisplay,
          agent: agentDisplay
        )
      )
    }

    private func reconcileProjectSelection() {
      if let selectedProjectID, projects.contains(where: { $0.projectID == selectedProjectID }) {
        return
      }
      selectedProjectID =
        projects.first(where: { $0.projectID == defaultProjectID })?.projectID
        ?? projects.first?.projectID
    }

    private func reconcileAgentSelection() {
      if let selectedProviderID,
        !agentProviders.contains(where: { $0.providerID == selectedProviderID })
      {
        self.selectedProviderID = nil
      }
      if self.selectedProviderID == nil {
        self.selectedProviderID = agentProviders.first?.providerID
      }
      if let selectedInstallationID,
        !agentInstallations.contains(where: { $0.installationID == selectedInstallationID })
      {
        self.selectedInstallationID = nil
      }
      if self.selectedInstallationID == nil {
        self.selectedInstallationID = agentInstallations.first?.installationID
      }
    }

    func setProjectBusy(_ value: Bool) {
      projectBusy = value
      publishDisplay()
    }

    func setAgentBusy(_ value: Bool) {
      if agentBusy && !value { agentOperationRevision &+= 1 }
      agentBusy = value
      publishDisplay()
    }

    func setProjectStatus(_ value: String) {
      projectStatusText = value
      publishDisplay()
    }

    func setAgentStatus(_ value: String) {
      agentStatusText = value
      publishDisplay()
    }
  }
#endif
