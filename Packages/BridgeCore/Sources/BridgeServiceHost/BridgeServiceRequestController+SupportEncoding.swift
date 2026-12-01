import BridgeIPC
import Foundation

extension BridgeServiceRequestController {
  static func deadline() -> ContinuousClock.Instant {
    ContinuousClock.now.advanced(by: .seconds(BridgeServiceIPC.requestWorkBudgetSeconds))
  }

  static func fallbackFailure(
    requestID: String,
    code: String,
    message: String,
    retryable: Bool = false,
    diagnosticCode: String? = nil
  ) -> Data {
    if let response = try? BridgeServiceIPCCodec.failure(
      requestID: requestID,
      error: .init(
        code: code, message: message, retryable: retryable, diagnosticCode: diagnosticCode)
    ) {
      return response
    }
    let fallback =
      #"{"schema_version":1,"request_id":"invalid","payload":null,"error":{"#
      + #""code":"internal_error","message":"The service failed.","retryable":true}}"#
    return Data(fallback.utf8)
  }
}
