import BridgeAgentCore
import Foundation

public struct ServiceAgentSetupRuntime: Codable, Equatable, Sendable {
  public let executablePath: String
  public let nodeExecutablePath: String?
  public let sdkRoot: String?
  public let version: String?
  public let installationDirectory: String

  public init(
    executablePath: String, nodeExecutablePath: String? = nil, sdkRoot: String? = nil,
    version: String? = nil, installationDirectory: String
  ) {
    self.executablePath = executablePath
    self.nodeExecutablePath = nodeExecutablePath
    self.sdkRoot = sdkRoot
    self.version = version
    self.installationDirectory = installationDirectory
  }

  func matchesExecutable(_ path: String) -> Bool {
    Self.matchesExecutable(executablePath, path)
  }

  static func matchesExecutable(_ first: String, _ second: String) -> Bool {
    let firstPath = URL(fileURLWithPath: first).resolvingSymlinksInPath().path
    let secondPath = URL(fileURLWithPath: second).resolvingSymlinksInPath().path
    return AgentPathSemantics.relativePath(firstPath, from: secondPath) == ""
  }
}

public protocol ServiceAgentSetupInstalling: Sendable {
  func prepare(
    providerID: AgentProviderID, distribution: QoderDistribution?, root: URL,
    existingExecutable: String?, report: @escaping @Sendable (String) async -> Void
  ) async throws -> ServiceAgentSetupRuntime
}

enum ServiceAgentSetupInstallError: Error, LocalizedError, Sendable {
  case unsupported(String)
  case invalidMetadata(String)
  case checksumMismatch
  case commandFailed(String, diagnosticCode: String? = nil)
  case claudeProbeProjectUnavailable
  case claudeVersionProbeFailed(diagnosticCode: String?)
  case unavailableExecutable

  var errorDescription: String? {
    switch self {
    case .unsupported(let message): message
    case .invalidMetadata(let source): "官方安装信息无效：\(source)"
    case .checksumMismatch: "下载文件完整性校验失败，请重试。"
    case .commandFailed(let command, _): "安装步骤失败：\(command)"
    case .claudeProbeProjectUnavailable:
      "Claude Code 检查项目不可用，请在登记已有安装时重新选择项目。"
    case .claudeVersionProbeFailed(let diagnosticCode):
      "Claude Code 未能在检查项目中完成版本检查\(diagnosticCode.map { "（\($0)）" } ?? "")。"
        + "请检查启动器对该项目的授权，或在登记已有安装时更换检查项目。"
    case .unavailableExecutable: "安装程序未生成可用的运行入口。"
    }
  }
}
