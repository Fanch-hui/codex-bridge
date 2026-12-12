import BridgeDomain
import Foundation
import GRDB

public enum ServiceProjectPlanItemStatus: String, CaseIterable, Codable, Sendable {
  case todo, doing, done, dropped
}

/// A task or workbench session an item points at.
public struct ServiceProjectPlanLink: Codable, Equatable, Hashable, Sendable {
  public enum Kind: String, Codable, Sendable { case task, session }
  public let kind: Kind
  public let id: String

  public init(kind: Kind, id: String) {
    self.kind = kind
    self.id = id
  }
}

public struct ServiceProjectPlanItem: Equatable, Sendable {
  public let itemID: String
  public let milestone: String?
  public let title: String
  public let note: String
  public let status: ServiceProjectPlanItemStatus
  public let links: [ServiceProjectPlanLink]
  public let createdAt: Date
  public let updatedAt: Date
  public let createdBy: String
  public let updatedBy: String
}

public struct ServiceProjectPlan: Equatable, Sendable {
  public let projectID: String
  public let goal: String
  /// 0 while the project has no saved plan.
  public let revision: Int64
  public let updatedAt: Date?
  public let updatedBy: String?
  public let items: [ServiceProjectPlanItem]

  public static func empty(projectID: String) -> ServiceProjectPlan {
    ServiceProjectPlan(
      projectID: projectID, goal: "", revision: 0, updatedAt: nil, updatedBy: nil, items: [])
  }
}

package struct ServiceProjectPlanSnapshot: Sendable {
  package let plan: ServiceProjectPlan
  package let taskStatuses: [String: String]
}

/// One edit in a revision-checked batch. Absent optional fields keep their stored value.
public enum ServiceProjectPlanChange: Equatable, Sendable {
  case setGoal(String)
  case add(
    title: String, note: String = "", milestone: String? = nil,
    status: ServiceProjectPlanItemStatus = .todo, links: [ServiceProjectPlanLink] = [],
    index: Int? = nil)
  case update(
    itemID: String, title: String? = nil, note: String? = nil, milestone: String?? = nil,
    status: ServiceProjectPlanItemStatus? = nil, links: [ServiceProjectPlanLink]? = nil)
  case move(itemID: String, index: Int)
  case remove(itemID: String)
}

public enum ServiceProjectPlanError: Error, Equatable, LocalizedError, Sendable {
  /// The plan changed since `base_revision`; read it again and reapply.
  case revisionConflict(current: Int64)
  case unknownItem(String)
  case invalid(String)

  public var errorDescription: String? {
    switch self {
    case .revisionConflict(let current):
      "The project plan changed (current revision \(current)). Read it again before editing."
    case .unknownItem(let itemID): "The project plan has no item \(itemID)."
    case .invalid(let field): "The project plan value is invalid: \(field)."
    }
  }
}

extension SimpleServiceStore {
  public static let projectPlanItemLimit = 200
  static let projectPlanChangeLimit = 100
  static let projectPlanLinkLimit = 20

  public func projectPlan(projectID: ProjectID) throws -> ServiceProjectPlan {
    try mapPlanErrors {
      try database.read { db in try Self.readPlan(projectID: projectID, in: db) }
    }
  }

  package func projectPlanSnapshot(projectID: ProjectID) throws -> ServiceProjectPlanSnapshot {
    try mapPlanErrors {
      try database.read { db in
        let plan = try Self.readPlan(projectID: projectID, in: db)
        return try Self.planSnapshot(plan, projectID: projectID, in: db)
      }
    }
  }

  /// Applies `changes` atomically when `baseRevision` is the stored revision (0 for no plan yet).
  public func applyProjectPlanChanges(
    projectID: ProjectID,
    baseRevision: Int64,
    changes: [ServiceProjectPlanChange],
    actor: String,
    now: Date = Date()
  ) throws -> ServiceProjectPlan {
    try applyProjectPlanChangesReturningSnapshot(
      projectID: projectID, baseRevision: baseRevision, changes: changes, actor: actor, now: now
    ).plan
  }

