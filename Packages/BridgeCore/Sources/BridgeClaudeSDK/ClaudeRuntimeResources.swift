import BridgeSecurity
import Foundation

struct ClaudeHostRuntimeResources {
  let entry: SecureFileArtifactSnapshot
  let lock: SecureFileArtifactSnapshot
  let vendor: SecureFileArtifactSnapshot
}

enum ClaudeRuntimeResources {
  static func load(directory: String?) throws -> ClaudeHostRuntimeResources {
    let root: URL
    if let directory {
      root = URL(fileURLWithPath: directory, isDirectory: true)
    } else if let url = Bundle.module.resourceURL {
      root = url.appendingPathComponent("ClaudeHost")
    } else {
      throw SecureFileArtifactError.invalidPath
    }
    var files: [String: SecureFileArtifactSnapshot] = [:]
    for (name, expected) in hashes {
      let maximum: UInt64 = name == "vendor.mjs" ? 4 * 1_024 * 1_024 : 1_024 * 1_024
      let snapshot = try SecureFileArtifactSnapshot.capture(
        at: root.appendingPathComponent(name).path, maximumBytes: maximum)
      guard snapshot.sha256 == expected else { throw SecureFileArtifactError.changed }
      files[name] = snapshot
    }
    guard let entry = files["index.mjs"], let lock = files["package-lock.json"],
      let vendor = files["vendor.mjs"]
    else { throw SecureFileArtifactError.invalidPath }
    return ClaudeHostRuntimeResources(entry: entry, lock: lock, vendor: vendor)
  }

  static let hashes: [String: String] = [
    "CLAUDE-SDK-LICENSE.txt": "8ce94b9478bb9868f9641f818e06cd722fbe55d4c22e2d2ed11971b20146173a",
    "configuration.mjs": "7ffe8e6801e8fb919aa6b531e856085e069450757373cc5dfba136fcd1c74957",
    "events.mjs": "30230820c860a33c83d9283d1c384261da32524ec2a8ee4e687c8be89e98c38a",
    "index.mjs": "b4782c2f5e35167a1aff02a25a65302223f43a4387ed56957bd83cb8b1b70cf8",
    "input.mjs": "04a19989345ba2b9725bec1766c97ac09c8656f41f839920d98eeaea36194ff5",
    "launcher-diagnostic.mjs": "9fb3e2379db96e8270f1622b06796c99e64a13c10578e279dad509c7482a8337",
    "package-lock.json": "079cd784f8870e63da77915fb489ab8707aa4399ceb6b5f7e41c562621e34617",
    "package.json": "140e89bbfd4238bceb183e722df8425881ddadcf6d488162cf5fc39c8bfeeb7c",
    "policy.mjs": "c9676559fff67ee9c5ac2d40e0b1995190b5ee7116d72351acde7d89ce53f06d",
    "process.mjs": "4f16660e062c65cdc5baa77af6444e8ca5169f9f60efb450713f970984663de5",
    "rpc.mjs": "c7e300b1220464f8560d5a690414a8fa313e5abe985ad2d7324aa413bc131c4b",
    "sdk.mjs": "c3063c3bd87f1cdc293a79cd500f93b988449e2dc41dd62b91236e5cdcb956c1",
    "session.mjs": "ff9898efbe2fe64b447d5db732700e36d0ab0d64c24651574bd619c2fada1423",
    "validation.mjs": "6af1c980e8cba981bc457cdd073ac314ee2c3b8e79af61623b55c9b275261963",
    "vendor.mjs": "cd044f1caef1aeac376f3cd6d612af53ee64d641e64d59663b352f079fc53abd",
    "workspace-files.mjs": "735a6929b02ab926b8c0f0f4e75d507d5120c64e54052a82558dd22f3328baba",
    "write-admission.mjs": "6e26d7e0575a7461cab9c0ee43c5b4b6189ba53ac63d4a165927eec96690d0c7",
  ]
}
