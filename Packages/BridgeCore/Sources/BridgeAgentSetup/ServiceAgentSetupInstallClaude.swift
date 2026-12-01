import BridgeAgentCore
import Foundation

extension ServiceAgentSetupInstaller {
  func reuseClaude(
    _ executable: String, in group: URL, report: @escaping @Sendable (String) async -> Void
  ) async throws -> ServiceAgentSetupRuntime {
    let registeredNode = try await claudeRegisteredNode(executable)
    if registeredNode == nil,
      let cached = try await cachedRuntime(
        in: group, providerID: .claudeCode, matchingExecutable: executable)
    {
      return cached
    }
    let project = try await validatedClaudeProbeProject()
    let node: String?
    if let registeredNode {
      guard await supportsNode(at: registeredNode, cwd: group) else {
        try Task.checkCancellation()
        throw ServiceAgentSetupInstallError.commandFailed(
          "已登记的 Node 运行时不可用，请重新登记 Claude Code 安装。")
      }
      node = registeredNode
    } else {
      node = await reusableNode(near: executable, cwd: group)
    }
    if let node {
      let version = try await probeExistingClaude(
        executable, node: node, project: project, installDirectory: group)
      return ServiceAgentSetupRuntime(
        executablePath: executable, nodeExecutablePath: node, version: version,
        installationDirectory: URL(fileURLWithPath: executable).deletingLastPathComponent().path)
    }
    try Task.checkCancellation()
    await report("补齐 Node 运行依赖")
    return try await stagedInstall(in: group) { stage in
      let node = try await installNode(in: stage)
      let version = try await probeExistingClaude(
        executable, node: node, project: project, installDirectory: stage)
      return ServiceAgentSetupRuntime(
        executablePath: executable, nodeExecutablePath: node, version: version,
        installationDirectory: stage.path)
    }
  }

  func canReuseCachedClaude(_ runtime: ServiceAgentSetupRuntime, in group: URL) async throws -> Bool
  {
    guard let node = runtime.nodeExecutablePath, FileManager.default.fileExists(atPath: node),
      await supportsNode(at: node, cwd: group)
    else {
      try Task.checkCancellation()
      return false
    }
    let launcher = versionArguments(executable: runtime.executablePath, node: node)[0]
    guard AgentExecutableResolver(environment: sourceEnvironment).resolve(launcher) != nil else {
      return false
    }
    let project = try await validatedClaudeProbeProject()
    do {
      _ = try await probeExistingClaude(
        runtime.executablePath, node: node, project: project, installDirectory: group)
      return true
    } catch ServiceAgentSetupInstallError.commandFailed {
      try Task.checkCancellation()
      return false
    }
  }

  private func validatedClaudeProbeProject() async throws -> URL? {
    do {
      return try await claudeProbeDirectory().map { URL(fileURLWithPath: $0, isDirectory: true) }
    } catch AgentRuntimeError.invalidRequest("claude.probe_project_unavailable") {
      throw ServiceAgentSetupInstallError.claudeProbeProjectUnavailable
    }
  }

  private func probeExistingClaude(
    _ executable: String, node: String, project: URL?, installDirectory: URL
  ) async throws -> String {
    do {
      return try await io.run(
        versionArguments(executable: executable, node: node), cwd: project ?? installDirectory,
        environment: installEnvironment(in: installDirectory, node: node)
      ).trimmingCharacters(in: .whitespacesAndNewlines)
    } catch ServiceAgentSetupInstallError.commandFailed(_, let diagnosticCode) where project != nil
    {
      throw ServiceAgentSetupInstallError.claudeVersionProbeFailed(diagnosticCode: diagnosticCode)
    }
  }

  func installClaudeBinary(in directory: URL) async throws -> ServiceAgentSetupRuntime {
    let name = "@anthropic-ai/claude-code"
    let metadata = try await object(
      URL(string: "https://registry.npmjs.org/@anthropic-ai%2fclaude-code/latest")!)
    let packageOS = platform.os == "windows" ? "win32" : platform.os
    let package = "\(name)-\(packageOS)-\(platform.architecture)"
    guard metadata["name"] as? String == name,
      let version = metadata["version"] as? String,
      version.range(
        of: #"^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$"#,
        options: .regularExpression) != nil,
      let dependencies = metadata["optionalDependencies"] as? [String: String],
      dependencies[package] == version
    else { throw ServiceAgentSetupInstallError.invalidMetadata("Claude Code distribution") }
    let encodedPackage = package.replacingOccurrences(of: "/", with: "%2f")
    let artifact = try await object(
      URL(string: "https://registry.npmjs.org/\(encodedPackage)/\(version)")!)
    guard artifact["name"] as? String == package, artifact["version"] as? String == version,
      let distribution = artifact["dist"] as? [String: Any],
      let download = distribution["tarball"] as? String,
      let integrity = distribution["integrity"] as? String, integrity.hasPrefix("sha512-"),
      let digest = Data(base64Encoded: String(integrity.dropFirst(7))), digest.count == 64
    else { throw ServiceAgentSetupInstallError.invalidMetadata("Claude Code package") }
    let archive = directory.appendingPathComponent("claude.tgz")
    defer { try? FileManager.default.removeItem(at: archive) }
    try await io.download(
      officialURL(download, allowedHosts: ["registry.npmjs.org"]), to: archive)
    try ServiceAgentSetupInstallIntegrity.verify(
      archive, digest: digest.map { String(format: "%02x", $0) }.joined(), algorithm: "sha512")
    try await extract(archive, into: directory)
    let entry = try executable(
      directory.appendingPathComponent("package/claude" + platform.executableSuffix))
    _ = try await io.run(
      [entry, "--version"], cwd: directory, environment: installEnvironment(in: directory))
    return ServiceAgentSetupRuntime(
      executablePath: entry, version: version, installationDirectory: directory.path)
  }
}
