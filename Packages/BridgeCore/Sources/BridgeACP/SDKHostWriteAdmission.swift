import BridgeAgentCore

/// Answers a Node SDK host's `workspaceWrite` requests from the task's write gate: the host asks
/// before a writing tool runs and releases afterwards.
package struct SDKHostWriteAdmission: Sendable {
  private let admission: AgentToolWriteAdmission
  private let reply: @Sendable (ACPRequestID, ACPJSONValue) async -> Void

  package init(
    gate: AgentToolWriteGate,
    reply: @escaping @Sendable (ACPRequestID, ACPJSONValue) async -> Void
  ) {
    admission = AgentToolWriteAdmission(gate: gate)
    self.reply = reply
  }

  package func handle(_ wireID: ACPRequestID, _ value: ACPJSONValue) async throws {
    guard let phase = value["phase"]?.stringValue,
      let toolUseID = value["toolUseID"]?.stringValue,
      !toolUseID.isEmpty, toolUseID.utf8.count <= 200
    else { throw ACPError.invalidMessage }
    switch phase {
    case "acquire":
      try await admission.acquire(toolUseID) { granted in
        await self.reply(wireID, .object(["granted": .bool(granted)]))
      }
    case "release":
      await admission.release(toolUseID)
      await reply(wireID, .object(["released": .bool(true)]))
    default:
      throw ACPError.invalidMessage
    }
  }

  package func close(releasingHeld: Bool) async {
    await admission.close(releasingHeld: releasingHeld)
  }
}
