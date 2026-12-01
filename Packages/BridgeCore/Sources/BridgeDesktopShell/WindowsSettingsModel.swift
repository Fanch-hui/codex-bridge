#if os(Windows) || os(Linux)
  import BridgeDesktopUI
  import BridgeIPC
  import BridgeMCP
  import BridgeServiceAppCore
  import Foundation

  @MainActor
  final class WindowsSettingsModel {
    let client: any BridgeServiceClientProtocol
    let displayBox: AuxiliaryDisplayBox<WindowsSettingsDisplay>
    let feedback: WindowsDesktopFeedbackStore

    var connectionState: WindowsWorkbenchDisplay.ConnectionState = .idle
    lazy var workbenchSettingsController = makeWorkbenchSettingsController()
    var models: [MCPModelSummary] = []
    var directConfiguration: IPCDirectConfiguration?
    var directCommandProjects: [MCPProjectSummary] = []
    lazy var directCommandChecker = DirectCommandCheckController(
      client: { [weak self] in
        guard let self else { throw BridgeServiceClientError.unavailable }
        return client
      },
      onChange: { [weak self] in self?.publishDisplay() }
    )
    var preferences: IPCModelPreferences?
    var preferenceQueue = CodexPreferencesSaveQueue()
    var modelCatalogGeneration: UInt64 = 0
    private(set) var instructions = ""
    private(set) var directMode = "require"
    private(set) var taskStartMode = "require"
    private(set) var projectWriteConcurrency: Int?
    var isRefreshingModels = false
    var modelError: String?
    var keepServiceRunningAfterExit = true
    var serviceRegistered = false
    private var serviceRegistrationError: String?
    private var operationBusy = false
    var busy: Bool {
      get { operationBusy || preferenceQueue.active != nil || preferenceQueue.pending != nil }
      set { operationBusy = newValue }
    }
    var statusText = "尚未加载设置。"

    init(
      client: any BridgeServiceClientProtocol,
      feedback: WindowsDesktopFeedbackStore
    ) {
      self.client = client
      self.feedback = feedback
      keepServiceRunningAfterExit =
        UserDefaults.standard.object(forKey: "keepServiceRunningAfterAppExit") as? Bool ?? true
      serviceRegistered = DesktopServiceRegistration.isRegistered()
      if !serviceRegistered {
        do {
          try DesktopServiceRegistration.register()
          serviceRegistered = true
        } catch {
          let message = BridgeServiceErrorMessage.message(error)
          serviceRegistrationError = message
          statusText = "后台 Service 自动注册失败：\(message)"
        }
      }
      displayBox = AuxiliaryDisplayBox(
        value: WindowsSettingsDisplay(
          connectionState: .idle,
          modelRows: [],
          modelIDs: [],
          selectedExecutionModelIndex: nil,
          effortValues: [],
          selectedExecutionEffortIndex: nil,
          accessValues: WindowsSettingsModel.accessValues,
          selectedAccessIndex: 0,
          fastModeEnabled: false,
          directApprovalValues: WindowsSettingsModel.approvalValues,
          selectedDirectApprovalIndex: 0,
          taskStartApprovalValues: WindowsSettingsModel.approvalValues,
          selectedTaskStartApprovalIndex: 0,
          customInstructions: "",
          savePreferencesEnabled: false,
          saveInstructionsEnabled: false,
          saveDirectApprovalEnabled: false,
          saveTaskStartApprovalEnabled: false,
          statusText: statusText,
          busy: false,
          isRefreshingModels: false,
          modelError: nil,
          keepServiceRunningAfterExit: keepServiceRunningAfterExit,
          serviceRegistered: serviceRegistered
        )
      )
    }

    nonisolated static let accessValues = ["request-approval", "auto-review", "full-access"]
    nonisolated static let approvalValues = ["require", "auto"]

    func refresh(forceModelRefresh: Bool = false, includeModelCatalog: Bool = true) async {
      guard !busy else { return }
      busy = true
      statusText = "正在读取设置…"
      publishDisplay()
      defer {
        busy = false
        publishDisplay()
      }
      do {
        _ = try await client.status()
        connectionState = .connected
      } catch {
        connectionState = .unavailable
        workbenchSettingsController.invalidate()
        statusText = "设置读取失败：\(BridgeServiceErrorMessage.message(error))"
        publishDisplay()
        return
      }
      await workbenchSettingsController.refresh()
      var failures: [String] = []
      if includeModelCatalog {
        isRefreshingModels = true
        publishDisplay()
        _ = await loadModelCatalog(forceRefresh: forceModelRefresh)
        isRefreshingModels = false
      }
      do {
        directConfiguration = try await client.directConfiguration()
        directCommandProjects = try await client.projects()
      } catch {
        failures.append("Direct 命令规则与项目：\(BridgeServiceErrorMessage.message(error))")
      }
      do {
        instructions = try await client.customInstructions()
      } catch {
        failures.append("自定义指令")
      }
      do {
        directMode = try await client.directApprovalMode()
      } catch {
        failures.append("Direct 审批")
      }
      do {
        taskStartMode = try await client.taskStartApprovalMode()
      } catch {
        failures.append("任务启动审批")
      }
      do {
        projectWriteConcurrency = try await client.projectWriteConcurrency()
      } catch {
        failures.append("同项目并发上限")
      }
      serviceRegistered = DesktopServiceRegistration.isRegistered()
      if serviceRegistered {
        serviceRegistrationError = nil
      } else if let serviceRegistrationError {
        failures.append("后台 Service 自动注册失败：\(serviceRegistrationError)")
      }
      statusText = failures.isEmpty ? "设置已加载。" : "部分设置读取失败：\(failures.joined(separator: "、"))"
      publishDisplay()
    }

    func saveInstructions(_ value: String) async {
      guard connectionState == .connected, !busy else { return }
      guard !value.utf8.contains(0), value.utf8.count <= 32 * 1_024 else {
        let message = "自定义指令不能包含 NUL，且不能超过 32 KiB。"
        statusText = message
        feedback.postAlert(message, title: "自定义指令无法保存")
        publishDisplay()
        return
      }
      busy = true
      statusText = "正在保存自定义指令…"
      publishDisplay()
      defer {
        busy = false
        publishDisplay()
      }
      do {
        try await client.setCustomInstructions(value)
        instructions = value
        statusText = "自定义指令已保存。"
        feedback.postToast(statusText)
      } catch {
        statusText = "自定义指令保存失败：\(BridgeServiceErrorMessage.message(error))"
        feedback.postAlert(statusText)
      }
      publishDisplay()
    }

    func setDirectApprovalMode(_ mode: String) async {
      await setApprovalMode(mode, direct: true)
    }

    func setTaskStartApprovalMode(_ mode: String) async {
      await setApprovalMode(mode, direct: false)
    }

    func setProjectWriteConcurrency(_ limit: Int) async {
      guard (1...4).contains(limit), connectionState == .connected, !busy else { return }
      busy = true
      statusText = "正在保存并发设置…"
      publishDisplay()
      defer {
        busy = false
        publishDisplay()
      }
      do {
        try await client.setProjectWriteConcurrency(limit)
        projectWriteConcurrency = limit
        statusText =
          limit == 1
          ? "同一项目的完整权限 Agent 任务恢复为依次执行。"
          : "同一项目最多同时运行 \(limit) 个完整权限 Agent 任务。"
        feedback.postToast(statusText)
      } catch {
        statusText = "并发设置保存失败：\(BridgeServiceErrorMessage.message(error))"
        feedback.postAlert(statusText)
      }
      publishDisplay()
    }

    func refreshDisplaySnapshot() { publishDisplay() }

    func setWorkbenchEnabled(_ enabled: Bool) async {
      guard connectionState == .connected else { return }
      await workbenchSettingsController.setEnabled(enabled)
    }

    private func makeWorkbenchSettingsController() -> WorkbenchSettingsController {
      WorkbenchSettingsController(
        read: { [weak self] in
          guard let self else { throw BridgeServiceClientError.unavailable }
          return try await self.client.workbenchSettings()
        },
        write: { [weak self] enabled in
          guard let self else { throw BridgeServiceClientError.unavailable }
          return try await self.client.setWorkbenchEnabled(enabled)
        },
        onChange: { [weak self] in self?.publishDisplay() }
      )
    }

    private func setApprovalMode(_ mode: String, direct: Bool) async {
      guard Self.approvalValues.contains(mode), connectionState == .connected, !busy else { return }
      busy = true
      statusText = "正在保存审批设置…"
      publishDisplay()
      defer {
        busy = false
        publishDisplay()
      }
      do {
        if direct {
          try await client.setDirectApprovalMode(mode)
          directMode = mode
        } else {
          try await client.setTaskStartApprovalMode(mode)
          taskStartMode = mode
        }
        statusText = "审批设置已保存。"
        feedback.postToast(statusText)
      } catch {
        statusText = "审批设置保存失败：\(BridgeServiceErrorMessage.message(error))"
        feedback.postAlert(statusText)
      }
      publishDisplay()
    }

    func publishDisplay() {
      let current = preferences
      let modelIDs = models.map(\.modelID)
      let effortValues = availableEffortValues()
      let executionIndex = current.flatMap { modelIDs.firstIndex(of: $0.executionModel) }
      let executionEffortIndex = current.flatMap {
        effortValues.firstIndex(of: $0.executionEffort)
      }
      let accessIndex = current.flatMap { Self.accessValues.firstIndex(of: $0.accessMode) }
      let directIndex = Self.approvalValues.firstIndex(of: directMode)
      let taskIndex = Self.approvalValues.firstIndex(of: taskStartMode)
      let modelOptions = models.map { model in
        BridgeDesktopModelOption(
          modelID: model.modelID,
          displayName: model.displayName,
          reasoningEfforts: model.reasoningEfforts.map {
            BridgeDesktopChoice(id: $0, title: DirectWorkspacePresentation.effortLabel($0))
          },
          defaultReasoningEffort: model.defaultReasoningEffort,
          supportsFastMode: model.supportsFastMode
        )
      }
      let value = WindowsSettingsDisplay(
        connectionState: connectionState,
        modelRows: models.map { "\($0.displayName) · \($0.modelID)" },
        modelIDs: modelIDs,
        selectedExecutionModelIndex: executionIndex,
        effortValues: effortValues,
        selectedExecutionEffortIndex: executionEffortIndex,
        accessValues: Self.accessValues,
        selectedAccessIndex: accessIndex,
        fastModeEnabled: current?.fastModeEnabled ?? false,
        directApprovalValues: Self.approvalValues,
        selectedDirectApprovalIndex: directIndex,
        taskStartApprovalValues: Self.approvalValues,
        selectedTaskStartApprovalIndex: taskIndex,
        customInstructions: instructions,
        savePreferencesEnabled: connectionState == .connected && !busy && current != nil,
        saveInstructionsEnabled: connectionState == .connected && !busy,
        saveDirectApprovalEnabled: connectionState == .connected && !busy,
        saveTaskStartApprovalEnabled: connectionState == .connected && !busy,
        statusText: workbenchSettingsController.state.errorMessage ?? statusText,
        busy: busy,
        isRefreshingModels: isRefreshingModels,
        modelError: modelError,
        executionModel: current?.executionModel ?? "",
        executionEffort: current?.executionEffort ?? "",
        accessMode: current?.accessMode ?? "request-approval",
        directApprovalMode: directMode,
        taskStartApprovalMode: taskStartMode,
        projectWriteConcurrency: projectWriteConcurrency,
        modelOptions: modelOptions,
        workbenchEnabled: workbenchSettingsController.state.enabled ?? true,
        workbenchSettingsLoaded: workbenchSettingsController.state.enabled != nil,
        workbenchSettingsError: workbenchSettingsController.state.errorMessage,
        canChangeWorkbench: connectionState == .connected
          && workbenchSettingsController.state.enabled != nil
          && !workbenchSettingsController.state.isChanging,
        isChangingWorkbench: workbenchSettingsController.state.isChanging,
        keepServiceRunningAfterExit: keepServiceRunningAfterExit,
        serviceRegistered: serviceRegistered,
        direct: directConfiguration.map {
          BridgeDesktopDirectState(
            commandMode: $0.commandMode, allowedCommands: $0.allowedCommands,
            deniedCommands: $0.deniedCommands, usesProjectDefaults: $0.usesProjectDefaults == true,
            canSave: connectionState == .connected && !busy,
            check: BridgeDesktopDirectCheckState(
              projects: directCommandProjects.map {
                BridgeDesktopChoice(id: $0.projectID, title: $0.name)
              },
              canCheck: connectionState == .connected && !busy,
              status: directCommandChecker.state))
        }
      )
      displayBox.store(value)
    }

    private func availableEffortValues() -> [String] {
      let catalog =
        preferences.flatMap { value in
          models.first(where: { $0.modelID == value.executionModel })?.reasoningEfforts
        } ?? []
      return DirectWorkspacePresentation.effortValues(
        catalog: catalog,
        selected: [preferences?.executionEffort].compactMap { $0 }
      )
    }
  }
#endif
