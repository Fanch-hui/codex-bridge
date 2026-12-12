#if os(Windows) || os(Linux)
  import Foundation
  #if os(Windows)
    import WinSDK
  #endif

  /// Shared desktop coordinator. Platform event loops own their native surfaces.
  @MainActor
  public enum CodexBridgeDesktopApplication {
    static var selectedPage = WindowsMainPage.workbench
    /// Opening Connections loads model catalogs once; later visits keep them until refreshed.
    static var connectionModelsLoaded = false
    static var completeExitInProgress = false
    static var completeExitServicePrepared = false
    static var completedServiceExit = false

    #if os(Windows)
      public static func main() async {
        WindowsServiceRegistration.migrateLegacyRegistration()
        let feedback = WindowsDesktopFeedbackStore()
        let model = WindowsWorkbenchModel(feedback: feedback)
        let management = WindowsManagementModel(client: model.client, feedback: feedback)
        let auxiliary = WindowsAuxiliaryRuntime(client: model.client, feedback: feedback)
        startAppUpdateCheck(model: model)
        model.onSkillsMutated = { [weak auxiliary] in
          await auxiliary?.workspace.loadSelectedWorkspace()
        }
        observeConnection(model: model, management: management, auxiliary: auxiliary)
        let ui = WindowsUIThread.shared
        guard
          ui.start(),
          let chat = ui.chatWebView(),
          let desktopUI = ui.desktopUIWebView()
        else { return }
        startMessageCenter()

        // Startup path per platform contract: launch the service when the pipe
        // is not connectable, then connect and load tasks.
        Task {
          await model.startServiceAndConnect()
        }

        while ui.isRunning() {
          let commands = WindowsMainWindow.takePendingCommands()
          for command in commands {
            run(command, model: model, management: management, auxiliary: auxiliary)
          }
          if commands.contains(where: {
            if case .windowVisibilityChanged = $0 { return false }
            return true
          }) {
            model.userDidInteract()
          }
          applyDisplay(
            model: model,
            management: management,
            auxiliary: auxiliary,
            chat: chat,
            desktopUI: desktopUI
          )
          try? await Task.sleep(nanoseconds: 10_000_000)
        }
        stopActivityScheduling()
        messageCenter?.stop()
        model.stopSchedulingForApplicationExit()
        if !completedServiceExit && !auxiliary.settings.keepServiceRunningAfterExit {
          let stopped = await Task.detached { WindowsServiceLauncher.shutdownServiceAndWait() }
            .value
          if !stopped {
            FileHandle.standardError.write(Data("后台服务尚未结束，请查看服务日志。\n".utf8))
          }
        }
        await model.shutdown()
      }

    #endif

    static func observeConnection(
      model: WindowsWorkbenchModel,
      management: WindowsManagementModel,
      auxiliary: WindowsAuxiliaryRuntime
    ) {
      model.onDisconnected = { [weak auxiliary] in
        auxiliary?.settings.workbenchSettingsController.invalidate()
      }
      model.onProjectList = { [weak management] result in management?.applyProjectList(result) }
      model.onServiceChanged = { [weak management] in
        management?.progress.scheduleRefreshForServiceChange()
      }
      management.isProjectsPageActive = { selectedPage == .projects }
      model.onConnected = { [weak model, weak management, weak auxiliary] in
        guard let model, !model.isShuttingDown, let management, let auxiliary else { return }
        Task(priority: .utility) {
          await auxiliary.connections.refresh()
          guard !model.isShuttingDown, model.isLightweightMode == false else { return }
          await management.refreshAgents()
          guard !model.isShuttingDown else { return }
          await auxiliary.agentDefaults.refresh()
        }
        guard model.isLightweightMode == false else { return }
        await auxiliary.settings.workbenchSettingsController.refresh()
        guard !model.isShuttingDown, selectedPage != .overview, selectedPage != .workbench else {
          return
        }
        refresh(page: selectedPage, model: model, management: management, auxiliary: auxiliary)
      }
    }

    static func run(
      _ command: MainWindowCommand,
      model: WindowsWorkbenchModel,
      management: WindowsManagementModel,
      auxiliary: WindowsAuxiliaryRuntime
    ) {
      if runDesktopCommand(command, model: model, management: management, auxiliary: auxiliary) {
        return
      }
      switch command {
      case .windowVisibilityChanged(let visible):
        updateWindowVisibility(visible, model: model)
      case .selectPage(let index):
        guard let page = WindowsMainPage(rawValue: index) else { return }
        selectPage(page, model: model, management: management, auxiliary: auxiliary)
      case .refreshAll:
        refreshAll(model: model, management: management, auxiliary: auxiliary)
      case .switchApplicationMode:
        Task { await model.toggleApplicationModeFromTray() }
      case .toggleModelGateway:
        Task { await model.toggleModelGatewayFromTray() }
      case .quitCompletely:
        beginCompleteExit(model: model)
      case .openApprovals:
        selectPage(.overview, model: model, management: management, auxiliary: auxiliary)
        #if os(Windows)
          if model.isLightweightMode == true {
            WindowsUIThread.shared.desktopUIWebView()?.openLightweightActivity()
          }
        #elseif os(Linux)
          if model.isLightweightMode == true { LinuxDesktopHost.openLightweightActivity() }
        #endif
      case .registerProject(let name, let path):
        Task {
          await registerWorkFolder(
            name: name, path: path, model: model, management: management, auxiliary: auxiliary)
        }
      case .desktopCommand, .registerAgentFromDesktop:
        return
      }
    }

    static func onUI(_ action: @escaping @Sendable () -> Void) {
      DesktopPlatformHost.enqueue(action)
    }

    static func refreshCurrentPage(
      model: WindowsWorkbenchModel,
      management: WindowsManagementModel,
      auxiliary: WindowsAuxiliaryRuntime
    ) {
      let page = selectedPage
      Task {
        if model.connectionState != .connected { await model.startServiceAndConnect() }
        guard model.connectionState == .connected else { return }
        refresh(
          page: page, model: model, management: management, auxiliary: auxiliary,
          forceModelRefresh: true)
      }
    }

    static func refresh(
      page: WindowsMainPage,
      model: WindowsWorkbenchModel,
      management: WindowsManagementModel,
      auxiliary: WindowsAuxiliaryRuntime,
      forceModelRefresh: Bool = false
    ) {
      let fullMode = model.isLightweightMode == false
      switch page {
      case .overview:
        Task {
          await model.refreshServiceStatus()
          if fullMode {
            await model.refreshTasks()
            await management.refresh()
          } else {
            await management.refreshProjects()
          }
          await auxiliary.connections.refresh()
        }
      case .workbench:
        guard fullMode else { return }
        Task {
          async let projects: Void = model.refreshWorkbenchProjects()
          async let settings: Void = auxiliary.settings.workbenchSettingsController.refresh()
          await model.refreshSelectedTask()
          _ = await (projects, settings)
        }
      case .projects:
        Task { await management.refreshProjects() }
        Task { await management.progress.refresh() }
        Task { await auxiliary.workspace.refresh() }
      case .logs:
        Task { await auxiliary.logs.refresh() }
      case .connections:
        let includeModels = fullMode && (forceModelRefresh || !connectionModelsLoaded)
        if fullMode { connectionModelsLoaded = true }
        Task {
          async let clients: Void = auxiliary.connections.refresh()
          if fullMode {
            await management.refreshAgents()
            guard model.isLightweightMode == false, !model.isShuttingDown else { return }
            async let agents: Void = auxiliary.agentDefaults.refresh(
              forceModelRefresh: forceModelRefresh, includeModels: includeModels)
            if includeModels {
              await auxiliary.settings.refreshConnectionPreferences(
                forceModelRefresh: forceModelRefresh)
            }
            await agents
          }
          await clients
        }
      case .settings:
        Task {
          await auxiliary.settings.refresh(includeModelCatalog: false)
        }
      }
    }

    static func refreshAll(
      model: WindowsWorkbenchModel,
      management: WindowsManagementModel,
      auxiliary: WindowsAuxiliaryRuntime
    ) {
      Task {
        await model.connectAndRefresh()
        let lightweight = model.isLightweightMode != false
        if lightweight {
          await management.refreshProjects()
        } else {
          await management.refresh()
        }
        await auxiliary.refreshAll(lightweight: lightweight)
      }
    }

  }
#endif
