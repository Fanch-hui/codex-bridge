import Foundation

extension BridgeServiceClient {
  public func prepareAppUpdate() async throws -> Bool {
    try await prepareAppUpdateStatus().canInstall
  }

  public func prepareAppUpdateStatus() async throws -> IPCAppUpdatePreparationResponse {
    do {
      let response: IPCAppUpdatePreparationResponse = try await call(
        operation: .prepareAppUpdate,
        payload: Optional<IPCMutationResponse>.none
      )
      return response
    } catch {
      throw Self.mapUnsupportedOperation(error)
    }
  }

  public func cancelAppUpdate() async throws {
    do {
      let _: IPCMutationResponse = try await call(
        operation: .cancelAppUpdate,
        payload: Optional<IPCMutationResponse>.none
      )
    } catch {
      throw Self.mapUnsupportedOperation(error)
    }
  }

  public func messageCenterSecret(_ request: IPCMessageCenterSecretRequest) async throws
    -> IPCMessageCenterSecretResponse
  {
    try await call(operation: .messageCenterSecret, payload: request)
  }

}

#if os(Windows) || os(Linux)
  extension BridgeServiceClient {
    public func shutdownServiceIfIdle() async throws -> IPCServiceShutdownResponse {
      try await call(
        operation: .shutdownServiceIfIdle,
        payload: Optional<IPCMutationResponse>.none
      )
    }

    public func shutdownService() async throws -> IPCServiceShutdownResponse {
      let response: IPCServiceShutdownResponse = try await call(
        operation: .shutdownService,
        payload: Optional<IPCMutationResponse>.none
      )
      return response
    }
  }
#endif
