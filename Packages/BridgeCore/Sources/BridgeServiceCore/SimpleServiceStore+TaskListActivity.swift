import BridgeDomain
import Foundation
import GRDB

public struct ServiceTaskListActivity: Sendable {
  public let events: [TaskID: [ServiceTaskEventRecord]]
  public let messages: [TaskID: [ServiceTaskMessageRecord]]
  public let messagesAvailable: Bool
}

extension ServiceStoreSchema {
  /// 查询与部分索引共用同一表达式文本：SQLite 逐项比较 WHERE 子句才会选用部分索引。
  static let nonterminalTaskPredicate = "status NOT IN ('completed', 'failed', 'interrupted')"

  /// 仅含未结束任务的部分索引，让 `nonterminalTasks` 不再随历史任务数线性扫描。
  /// 与其他纯性能索引一致，幂等创建、不改变 schema 版本，旧版本可继续打开数据库。
  static func ensureNonterminalTaskIndex(_ database: DatabaseQueue) throws {
    try database.write { db in
      try db.execute(
        sql: """
          CREATE INDEX IF NOT EXISTS bridge_service_tasks_nonterminal
          ON bridge_service_tasks(updated_at DESC, task_id)
          WHERE \(nonterminalTaskPredicate)
          """
      )
    }
  }
}

extension SimpleServiceStore {
  public func nonterminalTasks() throws -> [ServiceTaskRecord] {
    do {
      return try database.read { db in
        try Row.fetchAll(
          db,
          sql: """
            SELECT * FROM bridge_service_tasks
            WHERE \(ServiceStoreSchema.nonterminalTaskPredicate)
            ORDER BY updated_at DESC, task_id
            """
        ).map(Self.decodeTask)
      }
    } catch let error as ServiceStoreError {
      throw error
    } catch {
      throw ServiceStoreError.storageFailure
    }
  }

  public func taskListActivity(taskIDs: [TaskID]) throws -> ServiceTaskListActivity {
    guard taskIDs.count <= 500 else {
      throw ServiceStoreError.invalidArgument("tasks.limit")
    }
    guard !taskIDs.isEmpty else {
      return ServiceTaskListActivity(events: [:], messages: [:], messagesAvailable: true)
    }
    let ids = Set(taskIDs)
    do {
      return try database.read { db in
        let events = try Self.recentActivity(
          for: ids, in: db,
          sql: """
            SELECT * FROM bridge_service_task_events
            WHERE task_id = ? ORDER BY event_id DESC LIMIT 6
            """, decode: Self.decodeEvent)
        // Older stores can still supply events when the optional message history is unavailable.
        let messages = try? Self.recentActivity(
          for: ids, in: db,
          sql: """
            SELECT * FROM bridge_service_task_messages
            WHERE task_id = ? AND role = 'agent'
            ORDER BY updated_at DESC, message_id DESC LIMIT 8
            """, decode: Self.decodeTaskMessage)
        return ServiceTaskListActivity(
          events: events, messages: messages ?? [:], messagesAvailable: messages != nil)
      }
    } catch let error as ServiceStoreError {
      throw error
    } catch {
      throw ServiceStoreError.storageFailure
    }
  }

  // Each index seek stops at the per-task limit, even when the task has a long history.
  private static func recentActivity<Value>(
    for taskIDs: Set<TaskID>, in db: Database, sql: String, decode: (Row) throws -> Value
  ) throws -> [TaskID: [Value]] {
    let statement = try db.cachedStatement(sql: sql)
    var result: [TaskID: [Value]] = [:]
    for id in taskIDs {
      let cursor = try Row.fetchCursor(statement, arguments: [id.rawValue])
      var values: [Value] = []
      while let row = try cursor.next() {
        values.append(try decode(row))
      }
      if !values.isEmpty { result[id] = values.reversed() }
    }
    return result
  }
}
