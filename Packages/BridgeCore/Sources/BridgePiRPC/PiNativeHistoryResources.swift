import BridgeSecurity
import Foundation

struct PiNativeHistoryResources {
  let script: SecureFileArtifactSnapshot

  static func load() throws -> Self {
    guard let root = Bundle.module.resourceURL?.appendingPathComponent("PiNativeHistory") else {
      throw PiRPCError.invalidArgument("pi_history_resource_missing")
    }
    let script = try SecureFileArtifactSnapshot.capture(
      at: root.appendingPathComponent("native-history.mjs").path, maximumBytes: 128 * 1_024)
    guard script.sha256 == expectedSHA256 else {
      throw PiRPCError.invalidArgument("pi_history_resource_identity")
    }
    return Self(script: script)
  }

  static let expectedSHA256 = "8c507b72c25737c5999cda797137d5d269a587b7ea3b4a0ca14c51a9d8cf2f50"
}
