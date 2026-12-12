import BridgeAgentCore
import BridgeSecurity
import Crypto
import Foundation

#if canImport(Darwin)
  import Darwin
#endif

package struct EmbeddedDSHRuntimeResources: Sendable {
  package let root: URL
  package let node: SecureFileArtifactSnapshot
  package let entry: SecureFileArtifactSnapshot
  private let providerFiles: [String: Manifest.File]

  package static func load(root: URL) throws -> Self {
    let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
    let manifestURL = canonicalRoot.appendingPathComponent("runtime.json")
    let before: SecureFileArtifactSnapshot
    let manifest: Manifest
    do {
      before = try SecureFileArtifactSnapshot.capture(
        at: manifestURL.path, maximumBytes: 32 * 1_024 * 1_024)
      guard AgentPathSemantics.isContained(before.canonicalPath, in: canonicalRoot.path) else {
        throw EmbeddedDSHRuntimeError.invalidManifest
      }
      manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
      guard
        before
          == (try SecureFileArtifactSnapshot.capture(
            at: manifestURL.path, maximumBytes: 32 * 1_024 * 1_024))
      else { throw EmbeddedDSHRuntimeError.invalidManifest }
    } catch let error as EmbeddedDSHRuntimeError {
      throw error
    } catch {
      throw EmbeddedDSHRuntimeError.invalidManifest
    }

    guard manifest.protocolVersion == 1,
      manifest.dshVersion == "0.2.2-rc.5",
      manifest.dshCommit == "9c2670d3bce5275e0d1610272958121af87787bb",
      manifest.platform == EmbeddedDSHRuntimeTarget.platform,
      manifest.architecture == EmbeddedDSHRuntimeTarget.architecture
    else { throw EmbeddedDSHRuntimeError.incompatibleRuntime }

    let validator = try ResourceValidator(root: canonicalRoot, manifest: manifest)
    let snapshots = try validator.validate()
    guard let node = snapshots[validator.key(manifest.node)],
      let entry = snapshots[validator.key(manifest.entry)]
    else { throw EmbeddedDSHRuntimeError.invalidManifest }
    // Only provider entrypoints are opened separately after full validation. Do not retain
    // the entire runtime manifest and its lookup tables in the process-wide cache.
    let providerFiles = validator.files.filter { $0.key.hasPrefix("provider/") }
    return Self(root: canonicalRoot, node: node, entry: entry, providerFiles: providerFiles)
  }

  package func snapshotProviderFile(
    relativePath: String, requiresExecutable: Bool = false
  ) throws -> SecureFileArtifactSnapshot {
    guard let file = providerFiles[ResourceValidator.pathKey(relativePath)],
      let snapshot = try ResourceValidator.validateFile(
        file, root: root, requiresExecutable: requiresExecutable)
    else { throw EmbeddedDSHRuntimeError.invalidManifest }
    return snapshot
  }

  package func validateEntrypoints() throws {
    do {
      guard
        node
          == (try SecureFileArtifactSnapshot.capture(
            at: node.canonicalPath, requiresExecutable: true)),
        entry == (try SecureFileArtifactSnapshot.capture(at: entry.canonicalPath))
      else { throw EmbeddedDSHRuntimeError.resourceChanged("运行入口") }
    } catch let error as EmbeddedDSHRuntimeError {
      throw error
    } catch {
      throw EmbeddedDSHRuntimeError.resourceChanged("运行入口")
    }
  }
}

private struct Manifest: Decodable, Sendable {
  struct File: Decodable, Sendable {
    let path: String
    let sha256: String
  }
  struct Link: Decodable, Sendable {
    let path: String
    let target: String
  }

  let protocolVersion: Int
  let dshVersion: String
  let dshCommit: String
  let node: String
  let entry: String
  let platform: String
  let architecture: String
  let files: [File]
  let links: [Link]
}

private struct ResourceValidator: Sendable {
  let root: URL
  let manifest: Manifest
  let files: [String: Manifest.File]
  let links: [String: Manifest.Link]

  init(root: URL, manifest: Manifest) throws {
    guard !manifest.files.isEmpty, manifest.files.count + manifest.links.count <= 200_000 else {
      throw EmbeddedDSHRuntimeError.invalidManifest
    }
    self.root = root
    self.manifest = manifest
    var files: [String: Manifest.File] = [:]
    var links: [String: Manifest.Link] = [:]
    for file in manifest.files {
      guard Self.validPath(file.path), Self.validDigest(file.sha256) else {
        throw EmbeddedDSHRuntimeError.invalidManifest
      }
      let key = Self.pathKey(file.path)
      guard files.updateValue(file, forKey: key) == nil else {
        throw EmbeddedDSHRuntimeError.invalidManifest
      }
    }
    for link in manifest.links {
      guard Self.validPath(link.path), !link.target.isEmpty, !link.target.contains("\0"),
        !AgentPathSemantics.isAbsolute(link.target)
      else { throw EmbeddedDSHRuntimeError.invalidManifest }
      let key = Self.pathKey(link.path)
      guard files[key] == nil, links.updateValue(link, forKey: key) == nil else {
        throw EmbeddedDSHRuntimeError.invalidManifest
      }
    }
    guard Self.validPath(manifest.node), Self.validPath(manifest.entry),
      files[Self.pathKey(manifest.node)] != nil, files[Self.pathKey(manifest.entry)] != nil
    else { throw EmbeddedDSHRuntimeError.invalidManifest }
    self.files = files
    self.links = links
  }

