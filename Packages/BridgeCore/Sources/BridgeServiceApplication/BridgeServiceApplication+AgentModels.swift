import BridgeAgentCore
import BridgeMCP

extension BridgeServiceApplication {
  public func serviceAgentModels(
    installationID: String,
    projectID: String?,
    modelID: String?,
    forceRefresh: Bool,
    deadline: ContinuousClock.Instant
  ) async throws -> MCPAgentModelList {
    try Self.checkDeadline(deadline)
    let selectedProjectID: String
    if let projectID {
      selectedProjectID = projectID
    } else {
      guard let defaultProjectID = try await defaultWorkspaceProjectID() else {
        throw BridgeMCPQueryError.projectNotFound
      }
      selectedProjectID = defaultProjectID
    }

    let models: [ServiceAgentModelListItem]
    do {
      models = try await serviceListAgentModels(
        installationID: AgentInstallationID(rawValue: installationID),
        projectID: selectedProjectID,
        modelID: modelID,
        useStoredDefault: false,
        forceRefresh: forceRefresh,
        deadline: deadline
      )
    } catch let error as AgentModelCatalogError {
      throw BridgeMCPQueryError.agentModelCatalog(error)
    } catch let error as ServiceAgentCredentialError {
      switch error {
      case .invalidAPIKey, .invalidStoredAPIKey:
        throw BridgeMCPQueryError.agentModelCatalog(.missingCredential)
      case .invalidBaseURL, .invalidConfigurationPath:
        throw BridgeMCPQueryError.agentModelCatalog(.invalidConfiguration)
      case .unsupportedProvider:
        throw error
      }
    }
    return MCPAgentModelList(
      installationID: installationID,
      models: models.map {
        MCPAgentModelSummary(
          modelID: $0.modelID,
          displayName: $0.displayName,
          reasoningEfforts: $0.supportedReasoningEfforts,
          defaultReasoningEffort: $0.defaultReasoningEffort,
          reasoningCapabilitiesAvailable: $0.reasoningCapabilitiesAvailable,
          isDefault: $0.isDefaultModel
        )
      }
    )
  }
}
