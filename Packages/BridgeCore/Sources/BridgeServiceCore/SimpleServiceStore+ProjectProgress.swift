import BridgeDomain
import Foundation
import GRDB

/// Per-project activity counts derived from existing task, subagent and workbench records.
public struct ServiceProjectActivity: Equatable, Sendable {
  public let projectID: String
  public var runningTasks = 0
  public var queuedTasks = 0
  public var awaitingApproval = 0
  /// Failed or unknown tasks updated inside the reporting window; user interruptions are not failures.
  public var failedTasks = 0
  public var completedTasks = 0
  public var activeSubagents = 0
  public var failedSubagents = 0
  public var conflictSubagents = 0
  public var workbenchSessions = 0
  public var activeProviderIDs: [String] = []
  public var lastActivityAt: Date?
  /// Plan items that are not dropped, and how many of them are done or in progress.
  public var planItems = 0
  public var planDone = 0
  public var planDoing = 0

  public init(projectID: String) {
    self.projectID = projectID
  }
}

/// One task in a project's recent timeline.
public struct ServiceProjectTimelineTask: Equatable, Sendable {
  public let taskID: String
  public let prompt: String
  public let status: String
  public let providerID: String?
  public let createdAt: Date
  public let updatedAt: Date
}

package struct ServiceProjectProgressSnapshot: Sendable {
  package let activity: ServiceProjectActivity
  package let timeline: [ServiceProjectTimelineTask]
  package let plan: ServiceProjectPlanSnapshot
}

extension SimpleServiceStore {
  static let projectTimelineLimit = 100

  /// Aggregates activity for every project with records since `since`; running work counts regardless of age.
  public func projectActivity(since: Date) throws -> [String: ServiceProjectActivity] {
    do {
      return try database.read {
        try Self.readProjectActivity(projectID: nil, since: since, in: $0)
      }
    } catch {
      throw ServiceStoreError.storageFailure
    }
  }

  package func projectProgressSnapshot(
    projectID: ProjectID, since: Date
  ) throws -> ServiceProjectProgressSnapshot {
    do {
      return try database.read { db in
        let activities = try Self.readProjectActivity(projectID: projectID, since: since, in: db)
        let timeline = try Self.readTimelineTasks(projectID: projectID, since: since, in: db)
        let plan = try Self.readPlan(projectID: projectID, in: db)
        return ServiceProjectProgressSnapshot(
          activity: activities[projectID.rawValue]
            ?? ServiceProjectActivity(projectID: projectID.rawValue),
          timeline: timeline,
          plan: try Self.planSnapshot(plan, projectID: projectID, in: db)
        )
      }
    } catch let error as ServiceStoreError {
      throw error
    } catch {
      throw ServiceStoreError.storageFailure
    }
  }

  private static func readProjectActivity(
    projectID: ProjectID?, since: Date, in db: Database
  ) throws -> [String: ServiceProjectActivity] {
    let window = since.timeIntervalSince1970
    let taskScope = projectID == nil ? "" : " WHERE t.project_id = ?"
    let projectFilter = projectID == nil ? "" : " WHERE project_id = ?"
    let andFilter = projectID == nil ? "" : " AND project_id = ?"
    func scopedArguments(_ values: StatementArguments) -> StatementArguments {
      projectID.map { values + [$0.rawValue] } ?? values
    }

    var result: [String: ServiceProjectActivity] = [:]
    func update(_ projectID: String, _ change: (inout ServiceProjectActivity) -> Void) {
      var activity = result[projectID] ?? ServiceProjectActivity(projectID: projectID)
      change(&activity)
      result[projectID] = activity
    }
    func touch(_ activity: inout ServiceProjectActivity, _ seconds: Double?) {
      guard let seconds else { return }
      let date = Date(timeIntervalSince1970: seconds)
      if activity.lastActivityAt.map({ date > $0 }) ?? true { activity.lastActivityAt = date }
    }

    for row in try Row.fetchAll(
      db, sql: taskActivitySQL + taskScope + " GROUP BY t.project_id",
      arguments: scopedArguments([window, window]))
    {
      update(row["project_id"]) { activity in
        activity.runningTasks = row["running"]
        activity.queuedTasks = row["queued"]
        activity.awaitingApproval = row["approval"]
        activity.failedTasks = row["failed"]
        activity.completedTasks = row["completed"]
        let providers: String? = row["providers"]
        activity.activeProviderIDs = (providers ?? "").split(separator: ",").map(String.init)
          .sorted()
        touch(&activity, row["last_activity"])
      }
    }
    for row in try Row.fetchAll(
      db, sql: subagentActivitySQL + projectFilter + " GROUP BY project_id",
      arguments: scopedArguments([window]))
    {
      update(row["project_id"]) { activity in
        activity.activeSubagents = row["active"]
        activity.failedSubagents = row["failed"]
        activity.conflictSubagents = row["conflicts"]
        touch(&activity, row["last_activity"])
      }
    }
    for row in try Row.fetchAll(
      db,
      sql: """
        SELECT project_id, COUNT(*) AS sessions, MAX(updated_at) AS last_activity
        FROM bridge_service_workbench_conversations
        WHERE project_id IS NOT NULL AND updated_at >= ?\(andFilter)
        GROUP BY project_id
        """,
      arguments: scopedArguments([window])
    ) {
      update(row["project_id"]) { activity in
        activity.workbenchSessions = row["sessions"]
        touch(&activity, row["last_activity"])
      }
    }
    for row in try Row.fetchAll(
      db,
      sql: """
        SELECT project_id, COUNT(*) AS items,
          SUM(CASE WHEN status = 'done' THEN 1 ELSE 0 END) AS done,
          SUM(CASE WHEN status = 'doing' THEN 1 ELSE 0 END) AS doing
        FROM bridge_service_project_plan_items WHERE status != 'dropped'\(andFilter)
        GROUP BY project_id
        """,
      arguments: scopedArguments([])
    ) {
      update(row["project_id"]) { activity in
        activity.planItems = row["items"]
        activity.planDone = row["done"]
        activity.planDoing = row["doing"]
      }
    }
    return result
  }