  package func applyProjectPlanChangesReturningSnapshot(
    projectID: ProjectID,
    baseRevision: Int64,
    changes: [ServiceProjectPlanChange],
    actor: String,
    now: Date
  ) throws -> ServiceProjectPlanSnapshot {
    guard (1...Self.projectPlanChangeLimit).contains(changes.count) else {
      throw ServiceProjectPlanError.invalid("changes")
    }
    guard (1...128).contains(actor.unicodeScalars.count) else {
      throw ServiceProjectPlanError.invalid("actor")
    }
    try Task.checkCancellation()
    // Use the same timestamp precision for the receipt and for subsequent reads.
    let storedDate = Date(timeIntervalSince1970: now.timeIntervalSince1970)
    return try mapPlanErrors {
      try database.write { db in
        guard try Self.projectRow(id: projectID, in: db) != nil else {
          throw ServiceStoreError.unknownProject(projectID)
        }
        let current = try Self.readPlan(projectID: projectID, in: db)
        guard current.revision == baseRevision else {
          throw ServiceProjectPlanError.revisionConflict(current: current.revision)
        }
        guard current.revision < Int64.max else { throw ServiceStoreError.corruptRecord }
        var draft = ProjectPlanDraft(plan: current)
        for change in changes {
          try draft.apply(change, actor: actor, now: storedDate)
        }
        let updated = ServiceProjectPlan(
          projectID: projectID.rawValue, goal: draft.goal, revision: current.revision + 1,
          updatedAt: storedDate, updatedBy: actor, items: draft.items)
        let snapshot = try Self.planSnapshot(updated, projectID: projectID, in: db)
        try Self.writePlan(updated, replacing: current, in: db)
        return snapshot
      }
    }
  }

  private func mapPlanErrors<T>(_ body: () throws -> T) throws -> T {
    do {
      return try body()
    } catch let error as CancellationError {
      throw error
    } catch let error as ServiceProjectPlanError {
      throw error
    } catch let error as ServiceStoreError {
      throw error
    } catch {
      throw ServiceStoreError.storageFailure
    }
  }

  static func readPlan(projectID: ProjectID, in db: Database) throws -> ServiceProjectPlan {
    guard
      let row = try Row.fetchOne(
        db, sql: "SELECT * FROM bridge_service_project_plans WHERE project_id = ?",
        arguments: [projectID.rawValue])
    else { return .empty(projectID: projectID.rawValue) }
    let decoder = JSONDecoder()
    let items = try Row.fetchAll(
      db,
      sql: "SELECT * FROM bridge_service_project_plan_items WHERE project_id = ? ORDER BY position",
      arguments: [projectID.rawValue]
    ).map { row -> ServiceProjectPlanItem in
      guard let status = ServiceProjectPlanItemStatus(rawValue: row["status"]),
        let links = try? decoder.decode(
          [ServiceProjectPlanLink].self, from: Data((row["links_json"] as String).utf8))
      else { throw ServiceStoreError.corruptRecord }
      return ServiceProjectPlanItem(
        itemID: row["item_id"], milestone: row["milestone"], title: row["title"],
        note: row["note"], status: status, links: links,
        createdAt: Date(timeIntervalSince1970: row["created_at"]),
        updatedAt: Date(timeIntervalSince1970: row["updated_at"]),
        createdBy: row["created_by"], updatedBy: row["updated_by"])
    }
    return ServiceProjectPlan(
      projectID: projectID.rawValue, goal: row["goal"], revision: row["revision"],
      updatedAt: Date(timeIntervalSince1970: row["updated_at"]), updatedBy: row["updated_by"],
      items: items)
  }

  static func planSnapshot(
    _ plan: ServiceProjectPlan, projectID: ProjectID, in db: Database
  ) throws -> ServiceProjectPlanSnapshot {
    let taskIDs = Set(plan.items.lazy.flatMap(\.links).filter { $0.kind == .task }.map(\.id))
    return ServiceProjectPlanSnapshot(
      plan: plan, taskStatuses: try readTaskStatuses(projectID: projectID, taskIDs: taskIDs, in: db)
    )
  }

