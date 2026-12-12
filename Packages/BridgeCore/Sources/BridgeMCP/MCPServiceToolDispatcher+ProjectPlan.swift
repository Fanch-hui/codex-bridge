import Foundation
import MCP

struct ServiceProjectPlanOutput: Codable, Sendable {
  let schemaVersion = 1
  let plan: MCPProjectPlan
  let nextCursor: String?

  private enum CodingKeys: String, CodingKey {
    case schemaVersion = "schema_version"
    case plan
    case nextCursor = "next_cursor"
  }
}

extension MCPServiceToolDispatcher {
  func callProjectPlan(
    _ name: MCPServiceToolName,
    arguments: [String: Value]?
  ) async throws -> CallTool.Result {
    switch name {
    case .getProjectPlan:
      let values = try StrictToolArguments(
        arguments, allowed: ["project_id", "cursor"], required: ["project_id"])
      let projectID = try values.requiredIdentifier("project_id", maximumUTF8Bytes: 128)
      let cursor = try values.optionalIdentifier("cursor", maximumUTF8Bytes: 224)
      let deadline = clock.now.advanced(by: deadlines.read)
      let plan = try await withToolDeadline(until: deadline) {
        try await service.serviceProjectPlan(projectID: projectID, deadline: deadline)
      }
      let offset = try Self.planOffset(cursor, for: plan)
      return try encodePlanPage(plan, offset: offset)
    case .updateProjectPlan:
      let values = try StrictToolArguments(
        arguments, allowed: ["project_id", "base_revision", "operations"],
        required: ["project_id", "base_revision", "operations"])
      let projectID = try values.requiredIdentifier("project_id", maximumUTF8Bytes: 128)
      guard let baseRevision = try values.optionalNonnegativeInteger("base_revision") else {
        throw MCPError.invalidParams("Argument 'base_revision' is required.")
      }
      let changes = try values.requiredObjectArray("operations", maximumCount: 100)
        .map(Self.planChange)
      let deadline = clock.now.advanced(by: deadlines.mutation)
      let plan = try await withToolDeadline(until: deadline) {
        try await service.serviceUpdateProjectPlan(
          projectID: projectID, baseRevision: baseRevision, changes: changes,
          actor: clientID.rawValue, deadline: deadline)
      }
      return try encodePlanPage(plan, offset: 0)
    default:
      throw MCPError.invalidParams("Unknown tool name.")
    }
  }

  private func encodePlanPage(_ plan: MCPProjectPlan, offset: Int) throws -> CallTool.Result {
    let projectKey = Data(plan.projectID.utf8).base64EncodedString()
    func encode(through end: Int) throws -> CallTool.Result {
      let page = MCPProjectPlan(
        projectID: plan.projectID, goal: plan.goal, revision: plan.revision,
        updatedAt: plan.updatedAt, updatedBy: plan.updatedBy,
        items: Array(plan.items[offset..<end]))
      let next = end < plan.items.count ? "v1.\(projectKey).\(plan.revision).\(end)" : nil
      return try resultEncoder.encode(ServiceProjectPlanOutput(plan: page, nextCursor: next))
    }
    do {
      return try encode(through: plan.items.count)
    } catch MCPToolResultEncodingError.resultTooLarge(let maximumBytes) {
      var lower = offset + 1
      var upper = plan.items.count - 1
      var best: CallTool.Result?
      while lower <= upper {
        let middle = lower + (upper - lower) / 2
        do {
          best = try encode(through: middle)
          lower = middle + 1
        } catch MCPToolResultEncodingError.resultTooLarge {
          upper = middle - 1
        }
      }
      guard let best else {
        throw MCPToolResultEncodingError.resultTooLarge(maximumBytes: maximumBytes)
      }
      return best
    }
  }

