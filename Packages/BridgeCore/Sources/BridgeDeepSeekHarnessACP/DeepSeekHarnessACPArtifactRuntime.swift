import BridgeAgentCore
import BridgeSecurity
import Foundation

enum DeepSeekHarnessACPArtifactRuntime {
  struct PackageManifest: Sendable {
    let version: String?
    let nodeRequirement: DeepSeekHarnessNodeRequirement
  }

  struct SemanticVersion: Comparable, Equatable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int

    init(major: Int, minor: Int, patch: Int) {
      self.major = major
      self.minor = minor
      self.patch = patch
    }

    init?(_ value: String) {
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      let core = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
      let parts = core.split(separator: ".", omittingEmptySubsequences: false)
      guard parts.count == 3,
        let major = Int(parts[0]),
        let minor = Int(parts[1]),
        let patch = Int(parts[2]),
        major >= 0, minor >= 0, patch >= 0
      else { return nil }
      self.init(major: major, minor: minor, patch: patch)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
      if lhs.major != rhs.major { return lhs.major < rhs.major }
      if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
      return lhs.patch < rhs.patch
    }
  }

  static func isCompatibleNodeVersion(_ version: String) -> Bool {
    DeepSeekHarnessNodeRequirement(nil)!.accepts(version)
  }

  static var launchEntryRequiresNativeExecutable: Bool {
    #if os(Windows)
      false
    #else
      true
    #endif
  }

  static func canonicalPath(_ path: String, field: String) throws -> String {
    guard AgentPathSemantics.isAbsolute(path), !path.contains("\0"),
      path.utf8.count <= 16 * 1_024,
      path.rangeOfCharacter(from: .controlCharacters) == nil,
      let canonical = AgentPathSemantics.canonicalPath(
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
      )
    else {
      throw AgentRuntimeError.invalidRequest(field)
    }
    return canonical
  }

  static func findSourceRoot(startingAt executable: String) throws -> String {
    if isPublishedPackage(executable) {
      return URL(fileURLWithPath: executable).deletingLastPathComponent()
        .deletingLastPathComponent().path
    }
    var candidate = AgentPathSemantics.directoryPath(of: executable)
    var matches: [String] = []
    while let candidatePath = candidate {
      let package = try DeepSeekHarnessACPPathSupport.append("package.json", to: candidatePath)
      let lock = try? dependencyLockPath(in: candidatePath)
      if FileManager.default.fileExists(atPath: package),
        lock != nil
      {
        matches.append(candidatePath)
      }
      candidate = AgentPathSemantics.directoryPath(of: candidatePath)
    }
    guard matches.count == 1, let root = matches.first else {
      throw DeepSeekHarnessACPError.artifactInvalid("source_root")
    }
    guard AgentPathSemantics.isContained(executable, in: root) else {
      throw DeepSeekHarnessACPError.artifactInvalid("launch.executable.source_root")
    }
    return root
  }

  static func findNodeInterpreter(
    executablePath: String,
    sourceEnvironment: [String: String],
    nodeRequirement: DeepSeekHarnessNodeRequirement
  ) throws -> String {
    let shebangCandidates = try shebangInterpreters(at: executablePath)
    let pathCandidates =
      shebangCandidates
      + adjacentNodeCandidates(executablePath)
      + trustedNodeCandidates(
        sourceEnvironment: sourceEnvironment
      )
    var seen = Set<String>()
    var firstExecutable: String?
    for candidate in pathCandidates {
      guard let canonical = try? canonicalPath(candidate, field: "node_interpreter") else {
        continue
      }
      let key = AgentPathStyle.current == .windows ? canonical.lowercased() : canonical
      guard seen.insert(key).inserted else { continue }
      if (try? DeepSeekHarnessACPFileSnapshot(capturing: canonical, requiresExecutable: true))
        != nil
      {
        if shebangCandidates.contains(candidate) { return canonical }
        if firstExecutable == nil { firstExecutable = canonical }
        if let version = try? nodeVersion(at: canonical), nodeRequirement.accepts(version) {
          return canonical
        }
      }
    }
    if let firstExecutable { return firstExecutable }
    throw DeepSeekHarnessACPError.artifactInvalid("node_interpreter")
  }

  private static func shebangInterpreters(at executablePath: String) throws -> [String] {
    let data = try Data(contentsOf: URL(fileURLWithPath: executablePath), options: [.mappedIfSafe])
    let firstLine = data.prefix(4 * 1_024).split(separator: 0x0A, maxSplits: 1).first
    guard let firstLine,
      let line = String(bytes: firstLine, encoding: .utf8),
      line.hasPrefix("#!")
    else { return [] }
    let words = line.dropFirst(2).split { $0 == " " || $0 == "\t" }.map(String.init)
    guard let first = words.first else { return [] }
    if URL(fileURLWithPath: first).lastPathComponent == "env" {
      return words.dropFirst().filter { AgentPathSemantics.isAbsolute($0) }
    }
    return AgentPathSemantics.isAbsolute(first) ? [first] : []
  }

  private static func trustedNodeCandidates(sourceEnvironment: [String: String]) -> [String] {
    #if os(Windows)
      var candidates: [String] = []
      let executableName = "node.exe"
    #else
      var candidates = [
        "/opt/homebrew/opt/node@24/bin/node",
        "/opt/homebrew/opt/node@22/bin/node",
        "/opt/homebrew/bin/node",
        "/usr/local/opt/node@24/bin/node",
        "/usr/local/opt/node@22/bin/node",
        "/usr/local/bin/node",
        "/usr/bin/node",
        "/bin/node",
      ]
      let executableName = "node"
    #endif
    let path = sourceEnvironment.first(where: {
      $0.key.caseInsensitiveCompare("PATH") == .orderedSame
    })?.value
    for directory in AgentPathSemantics.splitPathList(path ?? "") {
      guard AgentPathSemantics.isAbsolute(directory), !directory.contains("\0"),
        let candidate = try? DeepSeekHarnessACPPathSupport.append(
          executableName,
          to: directory
        )
      else { continue }
      candidates.append(candidate)
    }
    return candidates
  }

  static func isPublishedPackage(_ executable: String) -> Bool {
    DeepSeekHarnessACPModernLaunch.isModernEntry(executable)
      && executable.replacingOccurrences(of: "\\", with: "/").contains(
        "/node_modules/@deepseek-ai/dsh/lib/bin.js")
  }

  private static func adjacentNodeCandidates(_ executable: String) -> [String] {
    var directory = URL(fileURLWithPath: executable).deletingLastPathComponent()
    var paths: [String] = []
    #if os(Windows)
      let name = "node.exe"
    #else
      let name = "node"
    #endif
    for _ in 0..<8 {
      paths.append(directory.appendingPathComponent(name).path)
      paths.append(directory.appendingPathComponent("bin/" + name).path)
      let parent = directory.deletingLastPathComponent()
      if parent == directory { break }
      directory = parent
    }
    return paths
  }

  static func dependencyLockPath(in sourceRoot: String) throws -> String {
    var directory = URL(fileURLWithPath: sourceRoot)
    let npm = isPublishedPackage(directory.appendingPathComponent("lib/bin.js").path)
    for _ in 0..<(npm ? 8 : 1) {
      for name in [
        "pnpm-lock.yaml", "package-lock.json", "npm-shrinkwrap.json", ".package-lock.json",
      ] {
        let path = directory.appendingPathComponent(name).path
        if FileManager.default.fileExists(atPath: path) { return path }
      }
      let parent = directory.deletingLastPathComponent()
      if parent == directory { break }
      directory = parent
    }
    throw DeepSeekHarnessACPError.artifactInvalid("dependency_lock")
  }

  static func runtimeVersion(executablePath: String, manifestPath: String) throws -> String? {
    if let version = try parseManifest(at: manifestPath).version { return version }
    let entryManifest = URL(fileURLWithPath: executablePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("package.json").path
    if FileManager.default.fileExists(atPath: entryManifest),
      let version = try parseManifest(at: entryManifest).version
    {
      return version
    }
    return nil
  }

  static func commonSourceRoot(_ manifest: String, _ lock: String) throws -> String {
    guard let manifestRoot = AgentPathSemantics.directoryPath(of: manifest),
      let lockRoot = AgentPathSemantics.directoryPath(of: lock)
    else {
      throw DeepSeekHarnessACPError.artifactInvalid("source_root")
    }
    if DeepSeekHarnessACPPathSupport.samePath(manifestRoot, lockRoot) { return manifestRoot }
    guard
      isPublishedPackage(
        URL(fileURLWithPath: manifestRoot).appendingPathComponent("lib/bin.js").path),
      AgentPathSemantics.isContained(manifestRoot, in: lockRoot)
    else {
      throw DeepSeekHarnessACPError.artifactInvalid("source_root")
    }
    return manifestRoot
  }

  static func parseManifest(at path: String) throws -> PackageManifest {
    let data = try boundedData(
      at: path,
      maximumBytes: 2 * 1_024 * 1_024,
      field: "runtime_manifest.size"
    )
    return try parseManifest(data)
  }

  static func parseManifest(_ data: Data) throws -> PackageManifest {
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      json["version"] == nil || json["version"] is String
    else {
      throw DeepSeekHarnessACPError.artifactInvalid("runtime_manifest.json")
    }
    let engines = json["engines"] as? [String: Any]
    guard json["engines"] == nil || engines != nil,
      engines?["node"] == nil || engines?["node"] is String,
      let requirement = DeepSeekHarnessNodeRequirement(engines?["node"] as? String)
    else { throw DeepSeekHarnessACPError.artifactInvalid("runtime_manifest.node_engine") }
    return PackageManifest(version: json["version"] as? String, nodeRequirement: requirement)
  }

  static func boundedData(at path: String, maximumBytes: Int, field: String) throws -> Data {
    do {
      return try SecureFileArtifactReader.read(at: path, maximumBytes: maximumBytes)
    } catch {
      throw DeepSeekHarnessACPError.artifactInvalid(field)
    }
  }
}