  /// Tasks of one project updated since `since`, newest first.
  public func projectTimelineTasks(
    projectID: ProjectID,
    since: Date
  ) throws -> [ServiceProjectTimelineTask] {
    do {
      return try database.read {
        try Self.readTimelineTasks(projectID: projectID, since: since, in: $0)
      }
    } catch let error as ServiceStoreError {
      throw error
    } catch {
      throw ServiceStoreError.storageFailure
    }
  }

  private static func readTimelineTasks(
    projectID: ProjectID, since: Date, in db: Database
  ) throws -> [ServiceProjectTimelineTask] {
    try Row.fetchAll(
      db,
      sql: """
        SELECT task_id, prompt, status, provider_id, created_at, updated_at
        FROM bridge_service_tasks
        WHERE project_id = ? AND updated_at >= ?
        ORDER BY updated_at DESC, task_id
        LIMIT ?
        """,
      arguments: [projectID.rawValue, since.timeIntervalSince1970, projectTimelineLimit]
    ).map { row in
      ServiceProjectTimelineTask(
        taskID: row["task_id"],
        prompt: row["prompt"],
        status: row["status"],
        providerID: row["provider_id"],
        createdAt: Date(timeIntervalSince1970: row["created_at"]),
        updatedAt: Date(timeIntervalSince1970: row["updated_at"])
      )
    }
  }

  public func taskStatuses(projectID: ProjectID, taskIDs: Set<String>) throws -> [String: String] {
    do {
      return try database.read {
        try Self.readTaskStatuses(projectID: projectID, taskIDs: taskIDs, in: $0)
      }
    } catch {
      throw ServiceStoreError.storageFailure
    }
  }

  static func readTaskStatuses(
    projectID: ProjectID, taskIDs: Set<String>, in db: Database
  ) throws -> [String: String] {
    guard !taskIDs.isEmpty else { return [:] }
    let ids = String(decoding: try JSONEncoder().encode(taskIDs), as: UTF8.self)
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT task_id, status FROM bridge_service_tasks
        WHERE project_id = ? AND task_id IN (SELECT value FROM json_each(?))
        """,
      arguments: [projectID.rawValue, ids]
    )
    return Dictionary(uniqueKeysWithValues: rows.map { ($0["task_id"], $0["status"]) })
  }

  // Queued tasks sit in the queue table whatever their status, so they are counted apart.
  private static let taskActivitySQL = """
    SELECT t.project_id AS project_id,
      SUM(CASE WHEN q.task_id IS NULL AND t.status IN ('starting', 'running')
        THEN 1 ELSE 0 END) AS running,
      SUM(CASE WHEN q.task_id IS NOT NULL THEN 1 ELSE 0 END) AS queued,
      SUM(CASE WHEN q.task_id IS NULL
        AND t.status IN ('awaiting_local_approval', 'waiting_for_codex_approval')
        THEN 1 ELSE 0 END) AS approval,
      SUM(CASE WHEN t.status IN ('failed', 'unknown') AND t.updated_at >= ?
        THEN 1 ELSE 0 END) AS failed,
      SUM(CASE WHEN t.status = 'completed' AND t.updated_at >= ? THEN 1 ELSE 0 END) AS completed,
      GROUP_CONCAT(DISTINCT CASE WHEN q.task_id IS NULL
        AND t.status IN ('starting', 'running', 'waiting_for_codex_approval')
        THEN t.provider_id END) AS providers,
      MAX(t.updated_at) AS last_activity
    FROM bridge_service_tasks t
    LEFT JOIN bridge_service_task_queue q ON q.task_id = t.task_id
    """

  private static let subagentActivitySQL = """
    SELECT project_id,
      SUM(CASE WHEN phase IN ('queued', 'dispatching', 'running', 'unknown', 'delivery_unknown')
        THEN 1 ELSE 0 END) AS active,
      SUM(CASE WHEN phase = 'failed' AND updated_at >= ? THEN 1 ELSE 0 END) AS failed,
      SUM(CASE WHEN repair_conflict = 1 AND settled_at IS NULL THEN 1 ELSE 0 END) AS conflicts,
      MAX(updated_at) AS last_activity
    FROM bridge_service_subagent_rounds
    """
}
