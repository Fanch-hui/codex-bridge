import Foundation

public enum ClaudeLauncherDiagnostic: String, LocalizedError, Sendable {
  case operatorStopped = "launcher_operator_stopped"
  case generationMismatch = "launcher_generation_mismatch"
  case leaseUnavailable = "launcher_lease_unavailable"
  case leaseTimeout = "launcher_lease_timeout"
  case leaseLost = "launcher_lease_lost"
  case outputStalled = "launcher_output_stalled"

  private static let providerPrefix = "claude_"

  public init?(failureCode: String) {
    guard failureCode.hasPrefix(Self.providerPrefix) else { return nil }
    self.init(rawValue: String(failureCode.dropFirst(Self.providerPrefix.count)))
  }

  public var code: String { Self.providerPrefix + rawValue }

  public var reason: String {
    switch self {
    case .operatorStopped: "Claude Code 的工作区已由管理员停止。"
    case .generationMismatch: "Claude Code 启动器和当前工作区的运行版本不一致。"
    case .leaseUnavailable: "Claude Code 启动器暂无法取得工作区运行权限。"
    case .leaseTimeout: "Claude Code 启动器等待工作区空闲超时。"
    case .leaseLost: "Claude Code 启动器在执行中失去了工作区运行权限。"
    case .outputStalled: "Claude Code 启动器等待执行输出超时。"
    }
  }

  public var nextAction: String {
    switch self {
    case .operatorStopped: "请管理员恢复工作区，然后重新检查连接。"
    case .generationMismatch: "重新连接前，请核对启动器和工作区版本。"
    case .leaseUnavailable, .leaseTimeout: "核对工作区是否正被其他任务占用，空闲后再试。"
    case .leaseLost, .outputStalled: "先核对原生会话和已有文件变更，再选择是否继续。"
    }
  }

  public var errorDescription: String? { reason + nextAction }
}
