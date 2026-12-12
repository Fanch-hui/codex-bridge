import BridgeMCP
import Foundation

public struct IPCProjectProgressListResponse: Codable, Equatable, Sendable {
  public let projects: [BridgeProjectProgressSummary]

  public init(projects: [BridgeProjectProgressSummary]) {
    self.projects = projects
  }
}

/// One plan edit from the desktop; mirrors the MCP `update_project_plan` operation shape.
public struct IPCProjectPlanOperation: Codable, Equatable, Sendable {
  public let op: String
  public let goal: String?
  public let itemID: String?
  public let title: String?
  public let note: String?
  /// Present with an empty string to clear the milestone.
  public let milestone: String?
  public let status: String?
  public let links: [MCPProjectPlan.Link]?
  public let index: Int?

  public init(
    op: String, goal: String? = nil, itemID: String? = nil, title: String? = nil,
    note: String? = nil, milestone: String? = nil, status: String? = nil,
    links: [MCPProjectPlan.Link]? = nil, index: Int? = nil
  ) {
    self.op = op
    self.goal = goal
    self.itemID = itemID
    self.title = title
    self.note = note
    self.milestone = milestone
    self.status = status
    self.links = links
    self.index = index
  }

  private enum CodingKeys: String, CodingKey {
    case op, goal
    case itemID = "item_id"
    case title, note, milestone, status, links, index
  }
}

public struct IPCProjectPlanUpdateRequest: Codable, Equatable, Sendable {
  public let projectID: String
  public let baseRevision: Int64
  public let operations: [IPCProjectPlanOperation]

  public init(projectID: String, baseRevision: Int64, operations: [IPCProjectPlanOperation]) {
    self.projectID = projectID
    self.baseRevision = baseRevision
    self.operations = operations
  }

  private enum CodingKeys: String, CodingKey {
    case projectID = "project_id"
    case baseRevision = "base_revision"
    case operations
  }
}

extension BridgeServiceClient {
  public func projectProgressList() async throws -> IPCProjectProgressListResponse {
    do {
      return try await call(
        operation: .listProjectProgress, payload: Optional<IPCMutationResponse>.none)
    } catch {
      throw Self.mapUnsupportedOperation(error)
    }
  }

  public func projectProgress(projectID: String) async throws -> BridgeProjectProgressDetail {
    do {
      return try await call(
        operation: .getProjectProgress, payload: IPCProjectIDRequest(projectID: projectID))
    } catch {
      throw Self.mapUnsupportedOperation(error)
    }
  }

  public func updateProjectPlan(_ request: IPCProjectPlanUpdateRequest) async throws
    -> MCPProjectPlan
  {
    do {
      return try await call(operation: .updateProjectPlan, payload: request)
    } catch {
      throw Self.mapUnsupportedOperation(error)
    }
  }

  /// An older service cannot decode new operations; ask for a service restart instead of failing.
  static func mapUnsupportedOperation(_ error: Error) -> Error {
    guard let codecError = error as? BridgeServiceIPCCodecError else { return error }
    switch codecError {
    case .requestMismatch:
      return BridgeServiceClientError.serviceRestartRequired
    case .remoteError(let remote)
    where remote.code == "invalid_request" || remote.code == "unsupported_operation":
      return BridgeServiceClientError.serviceRestartRequired
    default:
      return error
    }
  }
}
