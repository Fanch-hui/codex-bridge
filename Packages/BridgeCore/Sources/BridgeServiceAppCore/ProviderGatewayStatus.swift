import BridgeIPC
import Foundation

public struct ProviderGatewayModeStatus: Equatable, Sendable {
  public let isLightweight: Bool
  public let transition: String?
  public let error: String?
  public let gatewayEnabled: Bool

  /// Decodes the result of a provider gateway action that reports the application mode.
  public init(resultJSON: String) throws {
    let value = try JSONDecoder().decode(ModeStatus.self, from: Data(resultJSON.utf8))
    isLightweight = value.mode == .lite
    transition = value.transition
    error = value.error
    gatewayEnabled = value.gateway.enabled
  }
}

private struct ModeStatus: Decodable {
  enum Mode: String, Decodable { case full, lite }
  struct Gateway: Decodable { let enabled: Bool }
  let mode: Mode
  let transition: String?
  let error: String?
  let gateway: Gateway
}

public enum ProviderGatewayCommandError: LocalizedError {
  case invalidAction
  case clipboardUnavailable
  case protectedConfiguration

  public var errorDescription: String? {
    switch self {
    case .invalidAction, .protectedConfiguration: return "请使用复制操作获取应用配置。"
    case .clipboardUnavailable: return "剪贴板不可用。"
    }
  }
}

public enum ProviderGatewayCommands {
  public static let connectionConfigurationAction = "clients.configuration"

  /// Whether the action's result carries a mode status the shell must apply.
  public static func reportsModeStatus(_ action: String) -> Bool {
    ["status", "mode.status", "mode.set", "mode.cancel", "onboarding.complete"].contains(action)
  }

  /// Reads the mode status; older services answer `invalid_state` and are asked for `status`.
  public static func modeStatus(using client: any BridgeServiceClientProtocol) async throws
    -> ProviderGatewayModeStatus
  {
    do {
      let response = try await client.providerGateway(
        IPCProviderGatewayRequest(action: "mode.status"))
      return try ProviderGatewayModeStatus(resultJSON: response.resultJSON)
    } catch {
      guard BridgeServiceErrorMessage.remoteFailure(error)?.code == "invalid_state" else {
        throw error
      }
      let response = try await client.providerGateway(IPCProviderGatewayRequest(action: "status"))
      return try ProviderGatewayModeStatus(resultJSON: response.resultJSON)
    }
  }

  /// The copyable application configuration returned by `clients.configuration`.
  public static func connectionConfiguration(resultJSON: String) throws -> String {
    try JSONDecoder().decode(Configuration.self, from: Data(resultJSON.utf8)).configuration
  }

  private struct Configuration: Decodable {
    let configuration: String
  }
}