  func key(_ path: String) -> String { Self.pathKey(path) }

  func validate() throws -> [String: SecureFileArtifactSnapshot] {
    let allFiles = manifest.files
    let nodeKey = key(manifest.node)
    let entryKey = key(manifest.entry)
    #if canImport(Darwin)
      // Foundation may preserve the system's /var and /tmp aliases. Anchor the
      // checks at the runtime root, then disallow all symlinks below that root.
      guard let resolved = realpath(root.path, nil) else {
        throw EmbeddedDSHRuntimeError.resourcesUnavailable
      }
      defer { free(resolved) }
      let directory = open(resolved, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
      guard directory >= 0 else { throw EmbeddedDSHRuntimeError.resourcesUnavailable }
      defer { _ = Darwin.close(directory) }
      let sizes = try readListing { observe in
        try EmbeddedDSHDarwinDirectory.walk(root: resolved, observe: observe)
      }
    #else
      let sizes = try readListing(walk: walkDirectory)
    #endif
    for link in links.values { try validateLink(link) }
    let workers = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount), allFiles.count)
    let results = ValidationResults()
    DispatchQueue.concurrentPerform(iterations: workers) { worker in
      do {
        var entrypoints: [String: SecureFileArtifactSnapshot] = [:]
        let start = allFiles.count * worker / workers
        let end = allFiles.count * (worker + 1) / workers
        #if canImport(Darwin)
          var buffer = [UInt8]()
        #endif
        for index in start..<end {
          let file = allFiles[index]
          let path = key(file.path)
          let executable = path == nodeKey
          #if canImport(Darwin)
            if !executable, path != entryKey {
              guard let size = sizes[path] else { throw EmbeddedDSHRuntimeError.invalidManifest }
              do {
                try SecureFileArtifactSnapshot.verifyUnlinkedArtifact(
                  relativePath: file.path, in: directory, expectedSize: size,
                  expectedDigest: file.sha256, buffer: &buffer)
              } catch {
                throw EmbeddedDSHRuntimeError.resourceChanged(file.path)
              }
              continue
            }
          #endif
          let snapshot = try Self.validateFile(
            file, root: root, requiresExecutable: executable, listedSize: sizes[path])
          if executable || path == entryKey {
            guard let snapshot else { throw EmbeddedDSHRuntimeError.invalidManifest }
            entrypoints[path] = snapshot
          }
        }
        results.append(entrypoints)
      } catch {
        results.fail(error)
      }
    }
    return try results.value()
  }

  /// Every regular file and symbolic link must appear exactly once in the manifest.
  private func readListing(
    walk: (_ observe: (String, EmbeddedDSHDirectoryMember) throws -> Void) throws -> Void
  ) throws -> [String: UInt64] {
    var sizes: [String: UInt64] = [:]
    sizes.reserveCapacity(files.count)
    var seenLinks = Set<String>()
    try walk { path, member in
      if path == "runtime.json" { return }
      let lookup = key(path)
      switch member {
      case .directory:
        guard Self.validPath(path) else { throw EmbeddedDSHRuntimeError.invalidManifest }
      case .symbolicLink:
        guard links[lookup] != nil, seenLinks.insert(lookup).inserted else {
          try rejectUnlistedPath(path)
        }
      case .file(let size):
        guard files[lookup] != nil, sizes[lookup] == nil else { try rejectUnlistedPath(path) }
        sizes[lookup] = size
      }
    }
    guard sizes.count == files.count, seenLinks.count == links.count else {
      throw EmbeddedDSHRuntimeError.invalidManifest
    }
    return sizes
  }

  private func rejectUnlistedPath(_ path: String) throws -> Never {
    guard Self.validPath(path) else { throw EmbeddedDSHRuntimeError.invalidManifest }
    throw EmbeddedDSHRuntimeError.resourceChanged(path)
  }

  #if !canImport(Darwin)
    private func walkDirectory(
      observe: (String, EmbeddedDSHDirectoryMember) throws -> Void
    ) throws {
      guard let enumerator = FileManager.default.enumerator(atPath: root.path) else {
        throw EmbeddedDSHRuntimeError.resourcesUnavailable
      }
      while let path = enumerator.nextObject() as? String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        if normalized == "runtime.json" { continue }
        guard Self.validPath(normalized) else { throw EmbeddedDSHRuntimeError.invalidManifest }
        let metadata: FileSystemEntryMetadata
        do {
          metadata = try FileSystemEntryMetadata(at: root.appendingPathComponent(normalized))
        } catch {
          throw EmbeddedDSHRuntimeError.resourceChanged(normalized)
        }
        if metadata.isSymbolicLink {
          try observe(normalized, .symbolicLink)
        } else if metadata.isRegularFile,
          let size = metadata.fileSize.flatMap(UInt64.init(exactly:))
        {
          try observe(normalized, .file(size))
        } else if metadata.isDirectory {
          try observe(normalized, .directory)
        } else {
          throw EmbeddedDSHRuntimeError.resourceChanged(normalized)
        }
      }
    }
  #endif

  private func validateLink(_ link: Manifest.Link) throws {
    let url = root.appendingPathComponent(link.path)
    do {
      guard try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == link.target,
        FileManager.default.fileExists(atPath: url.path),
        AgentPathSemantics.isContained(
          url.resolvingSymlinksInPath().standardizedFileURL.path, in: root.path)
      else { throw EmbeddedDSHRuntimeError.resourceChanged(link.path) }
    } catch let error as EmbeddedDSHRuntimeError {
      throw error
    } catch {
      throw EmbeddedDSHRuntimeError.resourceChanged(link.path)
    }
  }

  /// `listedSize` comes from the directory pass, which already proved the entry is a regular
  /// file inside the root; without it the path is resolved and checked here.
  static func validateFile(
    _ file: Manifest.File, root: URL, requiresExecutable: Bool, listedSize: UInt64? = nil
  ) throws -> SecureFileArtifactSnapshot? {
    let url = root.appendingPathComponent(file.path)
    let resolved = listedSize == nil ? url.resolvingSymlinksInPath().standardizedFileURL : url
    guard AgentPathSemantics.isContained(resolved.path, in: root.path) else {
      throw EmbeddedDSHRuntimeError.resourceChanged(file.path)
    }
    do {
      let size: UInt64
      if let listedSize {
        size = listedSize
      } else {
        let attributes = try FileManager.default.attributesOfItem(atPath: resolved.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
          let value = (attributes[.size] as? NSNumber)?.uint64Value
        else { throw EmbeddedDSHRuntimeError.resourceChanged(file.path) }
        size = value
      }
      if size == 0 {
        guard !requiresExecutable, file.sha256 == Self.emptySHA256 else {
          throw EmbeddedDSHRuntimeError.resourceChanged(file.path)
        }
        guard try SecureFileArtifactReader.read(at: resolved.path, maximumBytes: 1).isEmpty else {
          throw EmbeddedDSHRuntimeError.resourceChanged(file.path)
        }
        return nil
      }
      let snapshot = try SecureFileArtifactSnapshot.capture(
        at: resolved.path, requiresExecutable: requiresExecutable)
      guard snapshot.sha256 == file.sha256,
        AgentPathSemantics.isContained(snapshot.canonicalPath, in: root.path)
      else {
        throw EmbeddedDSHRuntimeError.resourceChanged(file.path)
      }
      return snapshot
    } catch let error as EmbeddedDSHRuntimeError {
      throw error
    } catch {
      throw EmbeddedDSHRuntimeError.resourceChanged(file.path)
    }
  }

  private static func validPath(_ path: String) -> Bool {
    guard !path.isEmpty, path.utf8.count <= 16 * 1_024,
      path.rangeOfCharacter(from: .controlCharacters) == nil
    else { return false }
    #if os(Windows)
      return !path.contains("\\") && AgentPathSemantics.relativeComponents(path) != nil
    #else
      return !path.utf8.contains(92)
        && path.utf8.split(separator: 47, omittingEmptySubsequences: false).allSatisfy { part in
          !part.isEmpty && !part.elementsEqual([46]) && !part.elementsEqual([46, 46])
        }
    #endif
  }

  static func pathKey(_ path: String) -> String {
    #if os(Windows)
      path.lowercased()
    #else
      path
    #endif
  }

  private static func validDigest(_ digest: String) -> Bool {
    digest.utf8.count == 64
      && digest.utf8.allSatisfy {
        (48...57).contains($0) || (97...102).contains($0)
      }
  }

  private static let emptySHA256 = SHA256.hash(data: Data())
    .map { String(format: "%02x", $0) }.joined()
}

private final class ValidationResults: @unchecked Sendable {
  private let lock = NSLock()
  private var entrypoints: [String: SecureFileArtifactSnapshot] = [:]
  private var failure: (any Error)?

  func append(_ values: [String: SecureFileArtifactSnapshot]) {
    lock.withLock { entrypoints.merge(values) { previous, _ in previous } }
  }

  func fail(_ error: any Error) {
    lock.withLock { if failure == nil { failure = error } }
  }

  func value() throws -> [String: SecureFileArtifactSnapshot] {
    try lock.withLock {
      if let failure { throw failure }
      return entrypoints
    }
  }
}
