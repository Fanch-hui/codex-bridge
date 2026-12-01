import BridgeAgentCore
import BridgeClaudeSDK
import BridgeIPC
import BridgeQoderSDK
import BridgeServiceApplication
import BridgeServiceCore
import Foundation

package struct ServiceAgentSetupService: Sendable {
  let paths: ServiceDataPaths
  let registry: ServiceAgentRegistry
  let settings: ServiceSettings
  let projects: ServiceProjectService
  let application: BridgeServiceApplication
  let discovery: ServiceAgentDiscoveryCatalog
  let bindings: ServiceAgentSetupRuntimeBindings
  let tasks: ServiceTaskManager

  package init(
    paths: ServiceDataPaths,
    registry: ServiceAgentRegistry,
    settings: ServiceSettings,
    projects: ServiceProjectService,
    application: BridgeServiceApplication,
    discovery: ServiceAgentDiscoveryCatalog,
    bindings: ServiceAgentSetupRuntimeBindings,
    tasks: ServiceTaskManager
  ) {
    self.paths = paths
    self.registry = registry
    self.settings = settings
    self.projects = projects
    self.application = application
    self.discovery = discovery
    self.bindings = bindings
    self.tasks = tasks
  }

  package func dependencies() -> ServiceAgentSetupDependencies {
    ServiceAgentSetupDependencies(
      candidates: { try await candidates($0) },
      configure: { try await configure($0, runtime: $1) },
      verify: { try await verify($0, runtime: $1, input: $2) },
      login: { try await login($0, runtime: $1) },
      probeLogin: { try await probeLogin($0, runtime: $1) })
  }

  func login(_ request: IPCAgentSetupRequest, runtime: ServiceAgentSetupRuntime) async throws
    -> IPCAgentSetupLoginCommand?
  {
    var workingDirectory = paths.supervisorScratchURL.path
    if request.providerID == AgentProviderID.claudeCode.rawValue {
      do {
        guard
          let project = try await ServiceClaudeAssembly.probeDirectory(
            projects: projects, settings: settings)
        else { throw ServiceAgentSetupInstallError.claudeProbeProjectUnavailable }
        workingDirectory = project
      } catch AgentRuntimeError.invalidRequest("claude.probe_project_unavailable") {
        throw ServiceAgentSetupInstallError.claudeProbeProjectUnavailable
      }
    }
    return try ServiceAgentSetupLogin.command(
      request: request, runtime: runtime, workingDirectory: workingDirectory)
  }

  package func claudeRegisteredNode(matching executable: String) async throws -> String? {
    guard
      let installation = try await registry.installations(providerID: .claudeCode).first(where: {
        ServiceAgentSetupRuntime.matchesExecutable($0.executablePath, executable)
      }),
      let node = installation.artifacts.first(where: { $0.role == .nodeInterpreter })
    else { return nil }
    let current = try? ServiceAgentFileIdentity(capturing: node.path, role: node.role)
    guard current?.canonicalPath == node.canonicalPath, current?.sha256 == node.identity.sha256
    else {
      throw ServiceAgentSetupError.unavailable(
        "已登记的 Node 运行时已变更或不可访问，请重新登记 Claude Code 安装。")
    }
    return node.canonicalPath
  }

  func probeLogin(_ request: IPCAgentSetupRequest, runtime: ServiceAgentSetupRuntime) async throws
    -> Bool?
  {
    if request.providerID == AgentProviderID.claudeCode.rawValue {
      return try await claudeAuthenticationStatus(runtime).authenticated
    }
    guard request.providerID == "qoder",
      let distribution = request.qoderDistribution.flatMap(QoderDistribution.init(rawValue:))
    else { return nil }
    let existing = try await registry.installations(providerID: .qoder).first {
      runtime.matchesExecutable($0.executablePath)
    }
    let installation =
      try existing?.agentInstallation()
      ?? AgentInstallation(
        id: AgentInstallationID(rawValue: "qoder-setup-probe"), providerID: .qoder,
        executablePath: runtime.executablePath)
    let configuration = QoderSDKProviderConfiguration(
      runtimeBaseDirectory: paths.agentStateURL.appendingPathComponent("QoderSDK").path,
      runtimeConfiguration: { _ in
        QoderSDKRuntimeConfiguration(
          distribution: distribution, nodeExecutablePath: runtime.nodeExecutablePath,
          sdkRoot: runtime.sdkRoot)
      })
    return try await QoderSDKProvider(configuration: configuration)
      .isAuthenticated(installation: installation)
  }

  func claudeAuthenticationStatus(_ runtime: ServiceAgentSetupRuntime) async throws
    -> ClaudeAuthenticationStatus
  {
    let existing = try await registry.installations(providerID: .claudeCode).first {
      runtime.matchesExecutable($0.executablePath)
    }
    let installation =
      try existing?.agentInstallation()
      ?? AgentInstallation(
        id: AgentInstallationID(rawValue: "claude-setup-probe"), providerID: .claudeCode,
        executablePath: runtime.executablePath)
    let configuration = ClaudeSDKProviderConfiguration(
      runtimeBaseDirectory: paths.agentStateURL.appendingPathComponent("ClaudeSDK").path,
      probeDirectory: { [projects, settings] in
        try await ServiceClaudeAssembly.probeDirectory(projects: projects, settings: settings)
      },
      runtimeConfiguration: { _ in
        ClaudeSDKRuntimeConfiguration(nodeExecutablePath: runtime.nodeExecutablePath)
      })
    return try await ClaudeSDKProvider(configuration: configuration)
      .authenticationStatus(installation: installation)
  }

  func candidates(_ request: IPCAgentSetupRequest) async throws -> [IPCAgentSetupCandidate] {
    let providerID = AgentProviderID(rawValue: request.providerID)
    let distribution = request.qoderDistribution.flatMap(QoderDistribution.init(rawValue:))
    let all = try await registry.installations(providerID: providerID)
    var existing: [ServiceAgentInstallationRecord] = []
    for item in all {
      if let distribution {
        let configured = try await settings.qoderInstallationDistribution(
          installationID: item.id.rawValue)
        let detected = configured ?? QoderDistribution.identify(executablePath: item.executablePath)
        guard detected == distribution else { continue }
      }
      existing.append(item)
    }
    var selectedID = request.installationID
    if selectedID == nil, let distribution {
      selectedID = try await settings.qoderRuntimeSettings(distribution: distribution)
        .activeInstallationID
    }
    if let selectedID, let selected = existing.first(where: { $0.id.rawValue == selectedID }) {
      return [Self.candidate(selected)]
    }
    let ready = existing.filter(\.isSelectable)
    if !ready.isEmpty { return ready.map(Self.candidate) }
    let environment = ToolDiscoveryEnvironment.current()
    let summary = try ServiceAgentAutoDiscovery.discoverySummary(
      providerID: providerID, existingInstallations: existing, environment: environment,
      qoderDistribution: distribution)
    if let path = summary.executablePath {
      return [
        IPCAgentSetupCandidate(
          installationID: "discovered", executablePath: path,
          displayName: ServiceAgentProviderPolicyRegistry.displayName(for: providerID))
      ]
    }
    return []
  }

  private static func candidate(_ record: ServiceAgentInstallationRecord) -> IPCAgentSetupCandidate
  {
    IPCAgentSetupCandidate(
      installationID: record.id.rawValue, executablePath: record.executablePath,
      displayName: record.displayName)
  }

  func configure(_ request: IPCAgentSetupRequest, runtime: ServiceAgentSetupRuntime) async throws {
    _ = try await registrationRequests(request, runtime: runtime)
  }

  func registrationRequests(
    _ request: IPCAgentSetupRequest, runtime: ServiceAgentSetupRuntime,
    input: IPCAgentSetupContinueRequest? = nil
  ) async throws -> [ServiceAgentRegistrationRequest] {
    let providerID = AgentProviderID(rawValue: request.providerID)
    var environment = ToolDiscoveryEnvironment.current()
    if let node = runtime.nodeExecutablePath {
      environment["PATH"] = AgentProviderEnvironment.executableSearchPath(
        executablePath: node, source: environment)
    }
    let requests = try ServiceAgentAutoDiscovery.registrationRequests(
      providerID: providerID, dataPaths: paths,
      existingInstallations: try await registry.installations(providerID: providerID),
      credentialsProvided: input?.baseURL != nil || input?.apiKey != nil,
      environment: environment,
      discoveredExecutablePath: runtime.executablePath,
      qoderDistribution: request.qoderDistribution.flatMap(QoderDistribution.init(rawValue:)))
    return try requests.filter { runtime.matchesExecutable($0.executablePath) }
      .map { candidate in
        guard [.pi, .claudeCode].contains(providerID), let node = runtime.nodeExecutablePath
        else { return candidate }
        return try ServiceAgentRegistrationRequest(
          providerID: candidate.providerID, displayName: candidate.displayName,
          executablePath: candidate.executablePath, trustProfile: candidate.trustProfile,
          securityProfileID: candidate.securityProfileID, enableOnSuccess: false,
          artifacts: [ServiceAgentInstallationArtifactRequest(role: .nodeInterpreter, path: node)])
      }
  }
}
