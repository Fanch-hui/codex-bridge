import BridgeAgentCore
import Foundation

extension OpenCodeACPProvider {
  public func models(
    installation: AgentInstallation,
    projectRoot: String?
  ) async throws -> [AgentModelDescriptor] {
    try await models(
      installation: installation,
      projectRoot: projectRoot,
      selectedModelID: nil
    )
  }

  public func models(
    installation: AgentInstallation,
    projectRoot: String?,
    selectedModelID: String?
  ) async throws -> [AgentModelDescriptor] {
    guard installation.providerID == .openCode else {
      throw AgentRuntimeError.providerUnavailable(installation.providerID)
    }
    let probeRoot = try makeProbeRoot(projectRoot)
    let runDirectory: String
    do {
      runDirectory = try makeRunDirectory(prefix: "models-run")
    } catch {
      cleanup(runDirectory: nil, probeRoot: probeRoot)
      throw error
    }
    var client: OpenCodeACPClient?
    var createdSessionID: String?
    var supportsDeleteSession = false
    do {
      let launch = try configuration.launchBuilder.make(
        installation: installation,
        projectRoot: probeRoot.path,
        runDirectory: runDirectory,
        networkAllowed: false,
        sourceEnvironment: configuration.sourceEnvironment
      )
      let connected = makeClient(transport: try configuration.transportFactory(launch))
      client = connected
      let initialization = try await connected.initialize()
      _ = try validate(initialization)
      supportsDeleteSession = initialization.supportsDeleteSession
      let session = try await connected.newSession(cwd: launch.process.workingDirectory)
      createdSessionID = session.id
      if let selectedModelID {
        let model = try Self.resolveModel(selectedModelID, from: session)
        let options = try await connected.setSessionConfigOption(
          sessionID: session.id,
          configID: "model",
          value: model
        )
        let models = try Self.modelDescriptors(
          from: options,
          selectedModelID: model,
          defaultModelID: Self.availableCurrentModelID(in: session)
        )
        await Self.cleanupTemporarySession(
          client: connected,
          sessionID: createdSessionID,
          supportsDelete: supportsDeleteSession
        )
        await connected.shutdown()
        cleanup(runDirectory: launch.runDirectory, probeRoot: probeRoot)
        return models
      }

      let modelOption = try Self.modelOption(from: session.configOptions)
      guard !modelOption.values.isEmpty else {
        throw AgentRuntimeError.capabilityUnavailable(.modelSelection)
      }
      let currentModel = Self.availableCurrentModelID(in: session)
      if modelOption.values.count == 1, currentModel == nil {
        let models = try Self.modelDescriptors(
          from: session.configOptions,
          selectedModelID: nil,
          defaultModelID: currentModel
        )
        await Self.cleanupTemporarySession(
          client: connected,
          sessionID: createdSessionID,
          supportsDelete: supportsDeleteSession
        )
        await connected.shutdown()
        cleanup(runDirectory: launch.runDirectory, probeRoot: probeRoot)
        return models
      }

      var models: [AgentModelDescriptor] = []
      models.reserveCapacity(modelOption.values.count)
      let initialEffort = session.configOptions.first { $0.id == "effort" }
      for value in modelOption.values {
        try Task.checkCancellation()
        var descriptor = try Self.modelDescriptor(
          for: value, defaultModelID: currentModel, reasoningCapabilitiesAvailable: false)
        do {
          if value.value == currentModel, let initialEffort {
            descriptor = try Self.modelDescriptor(
              for: value, effort: initialEffort, defaultModelID: currentModel)
          } else {
            let options = try await connected.setSessionConfigOption(
              sessionID: session.id, configID: "model", value: value.value)
            let resolved = try Self.modelOption(from: options)
            if let selected = resolved.values.first(where: { $0.value == value.value }) {
              descriptor = try Self.modelDescriptor(
                for: selected, effort: options.first { $0.id == "effort" },
                defaultModelID: currentModel ?? Self.availableDefaultModelID(in: resolved))
            }
          }
        } catch {
          try Task.checkCancellation()
        }
        models.append(descriptor)
      }
      await Self.cleanupTemporarySession(
        client: connected,
        sessionID: createdSessionID,
        supportsDelete: supportsDeleteSession
      )
      await connected.shutdown()
      cleanup(runDirectory: launch.runDirectory, probeRoot: probeRoot)
      return models
    } catch {
      if let client {
        await Self.cleanupTemporarySession(
          client: client,
          sessionID: createdSessionID,
          supportsDelete: supportsDeleteSession
        )
        await client.shutdown()
      }
      cleanup(runDirectory: runDirectory, probeRoot: probeRoot)
      try Task.checkCancellation()
      throw Self.runtimeError(for: error)
    }
  }

  private static func cleanupTemporarySession(
    client: OpenCodeACPClient,
    sessionID: String?,
    supportsDelete: Bool
  ) async {
    guard supportsDelete, let sessionID else { return }
    try? await client.deleteSession(id: sessionID)
  }

