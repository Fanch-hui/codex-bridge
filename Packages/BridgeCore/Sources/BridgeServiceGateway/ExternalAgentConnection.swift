import BridgeACP
import BridgeSecurity
import Foundation

public actor ExternalAgentConnection {
  public typealias Editor = @Sendable (Data) async throws -> Data

  /// A Bridge-owned file the configuration points at; written on apply, removed on revert.
  public struct CompanionFile: Sendable {
    let url: URL
    let data: Data
  }

  private struct Pending: Sendable {
    let agent: ExternalAgentConnectionAgent
    let purpose: String
    let compatibility: [String: Bool]?
    let url: URL
    let previous: Data?
    let next: Data
    let changes: [ACPJSONValue]
    let companion: CompanionFile?
    /// True when the companion file must not already exist before publishing.
    let requireAbsentCompanion: Bool
    /// A companion written by the connection this preview replaces.
    let replacedCompanionURL: URL?
  }

  private struct Journal: Codable, Sendable {
    let agent: ExternalAgentConnectionAgent
    var purpose: String? = nil
    var compatibility: [String: Bool]? = nil
    let configurationURL: URL
    let changes: [ACPJSONValue]
    let previousSHA256: String?
    let nextSHA256: String?
    var companionURL: URL? = nil
  }

  private let editor: Editor
  private let secrets: any SecretStore
  private var previews: [UUID: Pending] = [:]

  public init(secrets: any SecretStore, editor: @escaping Editor) {
    self.secrets = secrets
    self.editor = editor
  }

  public func previewModel(
    agent: ExternalAgentConnectionAgent, configurationURL: URL, endpoint: URL, model: String,
    clientToken: String, compatibility: [String: Bool] = [:], models: [String]? = nil,
    limits: [String: ExternalAgentModelLimit] = [:], codexCatalog: CompanionFile? = nil,
    credentialCommand: String? = nil, credentialClientID: String? = nil,
    replacing receipt: ExternalAgentConnectionReceipt? = nil
  ) async throws -> ExternalAgentConnectionPreview {
    var options: [String: ACPJSONValue] = [
      "endpoint": .string(endpoint.absoluteString), "model": .string(model),
      "compatibility": .object(compatibility.mapValues { .bool($0) }),
    ]
    if agent == .codexDesktop && compatibility["preserveOfficialLogin"] == true {
      guard let credentialCommand, let credentialClientID else {
        throw ExternalAgentConnectionError.invalidConfiguration
      }
      options["credentialCommand"] = .string(credentialCommand)
      options["credentialClientID"] = .string(credentialClientID)
    } else {
      options["token"] = .string(clientToken)
    }
    if let models { options["models"] = .array(models.map(ACPJSONValue.string)) }
    if let codexCatalog { options["catalogPath"] = .string(codexCatalog.url.path) }
    let configured = Set(models ?? [model])
    let known = limits.filter { configured.contains($0.key) }.compactMapValues {
      limit -> ACPJSONValue? in
      var value: [String: ACPJSONValue] = [:]
      if let context = limit.contextWindow { value["context"] = .integer(Int64(context)) }
      if let output = limit.maxOutputTokens { value["output"] = .integer(Int64(output)) }
      if let efforts = limit.reasoningEfforts, !efforts.isEmpty {
        value["efforts"] = .array(efforts.map(ACPJSONValue.string))
      }
      return value.isEmpty ? nil : .object(value)
    }
    if !known.isEmpty { options["limits"] = .object(known) }
    return try await prepare(
      agent: agent, configurationURL: configurationURL, purpose: "model",
      compatibility: compatibility, options: .object(options), companion: codexCatalog,
      replacing: receipt)
  }

  public func previewMCP(
    agent: ExternalAgentConnectionAgent, configurationURL: URL, command: String,
    arguments: [String], replacing receipt: ExternalAgentConnectionReceipt? = nil
  ) async throws -> ExternalAgentConnectionPreview {
    try await prepare(
      agent: agent, configurationURL: configurationURL, purpose: "mcp",
      compatibility: nil,
      options: .object([
        "command": .string(command), "args": .array(arguments.map(ACPJSONValue.string)),
      ]), replacing: receipt)
  }

  public func discardPreview(_ id: UUID) {
    previews.removeValue(forKey: id)
  }

  public func apply(_ id: UUID) throws -> ExternalAgentConnectionReceipt {
    guard let pending = previews[id] else { throw ExternalAgentConnectionError.invalidPreview }
    guard try read(pending.url) == pending.previous else {
      throw ExternalAgentConnectionError.configurationChanged
    }
    if pending.requireAbsentCompanion, let companion = pending.companion,
      FileManager.default.fileExists(atPath: companion.url.path)
    {
      throw ExternalAgentConnectionError.configurationChanged
    }
    try validateCodexPromptCatalog(
      agent: pending.agent, configurationURL: pending.url, changes: pending.changes)
    let receipt = ExternalAgentConnectionReceipt(previewID: id)
    let reference = try SecretReference(validating: receipt.secretReference)
    let journal = Journal(
      agent: pending.agent, purpose: pending.purpose, compatibility: pending.compatibility,
      configurationURL: pending.url, changes: pending.changes,
      previousSHA256: pending.previous.map { SecureFileRevision.digest(of: $0).sha256 },
      nextSHA256: SecureFileRevision.digest(of: pending.next).sha256,
      companionURL: pending.companion?.url ?? pending.replacedCompanionURL)
    try secrets.store(JSONEncoder().encode(journal), for: reference)
    var publishedNewCompanion = false
    do {
      if let companion = pending.companion {
        try publish(companion.data, at: companion.url)
        publishedNewCompanion = pending.requireAbsentCompanion
      }
      try publish(pending.next, at: pending.url)
    } catch let operationError {
      if publishedNewCompanion, let companion = pending.companion {
        try? removeCompanion(companion.url)
      }
      do { try secrets.remove(reference) } catch let cleanupError {
        throw ExternalAgentConnectionCleanupFailure(
          operation: .apply, operationError: operationError, cleanupError: cleanupError)
      }
      throw operationError
    }
    if let oldCompanion = pending.replacedCompanionURL,
      oldCompanion.standardizedFileURL != pending.companion?.url.standardizedFileURL
    {
      if (try? removeCompanion(oldCompanion)) != nil {
        var updatedJournal = journal
        updatedJournal.companionURL = pending.companion?.url
        try? secrets.store(JSONEncoder().encode(updatedJournal), for: reference)
      }
    }
    previews.removeValue(forKey: id)
    return receipt
  }

  public func revert(_ receipt: ExternalAgentConnectionReceipt) async throws {
    let journal = try loadJournal(receipt)
    guard let original = try read(journal.configurationURL),
      let source = String(data: original, encoding: .utf8)
    else { throw ExternalAgentConnectionError.configurationChanged }
    var revertRequest: [String: ACPJSONValue] = [
      "operation": .string("revert"), "agent": .string(journal.agent.rawValue),
      "content": .string(source), "changes": .array(journal.changes),
      // The target app may rewrite fields Bridge set (Codex Desktop resets `model`); those
      // now belong to it, so restore only what Bridge still owns.
      "keepDrifted": .bool(true),
    ]
    if let purpose = journal.purpose { revertRequest["purpose"] = .string(purpose) }
    let result = try await invoke(.object(revertRequest))
    guard let content = result["content"]?.stringValue else {
      throw ExternalAgentConnectionError.invalidConfiguration
    }
    guard try read(journal.configurationURL) == original else {
      throw ExternalAgentConnectionError.configurationChanged
    }
    try publish(Data(content.utf8), at: journal.configurationURL)
    if let companion = journal.companionURL { try removeCompanion(companion) }
    do { try secrets.remove(SecretReference(validating: receipt.secretReference)) } catch {
      throw ExternalAgentConnectionCleanupFailure(
        operation: .revert, operationError: nil, cleanupError: error)
    }
  }

  func codexPromptCatalog(_ receipt: ExternalAgentConnectionReceipt) throws -> Data? {
    let journal = try loadJournal(receipt)
    return try Self.readCodexPromptCatalog(
      agent: journal.agent, configurationURL: journal.configurationURL, changes: journal.changes)
  }

  enum InitialPublication {
    case applied, notApplied, uncertain
  }

  func initialPublication(_ receipt: ExternalAgentConnectionReceipt) async throws
    -> InitialPublication
  {
    let journal = try loadJournal(receipt)
    if let expected = journal.nextSHA256 {
      let current = try read(journal.configurationURL).map {
        SecureFileRevision.digest(of: $0).sha256
      }
      if current == expected { return .applied }
      if current == journal.previousSHA256 { return .notApplied }
      return .uncertain
    }
    // Older journals only describe the managed fields, not the original file revision.
    return try await isApplied(journal) ? .applied : .uncertain
  }

  func isApplied(_ receipt: ExternalAgentConnectionReceipt) async throws -> Bool {
    try await isApplied(loadJournal(receipt))
  }

  private func isApplied(_ journal: Journal) async throws -> Bool {
    guard let original = try read(journal.configurationURL),
      let source = String(data: original, encoding: .utf8)
    else { return false }
    var checkRequest: [String: ACPJSONValue] = [
      "operation": .string("revert"), "agent": .string(journal.agent.rawValue),
      "content": .string(source), "changes": .array(journal.changes),
    ]
    if let purpose = journal.purpose { checkRequest["purpose"] = .string(purpose) }
    let result = try await invoke(.object(checkRequest))
    guard try read(journal.configurationURL) == original else {
      throw ExternalAgentConnectionError.configurationChanged
    }
    if result["conflicts"]?.arrayValue != nil { return false }
    guard result["content"]?.stringValue != nil else {
      throw ExternalAgentConnectionError.invalidConfiguration
    }
    return true
  }

  func compatibility(_ receipt: ExternalAgentConnectionReceipt) throws -> [String: Bool] {
    let journal = try loadJournal(receipt)
    if let stored = journal.compatibility { return stored }
    var options: [String: Bool] = [:]
    if journal.agent == .codex,
      journal.companionURL?.lastPathComponent == "codex_bridge.config.toml"
    {
      options["preserveOfficialLogin"] = true
    }
    for change in journal.changes {
      let path = try Self.path(change["path"] ?? .null)
      let after = change["after"]
      guard after?["exists"]?.boolValue == true else { continue }
      if journal.agent == .codex || journal.agent == .codexDesktop {
        if path == ["web_search"], after?["value"]?.stringValue == "disabled" {
          options["disableWebSearch"] = true
        }
        if path == ["features", "multi_agent"], after?["value"]?.boolValue == false {
          options["disableMultiAgent"] = true
        }
        if journal.agent == .codex, path == ["profiles", "codex_bridge"],
          let profile = after?["value"]?.objectValue
        {
          options["preserveOfficialLogin"] = true
          if profile["web_search"]?.stringValue == "disabled" {
            options["disableWebSearch"] = true
          }
          if profile["features"]?["multi_agent"]?.boolValue == false {
            options["disableMultiAgent"] = true
          }
        }
        if journal.agent == .codexDesktop,
          path == ["model_providers", "codex_bridge_hybrid"]
        {
          options["preserveOfficialLogin"] = true
        }
      } else if journal.agent == .claude {
        if path == ["env", "CLAUDE_CODE_DISABLE_THINKING"], after?["value"]?.stringValue == "1" {
          options["disableThinking"] = true
        }
        if path == ["env", "ANTHROPIC_CUSTOM_HEADERS"] {
          options["preserveOfficialLogin"] = true
        }
      }
    }
    return options
  }

  private func prepare(
    agent: ExternalAgentConnectionAgent, configurationURL: URL, purpose: String,
    compatibility: [String: Bool]?,
    options: ACPJSONValue, companion: CompanionFile? = nil,
    replacing receipt: ExternalAgentConnectionReceipt?
  ) async throws -> ExternalAgentConnectionPreview {
    guard configurationURL.isFileURL, previews.count < 16 else {
      throw ExternalAgentConnectionError.invalidConfiguration
    }
    let previous = try read(configurationURL)
    let source: ACPJSONValue
    if let previous {
      guard previous.count <= 2 * 1_024 * 1_024,
        let content = String(data: previous, encoding: .utf8)
      else { throw ExternalAgentConnectionError.invalidConfiguration }
      source = .string(content)
    } else {
      source = .null
    }
    var request: [String: ACPJSONValue] = [
      "operation": .string("prepare"), "agent": .string(agent.rawValue),
      "purpose": .string(purpose), "content": source, purpose: options,
    ]
    var replacedCompanionURL: URL?
    if let receipt {
      let journal = try loadJournal(receipt)
      replacedCompanionURL = journal.companionURL
      guard journal.agent == agent,
        journal.configurationURL.standardizedFileURL == configurationURL.standardizedFileURL
      else { throw ExternalAgentConnectionError.invalidConfiguration }
      request["previousChanges"] = .array(journal.changes)
    }
    let result = try await invoke(.object(request))
    if let conflicts = result["conflicts"]?.arrayValue {
      throw ExternalAgentConnectionError.conflictingFields(try conflicts.map(Self.path))
    }
    guard let next = result["content"]?.stringValue,
      let changes = result["changes"]?.arrayValue
    else { throw ExternalAgentConnectionError.invalidConfiguration }
    var resolvedCompanion = companion
    var requireAbsentCompanion = false
    if let editorCompanion = result["companion"]?.objectValue {
      guard resolvedCompanion == nil,
        let filename = editorCompanion["filename"]?.stringValue,
        !filename.isEmpty, !filename.contains("/"), !filename.contains("\\"),
        filename != ".", filename != "..", !filename.contains("\0"),
        let companionContent = editorCompanion["content"]?.stringValue
      else { throw ExternalAgentConnectionError.invalidConfiguration }
      let companionURL = configurationURL.deletingLastPathComponent()
        .appendingPathComponent(filename)
      let replacingSameCompanion =
        replacedCompanionURL?.standardizedFileURL == companionURL.standardizedFileURL
      if !replacingSameCompanion {
        if FileManager.default.fileExists(atPath: companionURL.path) {
          throw ExternalAgentConnectionError.editorFailed("owned_name_in_use")
        }
        requireAbsentCompanion = true
      }
      resolvedCompanion = CompanionFile(url: companionURL, data: Data(companionContent.utf8))
    }
    try validateCodexPromptCatalog(
      agent: agent, configurationURL: configurationURL, changes: changes)
    let fields: [[String]]
    if let paths = result["fields"]?.arrayValue {
      fields = try paths.map(Self.path)
    } else {
      fields = try changes.map { change in try Self.path(change["path"] ?? .null) }
    }
    let id = UUID()
    previews[id] = Pending(
      agent: agent, purpose: purpose, compatibility: compatibility,
      url: configurationURL, previous: previous, next: Data(next.utf8),
      changes: changes, companion: resolvedCompanion,
      requireAbsentCompanion: requireAbsentCompanion, replacedCompanionURL: replacedCompanionURL)
    return ExternalAgentConnectionPreview(
      id: id, agent: agent, configurationURL: configurationURL, fields: fields)
  }

  private func loadJournal(_ receipt: ExternalAgentConnectionReceipt) throws -> Journal {
    let prefix = "agent-connection."
    guard receipt.secretReference.hasPrefix(prefix),
      let id = UUID(uuidString: String(receipt.secretReference.dropFirst(prefix.count))),
      ExternalAgentConnectionReceipt(previewID: id) == receipt
    else { throw ExternalAgentConnectionError.invalidConfiguration }
    let reference = try SecretReference(validating: receipt.secretReference)
    return try JSONDecoder().decode(Journal.self, from: secrets.load(reference))
  }

  private func invoke(_ request: ACPJSONValue) async throws -> ACPJSONValue {
    let data = try await editor(request.encodedData())
    let response = try JSONDecoder().decode(ACPJSONValue.self, from: data)
    if let error = response["error"]?.stringValue {
      throw ExternalAgentConnectionError.editorFailed(error)
    }
    guard let result = response["result"] else {
      throw ExternalAgentConnectionError.invalidConfiguration
    }
    return result
  }

  private static func path(_ value: ACPJSONValue) throws -> [String] {
    guard let array = value.arrayValue else {
      throw ExternalAgentConnectionError.invalidConfiguration
    }
    return try array.map {
      guard let value = $0.stringValue else {
        throw ExternalAgentConnectionError.invalidConfiguration
      }
      return value
    }
  }

  private func read(_ url: URL) throws -> Data? {
    do {
      return try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  private func validateCodexPromptCatalog(
    agent: ExternalAgentConnectionAgent, configurationURL: URL, changes: [ACPJSONValue]
  ) throws {
    if let data = try Self.readCodexPromptCatalog(
      agent: agent, configurationURL: configurationURL, changes: changes)
    {
      try ServiceCodexGatewayCatalog.validateLocalPromptCatalog(data)
    }
  }

  private static func readCodexPromptCatalog(
    agent: ExternalAgentConnectionAgent, configurationURL: URL, changes: [ACPJSONValue]
  ) throws -> Data? {
    // The journal lists the active profile's override after the top-level setting.
    guard agent == .codexDesktop,
      let catalog = changes.last(where: { change in
        change["path"]?.arrayValue?.last?.stringValue == "model_catalog_json"
          && change["before"]?["exists"]?.boolValue == true
          && change["after"]?["exists"]?.boolValue == false
      })
    else { return nil }
    guard let path = catalog["before"]?["value"]?.stringValue, !path.isEmpty else {
      throw ExternalAgentConnectionError.unreadableCodexPromptCatalog
    }
    let url = URL(fileURLWithPath: path, relativeTo: configurationURL.deletingLastPathComponent())
    do {
      return try url.standardizedFileURL.withUnsafeFileSystemRepresentation { path in
        guard let path else { throw ExternalAgentConnectionError.unreadableCodexPromptCatalog }
        return try SecureFileArtifactReader.read(
          at: String(cString: path), maximumBytes: 8 * 1_024 * 1_024)
      }
    } catch {
      throw ExternalAgentConnectionError.unreadableCodexPromptCatalog
    }
  }

  private func removeCompanion(_ url: URL) throws {
    do {
      try FileManager.default.removeItem(at: url)
    } catch CocoaError.fileNoSuchFile {
      return
    }
  }

  private func publish(_ data: Data, at url: URL) throws {
    let manager = FileManager.default
    let parent = url.deletingLastPathComponent()
    try manager.createDirectory(
      at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let staged = parent.appendingPathComponent(".codex-bridge-\(UUID().uuidString).tmp")
    guard
      manager.createFile(
        atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600])
    else { throw CocoaError(.fileWriteUnknown) }
    do {
      try FileReplacement.publish(staged, at: url)
    } catch let operationError {
      do { try manager.removeItem(at: staged) } catch let cleanupError {
        throw ExternalAgentConnectionCleanupFailure(
          operation: .publish, operationError: operationError, cleanupError: cleanupError)
      }
      throw operationError
    }
  }
}
