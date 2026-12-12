import BridgeDomain
import BridgeMCP
import BridgeServiceCore
import Foundation

extension BridgeServiceApplication {
  /// Matches the task event log retention, so the timeline never outlives its source records.
  static let projectProgressWindow: TimeInterval = 7 * 24 * 60 * 60
  static let projectTimelineTitleLimit = 160

  /// One summary per registered project, including idle ones.
  public func serviceProjectProgress(
    deadline: ContinuousClock.Instant
  ) async throws -> [BridgeProjectProgressSummary] {
    try Self.checkDeadline(deadline)
    let registered = try await projects.projects()
    let activity = try await projects.activity(since: progressWindowStart())
    return registered.map { project in
      summary(
        activity[project.id.rawValue] ?? ServiceProjectActivity(projectID: project.id.rawValue))
    }
  }

  public func serviceProjectProgressDetail(
    projectID: String,
    deadline: ContinuousClock.Instant
  ) async throws -> BridgeProjectProgressDetail {
    try Self.checkDeadline(deadline)
    let project = try await readableProject(projectID)
    let snapshot = try await projects.progressSnapshot(
      projectID: project.id, since: progressWindowStart())
    try Self.checkDeadline(deadline)
    // Change stats are optional: a slow or broken repository must not hide the rest of the page.
    let changes = try? await mutations.changeSummary(
      projectID: project.id, deadline: deadline)
    try Task.checkCancellation()
    return BridgeProjectProgressDetail(
      summary: summary(snapshot.activity),
      changes: changes.map {
        BridgeProjectChangeStats(
          changedFiles: $0.changedFiles, additions: $0.additions, deletions: $0.deletions,
          notGitRepository: $0.notGitRepository)
      },
      timeline: snapshot.timeline.map { task in
        BridgeProjectTimelineEntry(
          taskID: task.taskID, title: Self.timelineTitle(task.prompt), status: task.status,
          providerID: task.providerID, updatedAt: iso8601.string(from: task.updatedAt))
      },
      plan: projectPlanOutput(snapshot.plan)
    )
  }

  private func progressWindowStart() -> Date {
    Date().addingTimeInterval(-Self.projectProgressWindow)
  }

  private func summary(_ activity: ServiceProjectActivity) -> BridgeProjectProgressSummary {
    BridgeProjectProgressSummary(
      projectID: activity.projectID, runningTasks: activity.runningTasks,
      queuedTasks: activity.queuedTasks, awaitingApproval: activity.awaitingApproval,
      failedTasks: activity.failedTasks, completedTasks: activity.completedTasks,
      activeSubagents: activity.activeSubagents, failedSubagents: activity.failedSubagents,
      conflictSubagents: activity.conflictSubagents,
      workbenchSessions: activity.workbenchSessions,
      activeProviderIDs: activity.activeProviderIDs,
      lastActivityAt: activity.lastActivityAt.map(iso8601.string(from:)),
      planItems: activity.planItems, planDone: activity.planDone, planDoing: activity.planDoing)
  }

  /// The first non-empty prompt line, bounded for list display.
  static func timelineTitle(_ prompt: String) -> String {
    let line =
      prompt.split(whereSeparator: \.isNewline)
      .lazy.map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty } ?? ""
    guard line.count > projectTimelineTitleLimit else { return line }
    return String(line.prefix(projectTimelineTitleLimit)) + "…"
  }
}
