import BridgeDesktopUI
import BridgeIPC
import BridgeMCP
import BridgeServiceAppCore

extension BridgeDesktopUIStateBuilder {
  static func selectedTask(
    from model: BridgeServiceAppModel
  ) -> BridgeDesktopTaskDetail? {
    guard let taskID = model.selectedTaskID,
      let task = model.tasks.first(where: { $0.taskID == taskID })
    else { return nil }
    let entries = model.desktopConversationPresentationCache.update(
      taskID: task.taskID,
      providerID: task.providerIdentifier,
      entries: model.conversation?.entries ?? []
    )
    return taskDetail(task, conversation: model.conversation, entries: entries, model: model)
  }

  /// Split-view panes, built like the selected task from each pane's own conversation.
  static func paneTasks(from model: BridgeServiceAppModel) -> [BridgeDesktopTaskDetail]? {
    let ids = model.paneConversations.paneTaskIDs
    guard !ids.isEmpty else { return nil }
    return ids.compactMap { taskID in
      guard let task = model.tasks.first(where: { $0.taskID == taskID }) else { return nil }
      let conversation = model.paneConversations.conversation(for: taskID)
      var cache =
        model.panePresentationCaches[taskID] ?? BridgeDesktopConversationPresentationCache()
      let entries = cache.update(
        taskID: taskID, providerID: task.providerIdentifier,
        entries: conversation?.entries ?? [])
      model.panePresentationCaches[taskID] = cache
      return taskDetail(task, conversation: conversation, entries: entries, model: model)
    }
  }

  private static func taskDetail(
    _ task: MCPServiceTaskSnapshot,
    conversation: TaskConversationModel?,
    entries: [BridgeDesktopConversationEntry],
    model: BridgeServiceAppModel
  ) -> BridgeDesktopTaskDetail {
    let sessionTasks = WorkbenchSessionCatalog.sessionTasks(for: task, in: model.tasks)
    let session = WorkbenchSessionCatalog.sessions(tasks: sessionTasks).first
    return BridgeDesktopTaskPresentation.detail(
      task,
      session: session,
      projectName: model.projectName(for: task.projectID),
      modelDisplayName: taskModelDisplayName(task, model: model),
      conversation: conversation,
      entries: entries,
      permissionRemediation: permissionRemediation(for: task, model: model),
      installations: model.agentInstallations,
      canResume: canResume(task, model: model),
      canSteer: TaskInspectorPresentation.canSteer(
        task,
        providerSupportsSteer: TaskInspectorPresentation.supportsConversationInsertion(
          task, providers: model.agentProviders, installations: model.agentInstallations)
      ),
      pendingUserInput: model.approvals.contains {
        $0.taskID == task.taskID && $0.kind == "user_input"
      }
    )
  }

  private static func taskModelDisplayName(
    _ task: MCPServiceTaskSnapshot,
    model: BridgeServiceAppModel
  ) -> String? {
    if task.isCodexTask {
      return model.models.first(where: { $0.modelID == task.executionModel })?.displayName
    }
    return model.agentModelOptions(for: task.providerIdentifier)
      .first(where: { $0.modelID == task.executionModel })?.displayName
  }
}
