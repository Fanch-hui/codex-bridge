import AppKit
import BridgeDesktopUI
import BridgeIPC
import BridgeServiceAppCore
import Foundation

extension BridgeServiceAppModel {
  func applyServiceStatusMode(_ status: IPCServiceStatusResponse) {
    guard let raw = status.applicationMode, raw == "full" || raw == "lite" else { return }
    applyApplicationMode(
      lightweight: raw == "lite",
      transition: status.applicationModeTransition,
      error: status.applicationModeError,
      gatewayEnabled: status.modelGatewayRunning
    )
  }

  func refreshProviderGatewayModeStatus(
    using client: any BridgeServiceClientProtocol
  ) async throws {
    applyProviderGatewayModeStatus(try await ProviderGatewayCommands.modeStatus(using: client))
  }

  @discardableResult
  func applyProviderGatewayStatus(_ resultJSON: String) throws -> ProviderGatewayModeStatus {
    let mode = try ProviderGatewayModeStatus(resultJSON: resultJSON)
    applyProviderGatewayModeStatus(mode)
    return mode
  }

  private func applyProviderGatewayModeStatus(_ mode: ProviderGatewayModeStatus) {
    applyApplicationMode(
      lightweight: mode.isLightweight,
      transition: mode.transition,
      error: mode.error,
      gatewayEnabled: mode.gatewayEnabled
    )
  }

  private func applyApplicationMode(
    lightweight: Bool,
    transition: String?,
    error: String?,
    gatewayEnabled: Bool?
  ) {
    if let gatewayEnabled, isModelGatewayEnabled != gatewayEnabled {
      isModelGatewayEnabled = gatewayEnabled
    }
    if applicationModeTransition != transition {
      applicationModeTransition = transition
    }
    if applicationModeError != error {
      applicationModeError = error
    }
    guard isLightweightMode != lightweight else { return }
    isLightweightMode = lightweight
    lightweightModeDidChange()
    if lightweight {
      cancelChatBrowserSleep()
      chatBrowserViewport.update(nil)
      if chatBrowserSessions.hasWebViews { releaseChatWebView() }
    }
  }

  func performProviderGateway(_ envelope: BridgeDesktopCommandEnvelope) {
    Task { [weak self] in
      guard let self else { return }
      do {
        let value = try BridgeDesktopEmbeddedDSHCommand.request(envelope.payload)
        guard value.action != ProviderGatewayCommands.connectionConfigurationAction else {
          throw ProviderGatewayCommandError.protectedConfiguration
        }
        let response = try await self.currentClient().providerGateway(
          IPCProviderGatewayRequest(action: value.action, payloadJSON: value.payloadJSON))
        if ProviderGatewayCommands.reportsModeStatus(value.action) {
          try self.applyProviderGatewayStatus(response.resultJSON)
        }
        self.appendEmbeddedDSHReceipt(
          .init(requestID: envelope.requestID, resultJSON: response.resultJSON))
      } catch {
        self.appendEmbeddedDSHReceipt(.init(requestID: envelope.requestID, error: error))
      }
    }
  }

  func copyProviderGatewayConnection(_ envelope: BridgeDesktopCommandEnvelope) {
    Task { [weak self] in
      guard let self else { return }
      do {
        let value = try BridgeDesktopEmbeddedDSHCommand.request(envelope.payload)
        guard value.action == ProviderGatewayCommands.connectionConfigurationAction else {
          throw ProviderGatewayCommandError.invalidAction
        }
        let response = try await self.currentClient().providerGateway(
          IPCProviderGatewayRequest(action: value.action, payloadJSON: value.payloadJSON))
        let result = try ProviderGatewayCommands.connectionConfiguration(
          resultJSON: response.resultJSON)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(result, forType: .string) else {
          throw ProviderGatewayCommandError.clipboardUnavailable
        }
        self.appendEmbeddedDSHReceipt(
          .init(requestID: envelope.requestID, resultJSON: "{\"copied\":true}"))
      } catch {
        self.appendEmbeddedDSHReceipt(.init(requestID: envelope.requestID, error: error))
      }
    }
  }
}