  private static func writePlan(
    _ plan: ServiceProjectPlan, replacing current: ServiceProjectPlan, in db: Database
  ) throws {
    let id = plan.projectID
    try db.execute(
      sql: """
        INSERT INTO bridge_service_project_plans(project_id, goal, revision, updated_at, updated_by)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(project_id) DO UPDATE SET goal = excluded.goal, revision = excluded.revision,
          updated_at = excluded.updated_at, updated_by = excluded.updated_by
        """,
      arguments: [
        id, plan.goal, plan.revision, plan.updatedAt?.timeIntervalSince1970, plan.updatedBy,
      ])
    // Remove affected positions before filling them so swaps never collide on the unique index.
    for (position, item) in current.items.enumerated()
    where position >= plan.items.count || plan.items[position] != item {
      try db.execute(
        sql: "DELETE FROM bridge_service_project_plan_items WHERE item_id = ?",
        arguments: [item.itemID])
    }
    let linkEncoder = JSONEncoder()
    for (position, item) in plan.items.enumerated()
    where position >= current.items.count || current.items[position] != item {
      let links = String(decoding: try linkEncoder.encode(item.links), as: UTF8.self)
      try db.execute(
        sql: """
          INSERT INTO bridge_service_project_plan_items(item_id, project_id, position, milestone,
            title, note, status, links_json, created_at, updated_at, created_by, updated_by)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          item.itemID, id, position, item.milestone, item.title, item.note, item.status.rawValue,
          links, item.createdAt.timeIntervalSince1970, item.updatedAt.timeIntervalSince1970,
          item.createdBy, item.updatedBy,
        ])
    }
  }
}

/// In-memory edit of one plan, validated change by change before anything is written.
private struct ProjectPlanDraft {
  var goal: String
  var items: [ServiceProjectPlanItem]

  init(plan: ServiceProjectPlan) {
    goal = plan.goal
    items = plan.items
  }

  mutating func apply(_ change: ServiceProjectPlanChange, actor: String, now: Date) throws {
    switch change {
    case .setGoal(let value):
      goal = try Self.text(value, field: "goal", maximum: 2000, allowEmpty: true)
    case .add(let title, let note, let milestone, let status, let links, let index):
      guard items.count < SimpleServiceStore.projectPlanItemLimit else {
        throw ServiceProjectPlanError.invalid("items.limit")
      }
      let item = ServiceProjectPlanItem(
        itemID: "pli-" + UUID().uuidString.lowercased(),
        milestone: try Self.milestone(milestone),
        title: try Self.text(title, field: "title", maximum: 500),
        note: try Self.text(note, field: "note", maximum: 4000, allowEmpty: true),
        status: status, links: try Self.links(links), createdAt: now, updatedAt: now,
        createdBy: actor, updatedBy: actor)
      items.insert(item, at: try Self.index(index ?? items.count, upperBound: items.count))
    case .update(let itemID, let title, let note, let milestone, let status, let links):
      let position = try position(of: itemID)
      let old = items[position]
      items[position] = ServiceProjectPlanItem(
        itemID: old.itemID,
        milestone: try milestone.map(Self.milestone) ?? old.milestone,
        title: try title.map { try Self.text($0, field: "title", maximum: 500) } ?? old.title,
        note: try note.map {
          try Self.text($0, field: "note", maximum: 4000, allowEmpty: true)
        } ?? old.note,
        status: status ?? old.status, links: try links.map(Self.links) ?? old.links,
        createdAt: old.createdAt, updatedAt: now, createdBy: old.createdBy, updatedBy: actor)
    case .move(let itemID, let index):
      let item = items.remove(at: try position(of: itemID))
      items.insert(item, at: try Self.index(index, upperBound: items.count))
    case .remove(let itemID):
      items.remove(at: try position(of: itemID))
    }
  }

  private func position(of itemID: String) throws -> Int {
    guard let index = items.firstIndex(where: { $0.itemID == itemID }) else {
      throw ServiceProjectPlanError.unknownItem(itemID)
    }
    return index
  }

  private static func index(_ value: Int, upperBound: Int) throws -> Int {
    guard (0...upperBound).contains(value) else { throw ServiceProjectPlanError.invalid("index") }
    return value
  }

  private static func text(
    _ value: String, field: String, maximum: Int, allowEmpty: Bool = false
  ) throws -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard allowEmpty || !trimmed.isEmpty, trimmed.unicodeScalars.count <= maximum,
      !trimmed.contains("\0")
    else {
      throw ServiceProjectPlanError.invalid(field)
    }
    return trimmed
  }

  private static func milestone(_ value: String?) throws -> String? {
    guard let value else { return nil }
    let trimmed = try text(value, field: "milestone", maximum: 200, allowEmpty: true)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func links(_ value: [ServiceProjectPlanLink]) throws -> [ServiceProjectPlanLink] {
    var seen = Set<ServiceProjectPlanLink>()
    let unique = value.filter { seen.insert($0).inserted }
    guard unique.count <= SimpleServiceStore.projectPlanLinkLimit,
      unique.allSatisfy({ (1...128).contains($0.id.unicodeScalars.count) && !$0.id.contains("\0") })
    else { throw ServiceProjectPlanError.invalid("links") }
    return unique
  }
}
