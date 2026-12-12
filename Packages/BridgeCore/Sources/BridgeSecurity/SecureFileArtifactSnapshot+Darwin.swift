#if canImport(Darwin) || canImport(Glibc)
  import Crypto
  #if canImport(Darwin)
    import Darwin
  #else
    import Glibc
  #endif
  import Foundation

  extension SecureFileArtifactSnapshot {
    static func validateAbsolutePath(_ path: String) throws {
      guard path.hasPrefix("/"), validPathText(path) else {
        throw SecureFileArtifactError.invalidPath
      }
    }

    static func captureSnapshot(
      at path: String,
      requiresExecutable: Bool,
      maximumBytes: UInt64
    ) throws -> Self {
      try validateCaptureLimit(maximumBytes)
      let canonicalPath = URL(fileURLWithPath: path)
        .resolvingSymlinksInPath()
        .standardizedFileURL
        .path
      try validateAbsolutePath(canonicalPath)
      let descriptor = POSIXSystem.open(canonicalPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
      guard descriptor >= 0 else { throw SecureFileArtifactError.openFailed }
      defer { POSIXSystem.close(descriptor) }

      var buffer = [UInt8]()
      let (after, digest) = try verify(
        descriptor, requiresExecutable: requiresExecutable, maximumBytes: maximumBytes,
        expectedSize: nil, buffer: &buffer)
      let modificationTime = try modificationTimeNanoseconds(after)
      return try Self(
        canonicalPath: canonicalPath,
        device: UInt64(after.st_dev),
        inode: UInt64(after.st_ino),
        fileSize: UInt64(after.st_size),
        modificationTimeNanoseconds: modificationTime,
        sha256: digest
      )
    }

    #if canImport(Darwin)
      /// Validate a regular member of an enumerated installation tree. The caller validates
      /// the relative path and selects the installation root. Reject symlinks at every
      /// component when opening, including directories replaced since enumeration.
      package static func verifyUnlinkedArtifact(
        relativePath: String, in directory: Int32, expectedSize: UInt64,
        expectedDigest: String, buffer: inout [UInt8]
      ) throws {
        let descriptor = openat(
          directory, relativePath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard descriptor >= 0 else { throw SecureFileArtifactError.openFailed }
        defer { POSIXSystem.close(descriptor) }
        let (metadata, digest) = try verify(
          descriptor, requiresExecutable: false, maximumBytes: defaultMaximumBytes,
          expectedSize: expectedSize, buffer: &buffer)
        if expectedSize > 0 {
          guard metadata.st_ino > 0 else { throw SecureFileArtifactError.invalidSnapshot }
          _ = try modificationTimeNanoseconds(metadata)
        }
        guard digest == expectedDigest else { throw SecureFileArtifactError.invalidDigest }
      }
    #endif

    private static func verify(
      _ descriptor: Int32, requiresExecutable: Bool, maximumBytes: UInt64,
      expectedSize: UInt64?, buffer: inout [UInt8]
    ) throws -> (stat, String) {
      var before = stat()
      guard fstat(descriptor, &before) == 0 else {
        throw SecureFileArtifactError.metadataUnavailable
      }
      if let expectedSize, UInt64(exactly: before.st_size) != expectedSize {
        throw SecureFileArtifactError.changed
      }
      if expectedSize == 0 {
        guard before.st_mode & S_IFMT == S_IFREG else {
          throw SecureFileArtifactError.notRegularFile
        }
        var byte: UInt8 = 0
        var count: Int
        repeat { count = POSIXSystem.read(descriptor, &byte, 1) } while count < 0 && errno == EINTR
        guard count >= 0 else { throw SecureFileArtifactError.readFailed }
        guard count == 0 else { throw SecureFileArtifactError.changed }
      } else {
        try validate(before, requiresExecutable: requiresExecutable, maximumBytes: maximumBytes)
      }
      let digest = try digest(descriptor, fileSize: UInt64(before.st_size), buffer: &buffer)

      var after = stat()
      guard fstat(descriptor, &after) == 0 else {
        throw SecureFileArtifactError.metadataUnavailable
      }
      guard sameSnapshot(before, after) else {
        throw SecureFileArtifactError.changed
      }
      return (after, digest)
    }

    private static func validPathText(_ path: String) -> Bool {
      path.utf8.count <= 16 * 1_024
        && !path.contains("\0")
        && path.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func validate(
      _ metadata: stat,
      requiresExecutable: Bool,
      maximumBytes: UInt64
    ) throws {
      let executableBits = mode_t(S_IXUSR | S_IXGRP | S_IXOTH)
      let isRegularFile = metadata.st_mode & S_IFMT == S_IFREG
      guard isRegularFile else { throw SecureFileArtifactError.notRegularFile }
      guard metadata.st_uid == getuid() || metadata.st_uid == 0,
        metadata.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0,
        metadata.st_mode & mode_t(S_ISUID | S_ISGID) == 0
      else {
        throw SecureFileArtifactError.unsafePermissions
      }
      guard !requiresExecutable || metadata.st_mode & executableBits != 0 else {
        throw SecureFileArtifactError.executableRequired
      }
      guard metadata.st_size > 0 else { throw SecureFileArtifactError.metadataUnavailable }
      guard UInt64(metadata.st_size) <= maximumBytes else {
        throw SecureFileArtifactError.fileTooLarge
      }
    }

    private static func digest(
      _ descriptor: Int32, fileSize: UInt64, buffer: inout [UInt8]
    ) throws -> String {
      var hasher = SHA256()
      let capacity = Int(min(fileSize, 64 * 1_024))
      if buffer.count < capacity {
        buffer = [UInt8](repeating: 0, count: capacity)
      }
      var bytesRead: UInt64 = 0
      while bytesRead < fileSize {
        let requested = Int(min(UInt64(buffer.count), fileSize - bytesRead))
        let count = buffer.withUnsafeMutableBytes { bytes in
          POSIXSystem.read(descriptor, bytes.baseAddress, requested)
        }
        if count == 0 { throw SecureFileArtifactError.changed }
        if count < 0 {
          if errno == EINTR { continue }
          throw SecureFileArtifactError.readFailed
        }
        bytesRead += UInt64(count)
        buffer.withUnsafeBytes {
          hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<count]))
        }
      }
      guard bytesRead <= fileSize else { throw SecureFileArtifactError.fileTooLarge }
      return hexDigest(hasher.finalize())
    }

    private static func sameSnapshot(_ first: stat, _ second: stat) -> Bool {
      first.st_dev == second.st_dev
        && first.st_ino == second.st_ino
        && first.st_size == second.st_size
        && first.modificationTime.tv_sec == second.modificationTime.tv_sec
        && first.modificationTime.tv_nsec == second.modificationTime.tv_nsec
    }

    private static func modificationTimeNanoseconds(_ metadata: stat) throws -> Int64 {
      let seconds = Int64(metadata.modificationTime.tv_sec)
      let nanoseconds = Int64(metadata.modificationTime.tv_nsec)
      guard seconds >= 0, (0..<1_000_000_000).contains(nanoseconds) else {
        throw SecureFileArtifactError.invalidModificationTime
      }
      let (base, multipliedOverflow) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
      let (result, addedOverflow) = base.addingReportingOverflow(nanoseconds)
      guard !multipliedOverflow, !addedOverflow else {
        throw SecureFileArtifactError.invalidModificationTime
      }
      return result
    }
  }
#endif
