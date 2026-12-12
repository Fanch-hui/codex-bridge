import AppKit
import BridgeDesktopUI
import BridgeMCP
import Foundation

@MainActor
enum BridgeDesktopCommandRouter {
  static func handle(
    _ envelope: BridgeDesktopCommandEnvelope,
    model: BridgeServiceAppModel
  ) {
    switch envelope.command {
    case .checkAppUpdate:
      model.appUpdater.check()
    case .installAppUpdate:
      model.appUpdater.install()
    case .deferAppUpdate:
      model.appUpdater.deferUpdate()
    case .cancelAppUpdate:
      model.appUpdater.cancel()
    case .messageCenterRefresh, .messageCenterLoadMore, .messageCenterSetVisible,
      .messageCenterMarkRead,
      .messageCenterMarkAllRead, .messageCenterSubmitFeedback, .messageCenterReply,
      .messageCenterSelectAttachments, .messageCenterRemoveAttachment,
      .messageCenterPreviewAttachment, .messageCenterOpenAttachment:
      handleMessageCenter(envelope, model: model)
    case .saveDirectConfiguration:
      model.saveDirectConfiguration(envelope.payload.value)
    case .checkDirectCommand:
      model.checkDirectCommand(envelope)
    case .openExternalURL:
      guard let url = BridgeDesktopExternalURL.resolve(envelope.payload.value) else { return }
      NSWorkspace.shared.open(url)
    case .copyTunnelID:
      guard let id = model.serviceStatus?.tunnel.tunnelID, !id.isEmpty else { return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(id, forType: .string)
      model.postToast("已复制 Tunnel ID", symbol: "doc.on.doc")
    case .ready, .requestStateResync:
      return
    case .refresh:
      model.refresh()
    case .refreshModels:
      model.refreshModels()
    case .setCodexExecutable:
      guard
        let path = BridgeDesktopCommandValue.pathText(
          envelope.payload.path,
          maximumUTF8Bytes: BridgeDesktopCommandValue.maximumExecutablePathBytes
        )
      else { return }
      model.setCodexExecutablePath(path.trimmingCharacters(in: .whitespacesAndNewlines))
    case .manageDeepSeekHarnessDesktop:
      guard connected(model) else { return }
      model.manageDeepSeekDesktop(envelope.payload)
    case .openDeepSeekHarnessSession:
      guard connected(model) else { return }
      model.openDeepSeekDesktopSession(envelope.payload)
    case .scanAgents:
      model.scanAgents()
    case .manageNativeAgentSession:
      handleNativeSessionDirectory(envelope.payload, model: model)
    case .continueNativeAgentSession:
      handleNativeSessionContinuation(envelope, model: model)
    case .selectPage:
      guard let navigation = envelope.payload.navigation else { return }
      select(navigation, model: model)
    case .openWorkbench:
      model.selection = .workbench
    case .openProjects:
      model.selection = .projects
    case .openConnections:
      select(.connections, model: model)
    case .openSettings:
      model.selection = .settings
      loadNativePermissionPolicyIfNeeded(model)
    case .openLogs:
      model.selection = .logs
    case .openSystemSettings:
      model.openSystemSettings()
    case .openTask:
      guard let taskID = validatedID(envelope.payload.taskID),
        model.tasks.contains(where: { $0.taskID == taskID })
      else { return }
      model.openTask(taskID)
      model.selection = .workbench
    case .openWorkbenchSession:
      guard validatedID(envelope.payload.sessionID) != nil else { return }
      model.selection = .workbench
    case .browserBack, .browserForward, .browserReload, .selectBrowserSite, .setBrowserEnabled,
      .openBrowserExternally, .loadEarlierConversation, .refreshConversation, .setWorkbenchPanes,
      .setWorkbenchPermissionMode, .selectTask, .refreshTasks, .interruptTask,
      .searchTaskHistory, .selectTaskHistory,
      .stopTask, .deleteTask, .deleteSession, .steerTask, .resumeTask, .restartTask, .handoffTask,
      .submitDSHTask, .submitAgentTask, .embeddedDSH, .providerGateway,
      .providerGatewayCopyConnection, .skillHub, .workbenchWorkspace,
      .resolveApproval, .resolveDirectApproval:
      handleWorkbench(envelope, model: model)
    case .selectProject, .refreshProjects, .registerProject, .removeProject,
      .confirmProjectRootChange,
      .setProjectCommandMode, .saveProjectCommand,
      .removeProjectCommand, .saveProjectBlacklist, .removeProjectBlacklist, .openThread,
      .updateProjectPlan:
      handleProjects(envelope, model: model)
    case .selectLog, .refreshLogs, .setLogSearch, .setLogProjectFilter,
      .setLogKindFilter, .copyLogs:
      handleLogs(envelope, model: model)
    case .setMCPClientEnabled, .refreshMCPClients, .setMCPClientExposure,
      .copyMCPClientConfiguration,
      .configureGeminiCloud, .copyGeminiCloudConfiguration, .refreshGeminiCloud,
      .copyLocalMCPEndpoint,
      .rotateMCPClientCredential, .rotateLocalMCPEndpoint,
      .saveDeepSeekHarnessMCPServer, .deleteDeepSeekHarnessMCPServer,
      .setDeepSeekHarnessMCPServerEnabled, .setAgentMCPScope, .configureTunnel, .setTunnelHTTPProxy,
      .connectTunnel, .disconnectTunnel, .clearTunnel, .connectAgent, .registerAgent,
      .beginAgentRegistration, .saveQoderRuntimeSettings,
      .beginAgentSetup, .refreshAgentSetups, .continueAgentSetup, .probeAgentSetupLogin,
      .cancelAgentSetup,
      .openAgentSetupLogin,
      .selectAgent,
      .setAgentEnabled, .reprobeAgent, .removeAgent, .refreshAgentModels:
      handleConnections(envelope, model: model)
    case .refreshAgentNativePermission, .setAgentNativePermissionMode,
      .addAgentNativePermissionRule, .replaceAgentNativePermissionRule,
      .removeAgentNativePermissionRule, .prepareAgentPermissionRemediation,
      .applyAgentPermissionRemediation:
      handleNativePermissions(envelope, model: model)
    case .saveAgentDefault, .setExecutionModel, .setExecutionEffort, .setAccessMode,
      .setFastMode,
      .setDirectApprovalMode, .setTaskStartApprovalMode, .setProjectWriteConcurrency, .saveSettings,
      .saveCustomInstructions, .registerService, .unregisterService,
      .setKeepServiceRunning, .setWorkbenchEnabled, .updateBrowserViewport:
      handleSettings(envelope, model: model)
    case .dismissFeedback:
      return
    }
  }

  static func select(
    _ navigation: BridgeDesktopNavigation,
    model: BridgeServiceAppModel
  ) {
    guard let selection = BridgeServiceNavigation(rawValue: navigation.rawValue) else { return }
    let changed = model.selection != selection
    model.selection = selection
    if changed, selection == .connections {
      Task { await model.loadConnectionSettings() }
    }
    if selection == .settings { loadNativePermissionPolicyIfNeeded(model) }
  }

  static func validatedID(_ value: String?, maximumBytes: Int = 1_024) -> String? {
    BridgeDesktopCommandValue.nonEmpty(value, maximumUTF8Bytes: maximumBytes)
  }

  static func validatedText(_ value: String?, maximumBytes: Int) -> String? {
    BridgeDesktopCommandValue.text(value, maximumUTF8Bytes: maximumBytes)
  }

  static func connected(_ model: BridgeServiceAppModel) -> Bool {
    model.connectionState == .connected
  }

  static func project(
    _ projectID: String?,
    in model: BridgeServiceAppModel
  ) -> MCPProjectSummary? {
    guard let projectID = validatedID(projectID) else { return nil }
    return model.projects.first { $0.projectID == projectID }
  }

  static func panelURL(_ path: String?, directory: Bool = false) -> URL? {
    guard
      let path = BridgeDesktopCommandValue.pathText(
        path,
        maximumUTF8Bytes: BridgeDesktopCommandValue.maximumPanelPathBytes
      ),
      !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      path.hasPrefix("/")
    else { return nil }
    let url = URL(fileURLWithPath: path).standardizedFileURL
    if directory {
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else { return nil }
    }
    return url
  }
}
