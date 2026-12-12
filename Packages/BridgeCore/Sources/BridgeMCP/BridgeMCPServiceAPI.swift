import Foundation

public enum MCPServiceExposureMode: String, Codable, Equatable, Sendable {
  case readOnly = "read-only"
  case full
}
public protocol BridgeMCPServiceAPI: Sendable {
  func serviceImportChatFile(
    _ request: MCPChatFileImportRequest,
    invocationContext: MCPInvocationContext,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectWriteReceipt

  func serviceBeginFileUpload(
    _ request: MCPFileUploadRequest,
    invocationContext: MCPInvocationContext,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPFileTransfer

  func serviceAppendFileUpload(
    transferID: String, offset: Int, dataBase64: String,
    invocationContext: MCPInvocationContext,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPFileTransfer

  func serviceCommitFileUpload(
    transferID: String, clientRequestID: String?,
    invocationContext: MCPInvocationContext,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectWriteReceipt

  func serviceCancelFileUpload(
    transferID: String,
    invocationContext: MCPInvocationContext,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPFileTransfer

  func serviceReadFileChunk(
    _ request: MCPFileChunkRequest,
    invocationContext: MCPInvocationContext,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPFileChunk

  func serviceCustomInstructions(
    deadline: ContinuousClock.Instant
  ) async throws -> String

  func serviceStatus(deadline: ContinuousClock.Instant) async throws -> BridgeStatusSnapshot

  func serviceProjects(
    cursor: String?,
    limit: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectPage

  func serviceProject(
    projectID: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectDetail

  func serviceAgents(
    projectID: String?,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPAgentList

  func serviceProjectCommands(
    projectID: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectCommands

  func serviceSearchProjectFiles(
    projectID: String,
    query: String,
    relativeDirectory: String?,
    caseSensitive: Bool,
    cursor: String?,
    limit: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectFileSearchPage

  func serviceReadProjectFile(
    projectID: String,
    relativePath: String,
    startLine: Int,
    lineCount: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectFileReadPage

  func serviceListProjectDirectory(
    projectID: String,
    relativeDirectory: String?,
    depth: Int,
    kind: String,
    cursor: String?,
    limit: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectDirectoryPage

  func serviceBatchReadProjectFiles(
    projectID: String,
    files: [MCPProjectFileBatchReadItemRequest],
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectFileBatchPage

  func serviceThreads(
    projectID: String,
    cursor: String?,
    limit: Int,
    search: String?,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPThreadPage

  func serviceReadThread(
    projectID: String,
    threadID: String,
    detail: MCPThreadDetail,
    cursor: String?,
    limit: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPThreadReadPage

  func serviceNativeSessionDirectory(
    _ request: MCPNativeSessionDirectoryRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPNativeSessionDirectoryResponse

  func serviceModels(deadline: ContinuousClock.Instant) async throws -> MCPModelList

  func serviceAgentModels(
    installationID: String,
    projectID: String?,
    modelID: String?,
    forceRefresh: Bool,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPAgentModelList

  func serviceListSkills(
    projectID: String?,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPServiceSkillList

  func serviceReadSkill(
    skillName: String,
    projectID: String?,
    subpath: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPServiceSkillDocument

  func serviceRunSkillAction(
    _ request: MCPRunSkillActionRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectCommandReceipt

  func serviceListTasks(
    projectID: String?, cursor: String?, limit: Int, deadline: ContinuousClock.Instant
  ) async throws -> MCPTaskListPage

  func serviceTask(
    taskID: String,
    recentEventLimit: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPServiceTaskSnapshot

  func serviceWaitTask(
    taskID: String,
    timeoutSeconds: Int,
    recentEventLimit: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPServiceTaskWaitResult

  func serviceAnswerUserInput(
    taskID: String,
    inputID: String,
    answers: [String: [String]]?,
    cancelled: Bool,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPServiceTaskMutationReceipt

  func serviceSubmitTask(
    _ submission: MCPServiceTaskSubmission,
    invocationContext: MCPInvocationContext,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPServiceTaskSubmissionReceipt

  func serviceSteerTask(
    taskID: String,
    expectedTurnID: String,
    input: String,
    mode: MCPTaskSteerMode,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPServiceTaskMutationReceipt

  func serviceInterruptTask(
    taskID: String,
    expectedTurnID: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPServiceTaskMutationReceipt

  func serviceProjectChanges(
    projectID: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectChanges

  func serviceProjectPlan(
    projectID: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectPlan

  /// Applies a revision-checked batch; `actor` names the client recorded as the editor.
  func serviceUpdateProjectPlan(
    projectID: String,
    baseRevision: Int64,
    changes: [MCPProjectPlanChange],
    actor: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectPlan

  func serviceDirectWriteFile(
    _ request: MCPDirectWriteRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectWriteReceipt

  func serviceDirectPreviewMutation(
    _ request: MCPDirectMutationRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectMutationPreview

  func serviceDirectApplyMutation(
    _ request: MCPDirectApplyMutationRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectMutationReceipt

  func serviceDirectUndoMutation(
    _ request: MCPDirectUndoMutationRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectMutationReceipt

  func serviceDirectEditFile(
    _ request: MCPDirectEditRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectEditReceipt

  func serviceDirectApplyPatch(
    _ request: MCPDirectPatchRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectPatchReceipt

  func serviceDirectManagePath(
    _ request: MCPDirectManagePathRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectManagePathReceipt

  func serviceDirectExecCommand(
    _ request: MCPDirectExecRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectCommandReceipt

  func serviceListDirectCommands(
    projectID: String?,
    limit: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectCommandPage

  func serviceDirectReadCommand(
    sessionID: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectCommandOutput

  func serviceDirectReadCommand(
    sessionID: String,
    cursor: String?,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectCommandOutput

  func serviceDirectWriteStdin(
    sessionID: String,
    data: String,
    deadline: ContinuousClock.Instant
  ) async throws

  func serviceDirectWriteStdin(
    sessionID: String,
    data: String,
    closeStdin: Bool,
    deadline: ContinuousClock.Instant
  ) async throws

  func serviceDirectInterruptCommand(
    sessionID: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectCommandOutput

  func serviceDirectGitCommit(
    _ request: MCPDirectGitCommitRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectGitCommitReceipt
}

extension BridgeMCPServiceAPI {
  public func serviceProjectPlan(
    projectID: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectPlan {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceUpdateProjectPlan(
    projectID: String,
    baseRevision: Int64,
    changes: [MCPProjectPlanChange],
    actor: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectPlan {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceWaitTask(
    taskID: String,
    timeoutSeconds: Int,
    recentEventLimit: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPServiceTaskWaitResult {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceNativeSessionDirectory(
    _ request: MCPNativeSessionDirectoryRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPNativeSessionDirectoryResponse {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceAnswerUserInput(
    taskID: String,
    inputID: String,
    answers: [String: [String]]?,
    cancelled: Bool,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPServiceTaskMutationReceipt {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceDirectPreviewMutation(
    _ request: MCPDirectMutationRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectMutationPreview {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceDirectApplyMutation(
    _ request: MCPDirectApplyMutationRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectMutationReceipt {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceDirectUndoMutation(
    _ request: MCPDirectUndoMutationRequest,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectMutationReceipt {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceListProjectDirectory(
    projectID: String,
    relativeDirectory: String?,
    depth: Int,
    kind: String,
    cursor: String?,
    limit: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectDirectoryPage {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceBatchReadProjectFiles(
    projectID: String,
    files: [MCPProjectFileBatchReadItemRequest],
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectFileBatchPage {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceDirectReadCommand(
    sessionID: String,
    cursor: String?,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectCommandOutput {
    guard cursor == nil else { throw BridgeMCPQueryError.contractRejected }
    return try await serviceDirectReadCommand(sessionID: sessionID, deadline: deadline)
  }

  public func serviceListDirectCommands(
    projectID: String?,
    limit: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPDirectCommandPage {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceListTasks(
    projectID: String?, cursor: String?, limit: Int, deadline: ContinuousClock.Instant
  ) async throws -> MCPTaskListPage {
    throw BridgeMCPQueryError.contractRejected
  }

  public func serviceAgents(
    projectID: String?,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPAgentList {
    MCPAgentList(agents: [])
  }

  public func serviceAgentModels(
    installationID: String,
    projectID: String?,
    modelID: String?,
    forceRefresh: Bool,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPAgentModelList {
    throw BridgeMCPQueryError.unavailable
  }

  public func serviceCustomInstructions(
    deadline: ContinuousClock.Instant
  ) async throws -> String {
    ""
  }

  public func serviceDirectWriteStdin(
    sessionID: String,
    data: String,
    closeStdin: Bool,
    deadline: ContinuousClock.Instant
  ) async throws {
    guard !closeStdin else { throw BridgeMCPQueryError.contractRejected }
    try await serviceDirectWriteStdin(
      sessionID: sessionID,
      data: data,
      deadline: deadline
    )
  }
}
