import BridgeAgentCore
import BridgeAgentSetup
import BridgeAntigravityCLI
import BridgeDeepSeekHarnessACP
import BridgeDeepSeekHarnessDesktop
import BridgeOpenCodeACP
import BridgePiRPC
import BridgeQoderSDK
import BridgeServiceApplication
import BridgeServiceCore
import Foundation

/// Builds the external agent providers the service registers, in registration order.
enum ServiceAgentProviderAssembly {
  static func make(
    paths: ServiceDataPaths,
    projects: ServiceProjectService,
    settings: ServiceSettings,
    agentMCP: [ServiceAgentMCPScope: ServiceDeepSeekHarnessMCPConfiguration],
    deepSeekHarnessMCP: ServiceDeepSeekHarnessMCPConfiguration,
    agentCredentials: ServiceAgentCredentialEnvironment,
    setupRuntimeBindings: ServiceAgentSetupRuntimeBindings,
    deepSeekDesktopProvider: DeepSeekHarnessDesktopProvider,
    qoderEnvironment: [String: String]
  ) throws -> [any AgentProvider] {
    let qoderDistribution: @Sendable (AgentInstallation) async throws -> QoderDistribution = {
      [settings] installation in
      if let configured = try await settings.qoderInstallationDistribution(
        installationID: installation.id.rawValue)
      {
        return configured
      }
      if let configured = try await settings.qoderExecutableDistribution(
        path: installation.executablePath)
      {
        return configured
      }
      if let executable = QoderDistribution.identify(executablePath: installation.executablePath) {
        return executable
      }
      throw AgentRuntimeError.invalidRequest("qoder.distribution")
    }
    return [
      try ServiceClaudeAssembly.make(
        stateDirectory: paths.agentStateURL, projects: projects, settings: settings,
        runtimeBindings: setupRuntimeBindings, mcp: agentMCP),
      try qoderProvider(
        paths: paths, settings: settings, agentMCP: agentMCP,
        setupRuntimeBindings: setupRuntimeBindings, qoderEnvironment: qoderEnvironment,
        qoderDistribution: qoderDistribution),
      try PiRPCProvider(
        configuration: PiRPCProviderConfiguration(
          runtimeBaseDirectory: paths.agentStateURL
            .appendingPathComponent("PiRPC", isDirectory: true).path,
          mcpServersProvider: { [agentMCP] in
            guard let configuration = agentMCP[.pi] else {
              throw AgentRuntimeError.invalidRequest("pi.mcp_scope")
            }
            return try await configuration.enabledRuntimeConfigurations()
          }
        )
      ),
      try AntigravityCLIProvider(),
      try OpenCodeACPProvider(
        configuration: OpenCodeACPProviderConfiguration(
          persistentStateBaseDirectory: paths.agentStateURL.path
        )
      ),
      try deepSeekProvider(
        paths: paths, agentCredentials: agentCredentials, deepSeekHarnessMCP: deepSeekHarnessMCP,
        deepSeekDesktopProvider: deepSeekDesktopProvider),
      deepSeekDesktopProvider,
    ]
  }

  private static func qoderProvider(
    paths: ServiceDataPaths, settings: ServiceSettings,
    agentMCP: [ServiceAgentMCPScope: ServiceDeepSeekHarnessMCPConfiguration],
    setupRuntimeBindings: ServiceAgentSetupRuntimeBindings, qoderEnvironment: [String: String],
    qoderDistribution: @escaping @Sendable (AgentInstallation) async throws -> QoderDistribution
  ) throws -> QoderSDKProvider {
    try QoderSDKProvider(
      configuration: QoderSDKProviderConfiguration(
        runtimeBaseDirectory: paths.agentStateURL
          .appendingPathComponent("QoderSDK", isDirectory: true).path,
        sourceEnvironment: qoderEnvironment,
        runtimeConfiguration: { installation in
          let distribution = try await qoderDistribution(installation)
          let runtime = try await settings.qoderRuntimeSettings(distribution: distribution)
          if let staged = await setupRuntimeBindings.staged(for: installation.executablePath) {
            return QoderSDKRuntimeConfiguration(
              distribution: distribution, nodeExecutablePath: staged.nodeExecutablePath,
              sdkRoot: staged.sdkRoot)
          }
          if runtime.activeInstallationID != installation.id.rawValue,
            let node = installation.artifacts.first(where: { $0.role == .nodeInterpreter }),
            let manifest = installation.artifacts.first(where: { $0.role == .runtimeManifest })
          {
            return QoderSDKRuntimeConfiguration(
              distribution: distribution, nodeExecutablePath: node.canonicalPath,
              sdkRoot: URL(fileURLWithPath: manifest.canonicalPath).deletingLastPathComponent()
                .path)
          }
          return QoderSDKRuntimeConfiguration(
            distribution: distribution,
            nodeExecutablePath: runtime.nodeExecutablePath,
            sdkRoot: runtime.sdkRoot
          )
        },
        resources: { [agentMCP] request, installation in
          let distribution = try await qoderDistribution(installation)
          return try await ServiceAgentMCPResources.qoder(
            request: request,
            installation: installation,
            distribution: distribution,
            configurations: agentMCP
          )
        },
        configuredMCPServerCount: { [agentMCP] installation in
          let distribution = try await qoderDistribution(installation)
          let scope: ServiceAgentMCPScope = distribution == .cn ? .qoderCN : .qoderInternational
          return try await agentMCP[scope]?.enabledServerCount() ?? 0
        }
      )
    )
  }

  private static func deepSeekProvider(
    paths: ServiceDataPaths, agentCredentials: ServiceAgentCredentialEnvironment,
    deepSeekHarnessMCP: ServiceDeepSeekHarnessMCPConfiguration,
    deepSeekDesktopProvider: DeepSeekHarnessDesktopProvider
  ) throws -> DeepSeekHarnessProvider {
    try DeepSeekHarnessProvider(
      acp: DeepSeekHarnessACPProvider(
        configuration: DeepSeekHarnessACPProviderConfiguration(
          runtimeBaseDirectory: paths.agentStateURL
            .appendingPathComponent("DeepSeekHarnessACP", isDirectory: true).path,
          persistentStateBaseDirectory: paths.agentStateURL
            .appendingPathComponent("DeepSeekHarnessSessions", isDirectory: true).path,
          environmentProvider: { [agentCredentials] installation in
            try await agentCredentials.runtimeEnvironment(for: installation)
          },
          mcpServersProvider: { [deepSeekHarnessMCP] in
            try await deepSeekHarnessMCP.enabledRuntimeConfigurations()
          }
        )),
      desktop: deepSeekDesktopProvider,
      modeProvider: { _ in .acp }
    )
  }
}
