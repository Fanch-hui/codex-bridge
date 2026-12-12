import Foundation

/// Local-only activity summary of one project over the recent reporting window.
public struct BridgeProjectProgressSummary: Codable, Equatable, Sendable {
  public let projectID: String
  public var runningTasks: Int
  public var queuedTasks: Int
  public var awaitingApproval: Int
  public var failedTasks: Int
  public var completedTasks: Int
  public var activeSubagents: Int
  public var failedSubagents: Int
  public var conflictSubagents: Int
  public var workbenchSessions: Int
  public var activeProviderIDs: [String]
  public var lastActivityAt: String?
  public var planItems: Int
  public var planDone: Int
  public var planDoing: Int

  public init(
    projectID: String, runningTasks: Int = 0, queuedTasks: Int = 0, awaitingApproval: Int = 0,
    failedTasks: Int = 0, completedTasks: Int = 0, activeSubagents: Int = 0,
    failedSubagents: Int = 0, conflictSubagents: Int = 0, workbenchSessions: Int = 0,
    activeProviderIDs: [String] = [], lastActivityAt: String? = nil, planItems: Int = 0,
    planDone: Int = 0, planDoing: Int = 0
  ) {
    self.projectID = projectID
    self.runningTasks = runningTasks
    self.queuedTasks = queuedTasks
    self.awaitingApproval = awaitingApproval
    self.failedTasks = failedTasks
    self.completedTasks = completedTasks
    self.activeSubagents = activeSubagents
    self.failedSubagents = failedSubagents
    self.conflictSubagents = conflictSubagents
    self.workbenchSessions = workbenchSessions
    self.activeProviderIDs = activeProviderIDs
    self.lastActivityAt = lastActivityAt
    self.planItems = planItems
    self.planDone = planDone
    self.planDoing = planDoing
  }

  enum CodingKeys: String, CodingKey {
    case projectID = "project_id"
    case runningTasks = "running_tasks"
    case queuedTasks = "queued_tasks"
    case awaitingApproval = "awaiting_approval"
    case failedTasks = "failed_tasks"
    case completedTasks = "completed_tasks"
    case activeSubagents = "active_subagents"
    case failedSubagents = "failed_subagents"
    case conflictSubagents = "conflict_subagents"
    case workbenchSessions = "workbench_sessions"
    case activeProviderIDs = "active_provider_ids"
    case lastActivityAt = "last_activity_at"
    case planItems = "plan_items"
    case planDone = "plan_done"
    case planDoing = "plan_doing"
  }
}

public struct BridgeProjectTimelineEntry: Codable, Equatable, Sendable {
  public let taskID: String
  public let title: String
  public let status: String
  public let providerID: String?
  public let updatedAt: String

  public init(taskID: String, title: String, status: String, providerID: String?, updatedAt: String)
  {
    self.taskID = taskID
    self.title = title
    self.status = status
    self.providerID = providerID
    self.updatedAt = updatedAt
  }

  enum CodingKeys: String, CodingKey {
    case taskID = "task_id"
    case title, status
    case providerID = "provider_id"
    case updatedAt = "updated_at"
  }
}

/// Uncommitted change size of a project's working tree.
public struct BridgeProjectChangeStats: Codable, Equatable, Sendable {
  public let changedFiles: Int
  public let additions: Int
  public let deletions: Int
  public let notGitRepository: Bool

  public init(changedFiles: Int, additions: Int, deletions: Int, notGitRepository: Bool) {
    self.changedFiles = changedFiles
    self.additions = additions
    self.deletions = deletions
    self.notGitRepository = notGitRepository
  }

  enum CodingKeys: String, CodingKey {
    case changedFiles = "changed_files"
    case additions, deletions
    case notGitRepository = "not_git_repository"
  }
}

public struct BridgeProjectProgressDetail: Codable, Equatable, Sendable {
  public let summary: BridgeProjectProgressSummary
  /// Nil when the working tree could not be read in time; the rest of the detail still applies.
  public let changes: BridgeProjectChangeStats?
  public let timeline: [BridgeProjectTimelineEntry]
  public let plan: MCPProjectPlan

  public init(
    summary: BridgeProjectProgressSummary, changes: BridgeProjectChangeStats?,
    timeline: [BridgeProjectTimelineEntry], plan: MCPProjectPlan
  ) {
    self.summary = summary
    self.changes = changes
    self.timeline = timeline
    self.plan = plan
  }
}
