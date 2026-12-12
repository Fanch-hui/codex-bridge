import BridgeAgentCore
import BridgeProcess
import Foundation

public enum AntigravityCLIProfiles {
  /// Uses the user's Antigravity CLI home, settings, and cached credentials.
  /// Desktop and CLI authentication are not assumed to be interchangeable.
  public static let desktopShared = AgentProfileID(rawValue: "desktop-shared")
}

public struct AntigravityCLISemanticVersion: Comparable, Equatable, Sendable {
  public let major: Int
  public let minor: Int
  public let patch: Int

  public init(major: Int, minor: Int, patch: Int) {
    self.major = major
    self.minor = minor
    self.patch = patch
  }

  public init?(_ output: String) {
    let candidates = output.split { !$0.isNumber && $0 != "." }
    guard
      let candidate = candidates.first(where: {
        $0.split(separator: ".", omittingEmptySubsequences: false).count == 3
      })
    else { return nil }
    let components = candidate.split(separator: ".", omittingEmptySubsequences: false)
    guard components.count == 3,
      let major = Int(components[0]),
      let minor = Int(components[1]),
      let patch = Int(components[2]),
      major >= 0,
      minor >= 0,
      patch >= 0
    else { return nil }
    self.init(major: major, minor: minor, patch: patch)
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    if lhs.major != rhs.major { return lhs.major < rhs.major }
    if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
    return lhs.patch < rhs.patch
  }

  public var stringValue: String { "\(major).\(minor).\(patch)" }
}

struct AntigravityCLIHelpFacts: Equatable, Sendable {
  let supportsStreamJSON: Bool
  let supportsPlanMode: Bool
  let supportsAcceptEditsMode: Bool
  let supportsConversation: Bool
  let supportsModel: Bool
  let supportsEffort: Bool
  let supportsQueuedTurns: Bool
  let supportsSandbox: Bool
  let supportsPermissionBypass: Bool

  var observedCapabilities: Set<AgentCapability> {
    var result: Set<AgentCapability> = []
    if supportsStreamJSON {
      result.insert(.sessionCreate)
      result.insert(.toolLifecycle)
      result.insert(.usage)
    }
    if supportsPlanMode && supportsStreamJSON {
      result.insert(.workspaceRead)
    }
    if supportsAcceptEditsMode && supportsStreamJSON {
      result.insert(.workspaceWriteInPlace)
    }
    if supportsConversation {
      result.insert(.sessionContinue)
    }
    if supportsModel {
      result.insert(.modelSelection)
    }
    if supportsQueuedTurns {
      result.insert(.steer)
    }
    return result
  }

  static func parse(_ output: String) -> Self {
    let plain = output.replacingOccurrences(
      of: "\u{001B}\\[[0-9;]*m",
      with: "",
      options: .regularExpression
    )
    var flags: [Substring: Substring] = [:]
    for line in plain.lowercased().split(whereSeparator: \.isNewline) {
      let option = line.drop(while: \.isWhitespace)
      let flag = option.prefix { !$0.isWhitespace && $0 != "=" }
      guard flag.hasPrefix("--"), flags[flag] == nil else { continue }
      // The input flag may describe a required output flag and its values on the same line.
      let description = option.dropFirst(flag.count)
      let end = description.range(of: "--")?.lowerBound ?? description.endIndex
      flags[flag] = description[..<end]
    }
    let inputLine = flags["--input-format"] ?? ""
    let outputLine = flags["--output-format"] ?? ""
    let modeLine = flags["--mode"] ?? ""
    let effortLine = flags["--effort"] ?? ""
    let streamJSON = inputLine.contains("stream-json") && outputLine.contains("stream-json")
    let queuedTurns = inputLine.contains("runs a turn for each")
    return Self(
      supportsStreamJSON: streamJSON,
      supportsPlanMode: modeLine.contains("plan"),
      supportsAcceptEditsMode: modeLine.contains("accept-edits"),
      supportsConversation: flags["--conversation"] != nil,
      supportsModel: flags["--model"] != nil,
      supportsEffort: ["low", "medium", "high"].allSatisfy(effortLine.contains),
      supportsQueuedTurns: streamJSON && queuedTurns,
      supportsSandbox: flags["--sandbox"] != nil,
      supportsPermissionBypass: flags["--dangerously-skip-permissions"] != nil
    )
  }
}

public struct AntigravityCLICommandResult: Equatable, Sendable {
  public let standardOutput: BoundedProcessOutput
  public let standardError: BoundedProcessOutput
  public let termination: ManagedProcessTermination
  public let timedOut: Bool

  public init(
    standardOutput: BoundedProcessOutput,
    standardError: BoundedProcessOutput,
    termination: ManagedProcessTermination,
    timedOut: Bool
  ) {
    self.standardOutput = standardOutput
    self.standardError = standardError
    self.termination = termination
    self.timedOut = timedOut
  }
}

public protocol AntigravityCLICommandRunning: Sendable {
  func run(
    argv: [String],
    workingDirectory: String?,
    environment: [String: String],
    timeout: Duration
  ) async throws -> AntigravityCLICommandResult
}

public struct AntigravityCLICommandRunner: AntigravityCLICommandRunning, Sendable {
  public let maximumOutputBytes: Int

  public init(maximumOutputBytes: Int = 1_048_576) {
    self.maximumOutputBytes = max(1, maximumOutputBytes)
  }

  public func run(
    argv: [String],
    workingDirectory: String?,
    environment: [String: String],
    timeout: Duration
  ) async throws -> AntigravityCLICommandResult {
    let output = BoundedProcessOutputCollector(maximumBytes: maximumOutputBytes)
    let error = BoundedProcessOutputCollector(maximumBytes: maximumOutputBytes)
    let process: ManagedStdioProcess
    do {
      process = try ManagedStdioProcess(
        argv: argv,
        workingDirectory: workingDirectory,
        environment: environment,
        mergeStandardError: false,
        onStandardOutput: { output.append($0) },
        onStandardError: { error.append($0) }
      )
    } catch {
      throw AgentRuntimeError.processUnavailable
    }
    process.closeStdin()
    let result = await ManagedProcessRunner(defaultTimeout: timeout).monitor(process: process)
    return AntigravityCLICommandResult(
      standardOutput: output.snapshot(),
      standardError: error.snapshot(),
      termination: result.termination,
      timedOut: result.timedOut
    )
  }
}
