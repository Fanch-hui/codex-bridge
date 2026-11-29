import BridgeIPC

public enum BridgeDesktopConnectionPresentation {
  public static func tunnel(
    _ tunnel: IPCTunnelStatus, serviceConnected: Bool
  ) -> BridgeDesktopTunnelState {
    BridgeDesktopTunnelState(
      configured: tunnel.configured,
      enabled: tunnel.enabled,
      helperAvailable: tunnel.helperAvailable,
      tunnelID: tunnel.tunnelID,
      httpProxy: tunnel.httpProxy,
      lifecycle: tunnel.lifecycle,
      acceptsRemoteSubmissions: tunnel.acceptsRemoteSubmissions,
      actionRequired: tunnel.actionRequired,
      lastSuccessfulPollAt: tunnel.lastSuccessfulPollAt,
      localHealthReady: tunnel.localHealthReady,
      isReconnecting: tunnel.isReconnecting,
      canConfigure: serviceConnected && tunnel.helperAvailable,
      canSetHTTPProxy: serviceConnected,
      canConnect: serviceConnected && tunnel.configured && tunnel.helperAvailable
        && !tunnel.enabled,
      canDisconnect: serviceConnected && tunnel.enabled,
      canClear: serviceConnected && tunnel.configured
    )
  }

  public static func provider(
    _ provider: IPCAgentProviderSummary, detail: String?,
    desktop: BridgeDesktopDeepSeekHarnessDesktopState?
  ) -> BridgeDesktopAgentProviderRow {
    BridgeDesktopAgentProviderRow(
      providerID: provider.providerID,
      displayName: provider.displayName,
      adapterRevision: provider.adapterRevision,
      discoveryState: provider.discoveryState,
      discoveryMessage: provider.discoveryMessage,
      discoveredExecutablePath: provider.discoveredExecutablePath,
      discoveredConfigurationPath: provider.discoveredConfigurationPath,
      configuredBaseURL: provider.configuredBaseURL,
      configuredInferenceProtocol: provider.configuredInferenceProtocol,
      configuredCatalogBaseURL: provider.configuredCatalogBaseURL,
      requiresConfiguration: provider.requiresConfiguration,
      requiresHeadlessAlwaysProceed: provider.requiresHeadlessAlwaysProceed,
      supportsModelSelection: provider.supportsModelSelection,
      supportsEffortSelection: provider.supportsEffortSelection,
      supportsSteer: provider.supportsSteer,
      supportsWorkspaceWrite: provider.supportsWorkspaceWrite,
      detail: detail,
      desktop: provider.providerID == "deepseek-harness-desktop" ? desktop : nil
    )
  }

  public static func installation(
    _ installation: IPCAgentInstallationSummary,
    canToggle: Bool, canReprobe: Bool, canRemove: Bool
  ) -> BridgeDesktopAgentInstallationRow {
    BridgeDesktopAgentInstallationRow(
      installationID: installation.installationID,
      providerID: installation.providerID,
      displayName: installation.displayName,
      distribution: installation.distribution,
      executablePath: installation.executablePath,
      version: installation.version,
      protocolRevision: installation.protocolRevision,
      adapterRevision: installation.adapterRevision,
      trustProfile: installation.trustProfile,
      securityProfileID: installation.securityProfileID,
      enabled: installation.isEnabled,
      isActive: installation.isActive,
      availability: installation.availability,
      effectiveCapabilities: installation.effectiveCapabilities,
      nativeSessionOperations: installation.nativeSessionOperations,
      lastProbeError: installation.lastProbeError,
      lastProbedAt: installation.lastProbedAt,
      updatedAt: installation.updatedAt,
      canToggle: canToggle,
      canReprobe: canReprobe,
      canRemove: canRemove
    )
  }

  public static func agentSetup(_ value: IPCAgentSetupState) -> BridgeDesktopAgentSetupState {
    BridgeDesktopAgentSetupState(
      operationID: value.operationID, providerID: value.providerID,
      distribution: value.distribution, state: value.state, message: value.message,
      installationDirectory: value.installationDirectory, executablePath: value.executablePath,
      version: value.version, installationID: value.installationID, userAction: value.userAction,
      loginInstructions: value.loginCommand?.instructions,
      documentationURL: value.loginCommand?.documentationURL,
      canOpenLogin: value.loginCommand != nil,
      candidates: value.candidates.map {
        BridgeDesktopAgentSetupCandidate(
          installationID: $0.installationID, executablePath: $0.executablePath,
          displayName: $0.displayName)
      }
    )
  }

  public static func nativePermissionMode(
    _ mode: IPCAgentNativePermissionModeSummary
  ) -> BridgeDesktopNativePermissionMode {
    BridgeDesktopNativePermissionMode(
      modeID: mode.modeID,
      displayName: mode.displayName,
      requiresConfirmation: mode.requiresConfirmation
    )
  }

  public static func nativePermissionRule(
    _ rule: IPCAgentNativePermissionRuleSummary
  ) -> BridgeDesktopNativePermissionRule {
    BridgeDesktopNativePermissionRule(
      ruleID: rule.ruleID,
      effect: rule.effect,
      action: rule.action,
      target: rule.target,
      isEditable: rule.isEditable,
      isRedacted: rule.isRedacted,
      requiresConfirmation: rule.requiresConfirmation
    )
  }
}
