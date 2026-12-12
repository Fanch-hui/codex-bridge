import BridgeDomain
import BridgeMCP
import BridgeServiceCore
import Foundation

extension BridgeServiceApplication {
  public func serviceProjectPlan(
    projectID: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectPlan {
    try Self.checkDeadline(deadline)
    let project = try await readableProject(projectID)
    let snapshot = try await mappingPlanErrors {
      try await projects.planSnapshot(projectID: project.id)
    }
    return projectPlanOutput(snapshot)
  }

  public func serviceUpdateProjectPlan(
    projectID: String,
    baseRevision: Int64,
    changes: [MCPProjectPlanChange],
    actor: String,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPProjectPlan {
    try Self.checkDeadline(deadline)
    let project = try await readableProject(projectID)
    let storeChanges = try changes.map(Self.storeChange)
    try Self.checkDeadline(deadline)
    let snapshot = try await mappingPlanErrors {
      try await projects.applyPlanChangesReturningSnapshot(
        projectID: project.id, baseRevision: baseRevision, changes: storeChanges, actor: actor)
    }
    return projectPlanOutput(snapshot)
  }

  func projectPlanOutput(_ snapshot: ServiceProjectPlanSnapshot) -> MCPProjectPlan {
    let plan = snapshot.plan
    let statuses = snapshot.taskStatuses
    return MCPProjectPlan(
      projectID: plan.projectID, goal: plan.goal, revision: plan.revision,
      updatedAt: plan.updatedAt.map(iso8601.string(from:)), updatedBy: plan.updatedBy,
      items: plan.items.map { item in
        MCPProjectPlan.Item(
          itemID: item.itemID, milestone: item.milestone, title: item.title, note: item.note,
          status: item.status.rawValue,
          links: item.links.map {
            MCPProjectPlan.Link(
              kind: $0.kind.rawValue, id: $0.id, status: $0.kind == .task ? statuses[$0.id] : nil)
          },
          updatedAt: iso8601.string(from: item.updatedAt), updatedBy: item.updatedBy)
      })
  }

  private func mappingPlanErrors<T: Sendable>(
    _ body: () async throws -> T
  ) async throws -> T {
    do {
      return try await body()
    } catch ServiceProjectPlanError.revisionConflict(let current) {
      throw BridgeMCPQueryError.projectPlanConflict(currentRevision: current)
    } catch ServiceProjectPlanError.unknownItem {
      throw BridgeMCPQueryError.projectPlanItemNotFound
    } catch is ServiceProjectPlanError {
      throw BridgeMCPQueryError.contractRejected
    } catch ServiceStoreError.unknownProject {
      throw BridgeMCPQueryError.projectNotFound
    }
  }

  static func storeChange(_ change: MCPProjectPlanChange) throws -> ServiceProjectPlanChange {
    switch change {
    case .setGoal(let goal):
      return .setGoal(goal)
    case .add(let title, let note, let milestone, let status, let links, let index):
      return .add(
        title: title, note: note ?? "", milestone: milestone,
        status: try status.map(planStatus) ?? .todo, links: try links.map(planLink), index: index)
    case .update(let itemID, let title, let note, let milestone, let status, let links):
      return .update(
        itemID: itemID, title: title, note: note, milestone: milestone,
        status: try status.map(planStatus), links: try links?.map(planLink))
    case .move(let itemID, let index):
      return .move(itemID: itemID, index: index)
    case .remove(let itemID):
      return .remove(itemID: itemID)
    }
  }

  private static func planStatus(_ raw: String) throws -> ServiceProjectPlanItemStatus {
    guard let status = ServiceProjectPlanItemStatus(rawValue: raw) else {
      throw BridgeMCPQueryError.contractRejected
    }
    return status
  }

  private static func planLink(_ link: MCPProjectPlan.Link) throws -> ServiceProjectPlanLink {
    guard let kind = ServiceProjectPlanLink.Kind(rawValue: link.kind) else {
      throw BridgeMCPQueryError.contractRejected
    }
    return ServiceProjectPlanLink(kind: kind, id: link.id)
  }
}
