import BridgeSecurity
import Foundation

struct QoderHostRuntimeResources {
  let entry: SecureFileArtifactSnapshot
}

enum QoderRuntimeResources {
  static func load(directory: String?) throws -> QoderHostRuntimeResources {
    let root: URL
    if let directory {
      root = URL(fileURLWithPath: directory, isDirectory: true)
    } else if let url = Bundle.module.resourceURL {
      root = url.appendingPathComponent("QoderHost")
    } else {
      throw SecureFileArtifactError.invalidPath
    }
    var entry: SecureFileArtifactSnapshot?
    for (name, expected) in hashes {
      let snapshot = try SecureFileArtifactSnapshot.capture(
        at: root.appendingPathComponent(name).path, maximumBytes: 262144)
      guard snapshot.sha256 == expected else { throw SecureFileArtifactError.changed }
      if name == "index.mjs" { entry = snapshot }
    }
    guard let entry else { throw SecureFileArtifactError.invalidPath }
    return QoderHostRuntimeResources(entry: entry)
  }

  static let hashes: [String: String] = [
    "account-scope.mjs": "39d127d15db0b3d106bf73eb6eda6ea345c2cc2d3be574f5874e08c12a4bcde3",
    "configuration.mjs": "3666b660e4a4895fc17a5b79dc2d41d16faa8fd18ee79035a65689b504f1dfa6",
    "process.mjs": "96d78d8db77b527689da9fefd2917ebfbdf99b3a4acd87c4108e8fc5ea5b145c",
    "native-history.mjs": "dd76799e95c9b2731980d7582c406efcaacfde36822cb998cc2e9998f4779342",
    "events.mjs": "388c6d6c0964f1095250900a5173d92fd37f1789d716ff32bd7a5ec3729a868f",
    "index.mjs": "5d4b7ce66afb3821661e48fe5c8f63955d6d0033676fc609671756bed241a31b",
    "input.mjs": "04a19989345ba2b9725bec1766c97ac09c8656f41f839920d98eeaea36194ff5",
    "models.mjs": "44442327ff6a9d555993b0d6645abfb4aae97876b380884f7c9a7af7395cf877",
    "policy.mjs": "38a7fd1cdb05444eceac0cb8b09c4cdac593c52cf98f5d4662d525765ab04d8d",
    "rpc.mjs": "c06d84d9262eaa5f45896b4d97ae327853211a807cc90d998366f16a5f50084e",
    "sdk.mjs": "309b6df39cf44577c14779b7181821d195a9cfb7056d0761b2ad94857059ff48",
    "session.mjs": "966341dcd0155d93c9aed401d5d38ad79a2f462984189b54adf65ffcfaea6fa2",
    "skill-resources.mjs": "bc72e4bb849050ff2093d054c910b75c4097c06631aad44ddd70824b4e14524c",
    "usage.mjs": "ccb9b84eea18c2721793e8770627b3a501ab834ddf89a565184a6f6a66ff65e3",
    "validation.mjs": "1f93c8d0f5b22c0d735466143adfe4a132edf28e847768c0c85f5ed736d709ec",
    "write-admission.mjs": "454539d3dca1bba3ecc1d46cda5a8254c6d75d5feff2f99d524e41608c5686c0",
  ]
}