  func capabilities(
    _ initialization: OpenCodeACPInitialization
  ) -> AgentCapabilitySnapshot {
    var supported: Set<AgentCapability> = [
      .sessionCreate,
      .interrupt,
      .steer,
      .textDelta,
      .reasoningDelta,
      .toolLifecycle,
      .plan,
      .usage,
      .workspaceRead,
      .workspaceWriteInPlace,
      .oneShotApproval,
      .profileSelection,
      .modelSelection,
      .readOnlyExecution,
    ]
    if initialization.supportsLoadSession || initialization.supportsResumeSession {
      supported.insert(.sessionContinue)
    }
    return AgentCapabilitySnapshot(
      advertised: supported,
      observed: supported,
      enforced: supported
    )
  }

  static func modelDescriptors(
    from options: [OpenCodeACPConfigOption],
    selectedModelID: String? = nil,
    defaultModelID: String? = nil
  ) throws -> [AgentModelDescriptor] {
    guard let option = options.first(where: { $0.id == "model" }) else {
      throw AgentRuntimeError.capabilityUnavailable(.modelSelection)
    }
    let selected = selectedModelID ?? option.currentValue
    let defaultModel = defaultModelID ?? Self.availableDefaultModelID(in: option)
    let effort = options.first(where: { $0.id == "effort" })
    return try option.values.map { value in
      let available = value.value == selected
      return try modelDescriptor(
        for: value, effort: available ? effort : nil, defaultModelID: defaultModel,
        reasoningCapabilitiesAvailable: available)
    }
  }

  private static func modelDescriptor(
    for value: OpenCodeACPConfigValue,
    effort: OpenCodeACPConfigOption? = nil,
    defaultModelID: String?,
    reasoningCapabilitiesAvailable: Bool = true
  ) throws -> AgentModelDescriptor {
    let supportedEfforts =
      effort?.values
      .map(\.value)
      .filter { $0.caseInsensitiveCompare("default") != .orderedSame } ?? []
    let defaultEffort: String? = {
      guard let current = effort?.currentValue,
        current.caseInsensitiveCompare("default") != .orderedSame,
        supportedEfforts.contains(current)
      else { return nil }
      return current
    }()
    return try AgentModelDescriptor(
      id: value.value,
      displayName: value.name,
      supportedReasoningEfforts: supportedEfforts,
      defaultReasoningEffort: defaultEffort,
      reasoningCapabilitiesAvailable: reasoningCapabilitiesAvailable,
      isDefaultModel: defaultModelID.map { $0 == value.value }
    )
  }

  private static func modelOption(
    from options: [OpenCodeACPConfigOption]
  ) throws -> OpenCodeACPConfigOption {
    guard let option = options.first(where: { $0.id == "model" }) else {
      throw AgentRuntimeError.capabilityUnavailable(.modelSelection)
    }
    return option
  }

  static func modelDescriptors(from session: OpenCodeACPSession) throws
    -> [AgentModelDescriptor]
  {
    try modelDescriptors(from: session.configOptions)
  }

  static func availableCurrentModelID(in session: OpenCodeACPSession) -> String? {
    guard let option = session.configOptions.first(where: { $0.id == "model" }),
      let currentValue = option.currentValue,
      option.values.contains(where: { $0.value == currentValue })
    else { return nil }
    return currentValue
  }

  private static func availableDefaultModelID(
    in option: OpenCodeACPConfigOption
  ) -> String? {
    guard let currentValue = option.currentValue,
      option.values.contains(where: { $0.value == currentValue })
    else { return nil }
    return currentValue
  }

  static func modeValue(
    for mutationIntent: AgentMutationIntent,
    readOnlyModeID: String?,
    singleAgentModeID: String? = nil,
    in session: OpenCodeACPSession
  ) throws -> String {
    guard let option = session.configOptions.first(where: { $0.id == "mode" }) else {
      throw AgentRuntimeError.capabilityUnavailable(
        mutationIntent == .readOnly ? .readOnlyExecution : .workspaceWriteInPlace
      )
    }
    if mutationIntent != .readOnly, let singleAgentModeID,
      option.values.contains(where: { $0.value == singleAgentModeID })
    {
      return singleAgentModeID
    }
    guard let expected = mutationIntent == .readOnly ? readOnlyModeID : "build",
      option.values.contains(where: { $0.value == expected })
    else {
      throw AgentRuntimeError.capabilityUnavailable(
        mutationIntent == .readOnly ? .readOnlyExecution : .workspaceWriteInPlace
      )
    }
    return expected
  }

  static func resolveModel(
    _ requested: String,
    from session: OpenCodeACPSession
  ) throws -> String {
    let models = try modelDescriptors(from: session)
    if models.contains(where: { $0.id == requested }) { return requested }
    throw AgentRuntimeError.modelUnavailable(requested)
  }

  func require(
    _ required: Set<AgentCapability>,
    from snapshot: AgentCapabilitySnapshot
  ) throws {
    guard
      let missing = required.subtracting(snapshot.effective)
        .sorted(by: { $0.rawValue < $1.rawValue })
        .first
    else { return }
    throw AgentRuntimeError.capabilityUnavailable(missing)
  }
}
