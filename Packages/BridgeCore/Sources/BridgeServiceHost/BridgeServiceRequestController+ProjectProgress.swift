import BridgeIPC
import BridgeMCP
import Foundation

extension BridgeServiceRequestController {
  /// Plan edits made in the desktop app are attributed to the local user.
  static let localPlanActor = "local"

  func handleListProjectProgress(_ request: BridgeServiceIPCRequest) async throws -> Data {
    let projects = try await composition.application.serviceProjectProgress(
      deadline: Self.deadline())
    return try BridgeServiceIPCCodec.success(
      requestID: request.requestID, payload: IPCProjectProgressListResponse(projects: projects))
  }

  func handleGetProjectProgress(_ request: BridgeServiceIPCRequest) async throws -> Data {
    let payload = try BridgeServiceIPCCodec.payload(IPCProjectIDRequest.self, from: request)
    let detail = try await composition.application.serviceProjectProgressDetail(
      projectID: payload.projectID, deadline: Self.deadline())
    return try BridgeServiceIPCCodec.success(requestID: request.requestID, payload: detail)
  }

  func handleUpdateProjectPlan(_ request: BridgeServiceIPCRequest) async throws -> Data {
    let payload = try BridgeServiceIPCCodec.payload(IPCProjectPlanUpdateRequest.self, from: request)
    guard (1...100).contains(payload.operations.count) else {
      throw BridgeMCPQueryError.contractRejected
    }
    let plan = try await composition.application.serviceUpdateProjectPlan(
      projectID: payload.projectID, baseRevision: payload.baseRevision,
      changes: try payload.operations.map(Self.planChange), actor: Self.localPlanActor,
      deadline: Self.deadline())
    return try BridgeServiceIPCCodec.success(requestID: request.requestID, payload: plan)
  }

  static func planChange(_ operation: IPCProjectPlanOperation) throws -> MCPProjectPlanChange {
    switch operation.op {
    case "set_goal":
      guard let goal = operation.goal else { throw BridgeMCPQueryError.contractRejected }
      return .setGoal(goal)
    case "add":
      guard let title = operation.title else { throw BridgeMCPQueryError.contractRejected }
      return .add(
        title: title, note: operation.note, milestone: operation.milestone,
        status: operation.status, links: operation.links ?? [], index: operation.index)
    case "update":
      guard let itemID = operation.itemID else { throw BridgeMCPQueryError.contractRejected }
      return .update(
        itemID: itemID, title: operation.title, note: operation.note,
        milestone: operation.milestone.map { $0.isEmpty ? nil : $0 }, status: operation.status,
        links: operation.links)
    case "move":
      guard let itemID = operation.itemID, let index = operation.index, index >= 0 else {
        throw BridgeMCPQueryError.contractRejected
      }
      return .move(itemID: itemID, index: index)
    case "remove":
      guard let itemID = operation.itemID else { throw BridgeMCPQueryError.contractRejected }
      return .remove(itemID: itemID)
    default:
      throw BridgeMCPQueryError.contractRejected
    }
  }
}
