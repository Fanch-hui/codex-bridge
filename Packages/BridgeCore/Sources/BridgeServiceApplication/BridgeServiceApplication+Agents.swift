import BridgeAgentCore
import BridgeMCP
import BridgeProjects
import BridgeServiceCore
import Foundation

extension BridgeServiceApplication {
  public func serviceAgents(
    projectID: String?,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPAgentList {
    try Self.checkDeadline(deadline)
    if let projectID {
      _ = try await readableProject(projectID)
    }
    guard let agentRegistry else { return MCPAgentList(agents: []) }
    // 摘要不使用运行时工件；启用项随后由 refreshForDisplay 按完整记录校验。
    let persistedRecords = try await agentRegistry.installations(includeRuntimeArtifacts: false)
    let enabled = persistedRecords.enumerated().filter { $0.element.isEnabled }
    let byProvider = Dictionary(grouping: enabled, by: { $0.element.providerID })
    let groups = byProvider.values.sorted { $0[0].offset < $1[0].offset }
    var records = persistedRecords
    // Different providers can validate independently. Keep each provider's
    // installations in order and limit concurrent native probes.
    for groupStart in stride(from: 0, to: groups.count, by: 4) {
      let groupEnd = min(groupStart + 4, groups.count)
      try await withThrowingTaskGroup(
        of: [(Int, ServiceAgentInstallationRecord)].self
      ) { group in
        for installations in groups[groupStart..<groupEnd] {
          group.addTask {
            var results: [(Int, ServiceAgentInstallationRecord)] = []
            for (index, record) in installations {
              let latest = try await Self.agentRecordForDisplay(
                record, registry: agentRegistry, deadline: deadline)
              results.append((index, latest))
            }
            return results
          }
        }
        for try await batch in group {
          for (index, record) in batch {
            records[index] = record
          }
        }
      }
    }
    try Self.checkDeadline(deadline)
    return MCPAgentList(
      agents: records.map { Self.agentSummary($0, formatter: iso8601) }
    )
  }

  private static func agentRecordForDisplay(
    _ record: ServiceAgentInstallationRecord,
    registry: ServiceAgentRegistry,
    deadline: ContinuousClock.Instant
  ) async throws -> ServiceAgentInstallationRecord {
    try Task.checkCancellation()
    try checkDeadline(deadline)
    do {
      return try await registry.refreshForDisplay(installationID: record.id)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return try await registry.installation(id: record.id, includeRuntimeArtifacts: false)
        ?? record
    }
  }

  /// One installation's summary from its stored record, without the artifact revalidation that
  /// `serviceAgents` performs for display. Used on hot paths such as workbench subagent starts;
  /// task submission validates the installation again.
  public func serviceAgent(installationID: String) async throws -> MCPAgentSummary? {
    guard let agentRegistry,
      let record = try await agentRegistry.installation(
        id: AgentInstallationID(rawValue: installationID), includeRuntimeArtifacts: false)
    else { return nil }
    return Self.agentSummary(record, formatter: iso8601)
  }

  private static func agentSummary(
    _ record: ServiceAgentInstallationRecord,
    formatter: ISO8601DateFormatter
  ) -> MCPAgentSummary {
    let policy = ServiceAgentProviderPolicyRegistry.policy(for: record.providerID)
    var capabilities = record.capabilities.effective
    if let policy {
      capabilities = policy.effectiveCapabilities(capabilities)
    }
    let submissionEnabled =
      policy?.taskSubmissionEnabled(
        isSelectable: record.isSelectable,
        capabilities: capabilities,
        artifactRoles: Set(record.artifacts.map(\.role)),
        version: record.version,
        protocolRevision: record.protocolRevision
      ) ?? false
    let workspaceEnforcement =
      submissionEnabled
      ? policy?.workspaceEnforcement ?? "unavailable"
      : "unavailable"
    let approvalEnforcement =
      submissionEnabled
      ? policy?.approvalEnforcement ?? "unavailable"
      : "unavailable"
    let networkEnforcement =
      submissionEnabled
      ? policy?.networkEnforcement ?? "unavailable"
      : "unavailable"
    return MCPAgentSummary(
      providerID: record.providerID.rawValue,
      installationID: record.id.rawValue,
      displayName: record.displayName,
      availability: record.availability.rawValue,
      enabled: record.isEnabled,
      taskSubmissionEnabled: submissionEnabled,
      version: record.version,
      protocolRevision: record.protocolRevision,
      adapterRevision: record.adapterRevision,
      effectiveCapabilities: capabilities.map(\.rawValue).sorted(),
      trustProfile: record.trustProfile.rawValue,
      securityProfileID: record.securityProfileID?.rawValue,
      workspaceEnforcement: workspaceEnforcement,
      approvalEnforcement: approvalEnforcement,
      networkEnforcement: networkEnforcement,
      modelsSummary: [],
      unavailableReason: record.lastProbeError,
      lastVerifiedAt: record.lastProbedAt.map(formatter.string(from:))
    )
  }
}
