import BridgeIPC
import BridgeMCP
import BridgeServiceAppCore
import Foundation

public enum BridgeDesktopTaskPresentation {
  public static func statusLabel(
    _ task: MCPServiceTaskSnapshot, canContinue: Bool, pendingUserInput: Bool
  ) -> String {
    pendingUserInput
      ? "等待回答"
      : WorkbenchTaskTextPresentation.sessionStatusLabel(task.status, canContinue: canContinue)
  }

  /// "<model> · <effort title>"; `displayName` replaces the raw model identifier when known.
  public static func modelLabel(
    _ task: MCPServiceTaskSnapshot, displayName: String?
  ) -> String? {
    guard
      let name = (displayName ?? task.executionModel)?
        .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
    else { return nil }
    guard let effort = task.executionEffort?.trimmingCharacters(in: .whitespacesAndNewlines),
      !effort.isEmpty
    else { return name }
    return "\(name) · \(BridgeDesktopPresentation.extendedReasoningTitle(effort))"
  }

  public static func activity(_ task: MCPServiceTaskSnapshot) -> [BridgeDesktopActivityRow] {
    task.recentActivity.map {
      BridgeDesktopActivityRow(
        id: "\(task.taskID)-activity-\($0.sequence)",
        sequence: $0.sequence,
        kind: $0.kind,
        summary: $0.summary,
        occurredAt: $0.occurredAt
      )
    }
  }

  public static func sessionRow(
    _ session: WorkbenchSessionItem, projectName: String, selectedTaskID: String?,
    canSteer: Bool, canResume: Bool, pendingUserInput: Bool
  ) -> BridgeDesktopTaskRow {
    let task = session.latestTask
    return BridgeDesktopTaskRow(
      taskID: task.taskID,
      sessionID: session.sessionID,
      title: WorkbenchTaskTextPresentation.sessionMenuTitle(
        title: session.title, turnCount: session.turnCount),
      projectID: task.projectID,
      projectName: projectName,
      source: task.sourceDisplayName,
      sourceKinds: session.sourceKinds,
      provider: task.providerDisplayName,
      providerID: task.providerIdentifier,
      status: statusLabel(task, canContinue: canResume, pendingUserInput: pendingUserInput),
      updatedAt: task.updatedAt,
      turnCount: session.turnCount,
      selected: session.tasks.contains(where: { $0.taskID == selectedTaskID }),
      isRunning: task.isRunning,
      isActive: task.isActive,
      canInterrupt: TaskInspectorPresentation.canInterrupt(task),
      canStop: task.isActive,
      canSteer: canSteer,
      canResume: canResume,
      canRestart: task.canRestart,
      canDelete: session.tasks.allSatisfy { $0.isTerminal }
    )
  }

  @MainActor
  public static func detail(
    _ task: MCPServiceTaskSnapshot, session: WorkbenchSessionItem?, projectName: String,
    modelDisplayName: String?, conversation: TaskConversationModel?,
    entries: [BridgeDesktopConversationEntry],
    permissionRemediation: BridgeDesktopPermissionRemediationState?,
    installations: [IPCAgentInstallationSummary],
    canResume: Bool, canSteer: Bool, pendingUserInput: Bool
  ) -> BridgeDesktopTaskDetail {
    let resolvedSession =
      session
      ?? WorkbenchSessionItem(
        sessionID: task.effectiveSessionID ?? task.taskID,
        providerID: task.providerIdentifier,
        providerDisplayName: task.providerDisplayName,
        providerSystemImage: task.providerSystemImage,
        projectID: task.projectID,
        tasks: [task]
      )
    let failure = task.failurePresentation
    return BridgeDesktopTaskDetail(
      taskID: task.taskID,
      sessionID: resolvedSession.sessionID,
      title: WorkbenchTaskTextPresentation.sessionMenuTitle(
        title: resolvedSession.title, turnCount: resolvedSession.turnCount),
      projectName: projectName,
      source: task.sourceDisplayName,
      sourceKind: task.workbenchSourceKind.rawValue,
      status: statusLabel(task, canContinue: canResume, pendingUserInput: pendingUserInput),
      isTerminal: task.isTerminal,
      provider: task.providerDisplayName,
      providerID: task.providerIdentifier,
      model: modelLabel(task, displayName: modelDisplayName),
      installationID: task.installationID,
      executionModel: task.executionModel,
      executionEffort: task.executionEffort,
      permissionMode: task.permissionMode,
      currentStep: task.currentStep,
      usage: task.usage,
      resultSummary: task.resultSummary,
      failureCode: task.failureCode,
      failureReason: failure?.reason,
      failureNextAction: failure?.nextAction,
      failureDiagnostic: failure?.diagnostic,
      changedFiles: task.changedFiles,
      attachmentPaths: task.attachmentPaths,
      activity: activity(task),
      conversation: entries,
      conversationState: BridgeDesktopConversationState(
        conversation: conversation,
        activity: CodexActivityPresentation(
          task: task,
          activity: conversation?.activity ?? .idle,
          pendingUserInput: pendingUserInput,
          canContinue: canResume
        )
      ),
      canInterrupt: TaskInspectorPresentation.canInterrupt(task),
      canStop: task.isActive,
      canSteer: canSteer,
      canOpenNativeSession: task.canOpenNativeSession,
      permissionRemediation: permissionRemediation,
      turnCount: resolvedSession.turnCount,
      canResume: canResume,
      canRestart: task.canRestart,
      queuePosition: task.queuePosition,
      queueOccupantTaskID: task.queueOccupantTaskID,
      queueRequestedAt: task.queueRequestedAt,
      handoffPrompt: task.isTerminal
        ? "请先生成服务端交接预览；确认前不会发送任务。" : nil,
      handoffProviders: TaskHandoffSummary.providers(
        excluding: task.providerIdentifier, installations: installations
      ).map { BridgeDesktopChoice(id: $0.id, title: $0.name) },
      updatedAt: task.updatedAt
    )
  }
}