  private static func planOffset(_ cursor: String?, for plan: MCPProjectPlan) throws -> Int {
    guard let cursor else { return 0 }
    let parts = cursor.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4, parts[0] == "v1",
      String(parts[1]) == Data(plan.projectID.utf8).base64EncodedString(),
      let revision = Int64(parts[2]), revision > 0,
      let offset = Int(parts[3]), offset > 0
    else { throw BridgeMCPQueryError.contractRejected }
    guard revision == plan.revision else {
      throw BridgeMCPQueryError.projectPlanConflict(currentRevision: plan.revision)
    }
    guard offset < plan.items.count else { throw BridgeMCPQueryError.contractRejected }
    return offset
  }

  private static func planChange(_ values: StrictToolArguments) throws -> MCPProjectPlanChange {
    let op = try values.requiredIdentifier("op", maximumUTF8Bytes: 16)
    switch op {
    case "set_goal":
      try values.allowOnly(["op", "goal"])
      return .setGoal(try values.text("goal", maximumUTF8Bytes: 8_000))
    case "add":
      try values.allowOnly(["op", "title", "note", "milestone", "status", "links", "index"])
      return .add(
        title: try values.requiredText("title", maximumUTF8Bytes: 2_000),
        note: try values.optionalText("note", maximumUTF8Bytes: 16_000),
        milestone: try values.optionalText("milestone", maximumUTF8Bytes: 800),
        status: try status(values),
        links: try links(values) ?? [],
        index: try values.optionalNonnegativeInteger("index").map { Int(clamping: $0) })
    case "update":
      try values.allowOnly(["op", "item_id", "title", "note", "milestone", "status", "links"])
      return .update(
        itemID: try values.requiredIdentifier("item_id", maximumUTF8Bytes: 64),
        title: try values.optionalText("title", maximumUTF8Bytes: 2_000),
        note: try values.optionalText("note", maximumUTF8Bytes: 16_000),
        // An explicit null clears the milestone; an absent key keeps it.
        milestone: values.contains("milestone")
          ? .some(try values.optionalText("milestone", maximumUTF8Bytes: 800)) : nil,
        status: try status(values),
        links: try links(values))
    case "move":
      try values.allowOnly(["op", "item_id", "index"])
      guard let index = try values.optionalNonnegativeInteger("index") else {
        throw MCPError.invalidParams("Operation 'move' requires 'index'.")
      }
      return .move(
        itemID: try values.requiredIdentifier("item_id", maximumUTF8Bytes: 64),
        index: Int(clamping: index))
    case "remove":
      try values.allowOnly(["op", "item_id"])
      return .remove(itemID: try values.requiredIdentifier("item_id", maximumUTF8Bytes: 64))
    default:
      throw MCPError.invalidParams("Unknown plan operation '\(op)'.")
    }
  }

  private static func status(_ values: StrictToolArguments) throws -> String? {
    guard let status = try values.optionalIdentifier("status", maximumUTF8Bytes: 16) else {
      return nil
    }
    guard ["todo", "doing", "done", "dropped"].contains(status) else {
      throw MCPError.invalidParams("Argument 'status' must be todo, doing, done or dropped.")
    }
    return status
  }

  private static func links(_ values: StrictToolArguments) throws -> [MCPProjectPlan.Link]? {
    guard values.contains("links") else { return nil }
    guard case .array(let raw)? = values.raw("links"), raw.count <= 20 else {
      throw MCPError.invalidParams("Argument 'links' must be an array of at most 20 links.")
    }
    return try raw.map { value in
      guard case .object(let object) = value else {
        throw MCPError.invalidParams("Argument 'links' must contain objects.")
      }
      let link = try StrictToolArguments(
        object, allowed: ["kind", "id"], required: ["kind", "id"])
      let kind = try link.requiredIdentifier("kind", maximumUTF8Bytes: 16)
      guard kind == "task" || kind == "session" else {
        throw MCPError.invalidParams("Link 'kind' must be task or session.")
      }
      return MCPProjectPlan.Link(
        kind: kind, id: try link.requiredIdentifier("id", maximumUTF8Bytes: 128))
    }
  }
}
