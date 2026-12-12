import BridgeDomain
import Foundation

extension ServiceProjectService {
  public func activity(since: Date) async throws -> [String: ServiceProjectActivity] {
    try await store.projectActivity(since: since)
  }

  package func progressSnapshot(
    projectID: ProjectID, since: Date
  ) async throws -> ServiceProjectProgressSnapshot {
    try await store.projectProgressSnapshot(projectID: projectID, since: since)
  }

  package func planSnapshot(projectID: ProjectID) async throws -> ServiceProjectPlanSnapshot {
    try await store.projectPlanSnapshot(projectID: projectID)
  }

  package func applyPlanChangesReturningSnapshot(
    projectID: ProjectID,
    baseRevision: Int64,
    changes: [ServiceProjectPlanChange],
    actor: String
  ) async throws -> ServiceProjectPlanSnapshot {
    try await store.applyProjectPlanChangesReturningSnapshot(
      projectID: projectID, baseRevision: baseRevision, changes: changes, actor: actor,
      now: now())
  }

  public func timelineTasks(
    projectID: ProjectID, since: Date
  ) async throws -> [ServiceProjectTimelineTask] {
    try await store.projectTimelineTasks(projectID: projectID, since: since)
  }

  public func plan(projectID: ProjectID) async throws -> ServiceProjectPlan {
    try await store.projectPlan(projectID: projectID)
  }

  public func applyPlanChanges(
    projectID: ProjectID,
    baseRevision: Int64,
    changes: [ServiceProjectPlanChange],
    actor: String
  ) async throws -> ServiceProjectPlan {
    try await store.applyProjectPlanChanges(
      projectID: projectID, baseRevision: baseRevision, changes: changes, actor: actor,
      now: now())
  }

  /// Current status of each existing task in `taskIDs`, scoped to one project.
  public func taskStatuses(
    projectID: ProjectID, taskIDs: Set<String>
  ) async throws -> [String: String] {
    try await store.taskStatuses(projectID: projectID, taskIDs: taskIDs)
  }
}
