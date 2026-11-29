#if os(Windows) || os(Linux)
  import BridgeDesktopUI
  import BridgeIPC
  import BridgeMCP
  import BridgeServiceAppCore

  extension WindowsWorkbenchModel {
    static func sessionItem(
      _ session: WorkbenchSessionItem,
      projectName: String,
      selectedTaskID: String?,
      canSteer: Bool,
      canResume: Bool,
      pendingUserInput: Bool = false
    ) -> BridgeDesktopTaskRow {
      BridgeDesktopTaskPresentation.sessionRow(
        session,
        projectName: projectName,
        selectedTaskID: selectedTaskID,
        canSteer: canSteer,
        canResume: canResume,
        pendingUserInput: pendingUserInput
      )
    }

    static func taskDetail(
      _ task: MCPServiceTaskSnapshot,
      session: WorkbenchSessionItem?,
      projectName: String,
      conversation: TaskConversationModel?,
      permissionRemediation: BridgeDesktopPermissionRemediationState?,
      conversationEntries: [BridgeDesktopConversationEntry]? = nil,
      installations: [IPCAgentInstallationSummary] = [],
      gitState: String? = nil,
      canResume: Bool,
      canSteer: Bool,
      pendingUserInput: Bool = false
    ) -> BridgeDesktopTaskDetail {
      let entries =
        conversationEntries
        ?? (conversation?.entries ?? []).map {
          BridgeDesktopConversationPresentation.entry($0, providerID: task.providerIdentifier)
        }
      return BridgeDesktopTaskPresentation.detail(
        task,
        session: session,
        projectName: projectName,
        modelDisplayName: nil,
        conversation: conversation,
        entries: entries,
        permissionRemediation: permissionRemediation,
        installations: installations,
        canResume: canResume,
        canSteer: canSteer,
        pendingUserInput: pendingUserInput
      )
    }

    static func approvalItem(
      _ item: ApprovalPresentation.Item,
      approvals: [IPCApprovalSummary],
      directApprovals: [IPCPendingDirectApproval],
      tasks: [MCPServiceTaskSnapshot],
      projects: [MCPProjectSummary],
      resolvingApprovalIDs: Set<ApprovalPresentation.Identifier>,
      connected: Bool
    ) -> BridgeDesktopApprovalRow? {
      var approvalsByID: [String: IPCApprovalSummary] = [:]
      approvalsByID.reserveCapacity(approvals.count)
      for approval in approvals { approvalsByID[approval.approvalID] = approval }
      var directApprovalsByID: [String: IPCPendingDirectApproval] = [:]
      directApprovalsByID.reserveCapacity(directApprovals.count)
      for approval in directApprovals { directApprovalsByID[approval.approvalID] = approval }
      var tasksByID: [String: MCPServiceTaskSnapshot] = [:]
      tasksByID.reserveCapacity(tasks.count)
      for task in tasks { tasksByID[task.taskID] = task }
      var projectsByID: [String: MCPProjectSummary] = [:]
      projectsByID.reserveCapacity(projects.count)
      for project in projects { projectsByID[project.projectID] = project }
      return approvalItem(
        item,
        approvalsByID: approvalsByID,
        directApprovalsByID: directApprovalsByID,
        tasksByID: tasksByID,
        projectsByID: projectsByID,
        resolvingApprovalIDs: resolvingApprovalIDs,
        connected: connected
      )
    }

    static func approvalItem(
      _ item: ApprovalPresentation.Item,
      approvalsByID: [String: IPCApprovalSummary],
      directApprovalsByID: [String: IPCPendingDirectApproval],
      tasksByID: [String: MCPServiceTaskSnapshot],
      projectsByID: [String: MCPProjectSummary],
      resolvingApprovalIDs: Set<ApprovalPresentation.Identifier>,
      connected: Bool
    ) -> BridgeDesktopApprovalRow? {
      switch item.id {
      case .task(let approvalID):
        guard let approval = approvalsByID[approvalID] else { return nil }
        let projectID = tasksByID[approval.taskID]?.projectID
        let resolving = resolvingApprovalIDs.contains(.task(approvalID))
        return BridgeDesktopApprovalRow(
          approvalID: approvalID,
          taskID: approval.taskID,
          projectID: projectID,
          kind: approval.kind,
          title: approval.title,
          summary: approval.summary,
          displayCommand: approval.displayCommand,
          relativePaths: approval.relativePaths,
          reason: approval.reason,
          decisionOptions: item.allowDecisions,
          canAllow: connected && !resolving && !item.allowDecisions.isEmpty,
          canDeny: connected && !resolving,
          resolving: resolving,
          oneTimeToolAutoApprovalAvailable: approval.oneTimeToolAutoApprovalAvailable,
          questions: approval.questions?.map {
            BridgeDesktopApprovalQuestion(
              id: $0.id,
              header: $0.header,
              question: $0.question,
              inputType: $0.inputType,
              isOther: $0.isOther,
              isSecret: $0.isSecret,
              allowsMultiple: $0.allowsMultiple,
              isRequired: $0.isRequired,
              options: $0.options.map {
                BridgeDesktopApprovalOption(label: $0.label, description: $0.description)
              }
            )
          } ?? []
        )
      case .direct(let approvalID):
        guard let approval = directApprovalsByID[approvalID] else { return nil }
        let resolving = resolvingApprovalIDs.contains(.direct(approvalID))
        return BridgeDesktopApprovalRow(
          approvalID: approvalID,
          projectID: approval.projectID,
          isDirect: true,
          kind: approval.kind,
          title: "Direct 审批",
          summary: approval.summary,
          reason: projectsByID[approval.projectID].map { "项目：\($0.name)" },
          decisionOptions: ["allow"],
          canAllow: connected && !resolving,
          canDeny: connected && !resolving,
          resolving: resolving
        )
      }
    }

  }
#endif
