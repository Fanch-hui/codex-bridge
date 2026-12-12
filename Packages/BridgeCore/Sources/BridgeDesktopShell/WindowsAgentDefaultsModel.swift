#if os(Windows) || os(Linux)
  import BridgeDesktopUI
  import BridgeIPC
  import BridgeServiceAppCore

  @MainActor
  final class WindowsAgentDefaultsModel {
    let client: any BridgeServiceClientProtocol
    let displayBox: AuxiliaryDisplayBox<WindowsAgentDefaultsDisplay>
    let feedback: WindowsDesktopFeedbackStore

    private(set) var connectionState: WindowsWorkbenchDisplay.ConnectionState = .idle
    private(set) var providers: [IPCAgentProviderSummary] = []
    private(set) var installations: [IPCAgentInstallationSummary] = []
    var models: [IPCAgentModelSummary] = []
    var selectedProviderID: String?
    var selectedInstallationID: String?
    var selectedModelID: String?
    var selectedEffort = ""
    var selectedPermissionMode: String = "full"
    var modelCatalogs: [String: [IPCAgentModelSummary]] = [:]
    struct ModelCatalogScope: Equatable {
      let installationID: String?
      let projectID: String?
      var runtimeKey: String? = nil
    }
    var catalogScopes: [String: ModelCatalogScope] = [:]
    var persistedDefaults: [String: IPCAgentModelDefaultResponse] = [:]
    var pendingDefaults: [String: IPCAgentModelDefaultResponse] = [:]
    var providerErrors: [String: String] = [:]
    var refreshingProviderIDs: Set<String> = []
    var modelRefreshGenerations: [String: UInt64] = [:]
    var saveGenerations: [String: UInt64] = [:]
    var saveTasks: [String: Task<Void, Never>] = [:]
    var savingProviderIDs: Set<String> = []
    /// Project context shared with the workbench; model catalogs are scoped to it.
    var workbenchProjectID: String? {
      didSet {
        guard oldValue != workbenchProjectID else { return }
        for provider in providers
        where AgentModelCatalogResolver.usesWorkbenchProject(
          providerID: provider.providerID)
        {
          let id = provider.providerID
          modelRefreshGenerations[id, default: 0] &+= 1
          refreshingProviderIDs.remove(id)
        }
      }
    }
    var providerBatchGeneration: UInt64 = 0
    var deepSeekDesktopModelScope: String?
    var deepSeekDesktopConnectionErrorCode: String?
    var nativePermissionPolicy: IPCAgentNativePermissionPolicyResponse?
    var nativePermissionInstallationID: String?
    var nativePermissionLoading = false
    var nativePermissionSaving = false
    var nativePermissionError: String?
    var busy = false
    var statusText = "尚未加载 Agent 默认设置。"

    init(
      client: any BridgeServiceClientProtocol,
      feedback: WindowsDesktopFeedbackStore
    ) {
      self.client = client
      self.feedback = feedback
      displayBox = AuxiliaryDisplayBox(
        value: WindowsAgentDefaultsDisplay(
          connectionState: .idle,
          providerRows: [],
          selectedProviderIndex: nil,
          installationRows: [],
          selectedInstallationIndex: nil,
          installationDetailText: "请选择 Agent Provider 和安装记录。",
          modelRows: [],
          modelIDs: [],
          selectedModelIndex: nil,
          effortValues: [""],
          selectedEffortIndex: 0,
          permissionValues: Self.permissionValues(for: nil),
          selectedPermissionIndex: 0,
          refreshModelsEnabled: false,
          saveEnabled: false,
          statusText: statusText
        )
      )
    }

    deinit {
      for task in saveTasks.values {
        task.cancel()
      }
    }

    func refresh(forceModelRefresh: Bool = false, includeModels: Bool = true) async {
      guard !busy else { return }
      busy = true
      let previousStatus = statusText
      statusText = "正在读取 Agent 目录…"
      publishDisplay()
      let projects: IPCProjectListResponse
      do {
        projects = try await client.projectList()
        workbenchProjectID = contextProjectID(in: projects)
        connectionState = .connected
        let catalog = try await client.agentCatalog()
        providers = catalog.providers
        installations = catalog.installations
        reconcileSelection()
        await refreshDeepSeekModelScope()
      } catch {
        statusText = "Agent 默认设置读取失败：\(BridgeServiceErrorMessage.message(error))"
        busy = false
        publishDisplay()
        return
      }
      busy = false
      guard includeModels else {
        statusText = previousStatus
        publishDisplay()
        return
      }
      await refreshAllProviderModels(forceRefresh: forceModelRefresh, projects: projects)
      await refreshNativePermissionPolicy()
    }

    func selectProvider(at index: Int) {
      guard providers.indices.contains(index) else { return }
      selectedProviderID = providers[index].providerID
      selectedInstallationID = availableInstallation(for: selectedProviderID)?.installationID
      models = []
      selectedModelID = nil
      reconcilePermissionMode()
      statusText = "已选择 Provider：\(providers[index].displayName)"
      publishDisplay()
    }

    func selectInstallation(at index: Int) {
      guard installations.indices.contains(index) else { return }
      let installation = installations[index]
      selectedInstallationID = installation.installationID
      selectedProviderID = installation.providerID
      models = []
      selectedModelID = nil
      reconcilePermissionMode()
      statusText = "已选择安装：\(installation.displayName)"
      publishDisplay()
    }

    func refreshDisplaySnapshot() { publishDisplay() }

    /// Keeps the project context while it stays registered; otherwise falls back to the default workspace.
    func contextProjectID(in list: IPCProjectListResponse) -> String? {
      if let workbenchProjectID,
        list.projects.contains(where: { $0.projectID == workbenchProjectID })
      {
        return workbenchProjectID
      }
      return list.projects.first(where: { $0.projectID == list.defaultProjectID })?.projectID
        ?? list.projects.first?.projectID
    }

    func availableInstallation(for providerID: String? = nil)
      -> IPCAgentInstallationSummary?
    {
      let target = providerID ?? selectedProviderID
      if providerID == nil, let selectedInstallationID {
        return installations.first(where: {
          $0.installationID == selectedInstallationID
            && $0.isEnabled && $0.availability == "available" && $0.providerID == target
        })
      }
      let candidates = installations.filter {
        $0.isEnabled && $0.availability == "available" && $0.providerID == target
      }
      return candidates.first { $0.isActive == true } ?? candidates.first
    }

    private func reconcileSelection() {
      if let selectedProviderID, providers.contains(where: { $0.providerID == selectedProviderID })
      {
        // Keep the user's provider selection.
      } else {
        selectedProviderID = providers.first?.providerID
      }
      if let selectedInstallationID,
        installations.contains(where: { $0.installationID == selectedInstallationID })
      {
        reconcilePermissionMode()
        return
      }
      selectedInstallationID = availableInstallation()?.installationID
      reconcilePermissionMode()
    }

    private func reconcilePermissionMode() {
      let values = Self.permissionValues(for: selectedProviderID)
      if !values.contains(selectedPermissionMode) {
        selectedPermissionMode = values[0]
      }
    }

    func publishDisplay() {
      let providerIndex = selectedProviderID.flatMap { id in
        providers.firstIndex { $0.providerID == id }
      }
      let installationIndex = selectedInstallationID.flatMap { id in
        installations.firstIndex { $0.installationID == id }
      }
      let installation = installationIndex.flatMap { installations[$0] }
      let modelIndex = selectedModelID.flatMap { id in models.firstIndex { $0.modelID == id } }
      let effortValues = availableEffortValues()
      let effortIndex = effortValues.firstIndex(of: selectedEffort)
      let permissionValues = Self.permissionValues(for: selectedProviderID)
      let permissionIndex = permissionValues.firstIndex(of: selectedPermissionMode)
      let providerName = providerIndex.map { providers[$0].displayName } ?? "—"
      let desktopProviders = providers.map(WindowsDesktopAgentPresentation.provider)
      let desktopInstallations = installations.map { installation in
        BridgeDesktopConnectionPresentation.installation(
          installation,
          canToggle: !busy
            && (installation.isEnabled || installation.availability == "available"),
          canReprobe: !busy,
          canRemove: !busy
        )
      }
      let desktopModels = models.map(WindowsDesktopAgentPresentation.model)
      let detail =
        installation.map {
          [
            "Provider：\(providerName)",
            "安装：\($0.displayName)",
            "路径：\($0.executablePath)",
            "状态：\(ProjectAgentPresentation.availabilityLabel($0.availability))",
            "版本：\($0.version ?? "未知")",
          ].joined(separator: "\r\n")
        } ?? "尚未登记可用安装。\r\n仍可保存该 Provider 的权限默认值。"
      let value = WindowsAgentDefaultsDisplay(
        connectionState: connectionState,
        providerRows: providers.map { "\($0.displayName) · \($0.providerID)" },
        selectedProviderIndex: providerIndex,
        installationRows: installations.map {
          "\($0.displayName) · \(ProjectAgentPresentation.availabilityLabel($0.availability))"
        },
        selectedInstallationIndex: installationIndex,
        installationDetailText: detail,
        modelRows: models.map { "\($0.displayName) · \($0.modelID)" },
        modelIDs: models.map(\.modelID),
        selectedModelIndex: modelIndex,
        effortValues: effortValues,
        selectedEffortIndex: effortIndex,
        permissionValues: permissionValues,
        selectedPermissionIndex: permissionIndex,
        refreshModelsEnabled: connectionState == .connected && !busy && installation != nil,
        saveEnabled: connectionState == .connected && !busy
          && !refreshingProviderIDs.contains(selectedProviderID ?? ""),
        statusText: statusText,
        providerItems: desktopProviders,
        installationItems: desktopInstallations,
        selectedProviderID: selectedProviderID,
        selectedInstallationID: selectedInstallationID,
        selectedModelID: selectedModelID,
        selectedEffort: selectedEffort,
        selectedPermissionMode: selectedPermissionMode,
        defaultErrorMessage: statusText.hasPrefix("Agent 模型读取失败") ? statusText : nil,
        modelOptions: desktopModels,
        defaultItems: providerDefaultItems(),
        nativePermissionPolicy: desktopNativePermissionPolicy()
      )
      displayBox.store(value)
    }

    func availableEffortValues() -> [String] {
      let catalog =
        selectedModelID.flatMap { modelID in
          models.first(where: { $0.modelID == modelID })?.supportedReasoningEfforts
        } ?? []
      return DirectWorkspacePresentation.effortValues(
        catalog: catalog,
        selected: [selectedEffort],
        includesProviderDefault: true
      )
    }
  }
#endif
