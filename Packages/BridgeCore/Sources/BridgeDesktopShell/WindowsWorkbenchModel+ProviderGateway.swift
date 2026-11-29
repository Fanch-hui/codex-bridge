#if os(Windows) || os(Linux)
  import BridgeDesktopUI
  import BridgeIPC
  import BridgeServiceAppCore
  import Foundation

  extension WindowsWorkbenchModel {
    @discardableResult
    func applyServiceStatusMode(_ status: IPCServiceStatusResponse) -> Bool {
      guard let raw = status.applicationMode, raw == "full" || raw == "lite" else { return false }
      return applyApplicationMode(
        lightweight: raw == "lite",
        transition: status.applicationModeTransition,
        error: status.applicationModeError,
        gatewayEnabled: status.modelGatewayRunning
      )
    }

    func refreshProviderGatewayModeStatus() async throws {
      applyProviderGatewayModeStatus(try await ProviderGatewayCommands.modeStatus(using: client))
    }

    @discardableResult
    func applyProviderGatewayStatus(_ resultJSON: String) throws -> ProviderGatewayModeStatus {
      let mode = try ProviderGatewayModeStatus(resultJSON: resultJSON)
      applyProviderGatewayModeStatus(mode)
      return mode
    }

    private func applyProviderGatewayModeStatus(_ mode: ProviderGatewayModeStatus) {
      if applyApplicationMode(
        lightweight: mode.isLightweight,
        transition: mode.transition,
        error: mode.error,
        gatewayEnabled: mode.gatewayEnabled
      ) {
        publishDisplay()
      }
    }

    @discardableResult
    private func applyApplicationMode(
      lightweight: Bool,
      transition: String?,
      error: String?,
      gatewayEnabled: Bool?
    ) -> Bool {
      var changed = false
      if let gatewayEnabled, isModelGatewayEnabled != gatewayEnabled {
        isModelGatewayEnabled = gatewayEnabled
      }
      if applicationModeTransition != transition {
        applicationModeTransition = transition
        changed = true
      }
      if applicationModeError != error {
        applicationModeError = error
        changed = true
      }
      let wasLightweight = isLightweightMode
      guard wasLightweight != lightweight else { return changed }
      isLightweightMode = lightweight
      lightweightModeDidChange(from: wasLightweight)
      CodexBridgeDesktopApplication.updateBrowserMemoryPolicy(model: self)
      return true
    }

    func performProviderGateway(_ envelope: BridgeDesktopCommandEnvelope) async {
      let receipt: BridgeDesktopEmbeddedDSHReceipt
      do {
        guard connectionState == .connected else { throw BridgeServiceClientError.unavailable }
        let value = try BridgeDesktopEmbeddedDSHCommand.request(envelope.payload)
        guard value.action != ProviderGatewayCommands.connectionConfigurationAction else {
          throw ProviderGatewayCommandError.protectedConfiguration
        }
        let response = try await client.providerGateway(
          IPCProviderGatewayRequest(action: value.action, payloadJSON: value.payloadJSON))
        if ProviderGatewayCommands.reportsModeStatus(value.action) {
          try applyProviderGatewayStatus(response.resultJSON)
        }
        receipt = .init(requestID: envelope.requestID, resultJSON: response.resultJSON)
      } catch {
        receipt = .init(requestID: envelope.requestID, error: error)
      }
      appendEmbeddedDSHReceipt(receipt)
    }

    func copyProviderGatewayConnection(_ envelope: BridgeDesktopCommandEnvelope) async {
      let receipt: BridgeDesktopEmbeddedDSHReceipt
      do {
        guard connectionState == .connected else { throw BridgeServiceClientError.unavailable }
        let value = try BridgeDesktopEmbeddedDSHCommand.request(envelope.payload)
        guard value.action == ProviderGatewayCommands.connectionConfigurationAction else {
          throw ProviderGatewayCommandError.invalidAction
        }
        let response = try await client.providerGateway(
          IPCProviderGatewayRequest(action: value.action, payloadJSON: value.payloadJSON))
        let result = try ProviderGatewayCommands.connectionConfiguration(
          resultJSON: response.resultJSON)
        guard DesktopPlatformHost.copy(result) else {
          throw ProviderGatewayCommandError.clipboardUnavailable
        }
        receipt = .init(requestID: envelope.requestID, resultJSON: "{\"copied\":true}")
      } catch {
        receipt = .init(requestID: envelope.requestID, error: error)
      }
      appendEmbeddedDSHReceipt(receipt)
    }
  }
#endif
