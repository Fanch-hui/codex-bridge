import BridgeProcess
import Foundation

struct PiVersionProbe {
  static func read(_ launch: PiRPCLaunch) async throws -> String {
    guard !launch.executableArgv.isEmpty else { throw PiRPCError.incompatibleRuntime }
    let output = BoundedProcessOutputCollector(maximumBytes: 4 * 1_024)
    let process = try ManagedStdioProcess(
      argv: launch.executableArgv + ["--version"], workingDirectory: launch.workingDirectory,
      environment: launch.environment, mergeStandardError: false,
      onStandardOutput: { output.append($0) })
    process.closeStdin()
    let result = await ManagedProcessRunner(defaultTimeout: .seconds(10)).monitor(process: process)
    let captured = output.snapshot()
    guard result.termination == .exited(0), !result.timedOut, !captured.truncated else {
      throw PiRPCError.incompatibleRuntime
    }
    let text = captured.head.trimmingCharacters(in: .whitespacesAndNewlines)
    let pattern = #"^(?:pi\s+)?v?([0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?)$"#
    let expression = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    guard let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      let range = Range(match.range(at: 1), in: text)
    else { throw PiRPCError.incompatibleRuntime }
    return String(text[range])
  }

  static func isAtLeast(_ version: String?, major: Int, minor: Int, patch: Int) -> Bool {
    guard let version else { return false }
    let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
    let stripped = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
    let core = stripped.split(separator: "+", maxSplits: 1).first?
      .split(separator: "-", maxSplits: 1).first
    guard let core else { return false }
    let parts = core.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3,
      let lhsMajor = Int(parts[0]),
      let lhsMinor = Int(parts[1]),
      let lhsPatch = Int(parts[2]),
      lhsMajor >= 0, lhsMinor >= 0, lhsPatch >= 0
    else { return false }
    if lhsMajor != major { return lhsMajor > major }
    if lhsMinor != minor { return lhsMinor > minor }
    return lhsPatch >= patch
  }
}
