#if !os(Windows)
  import Foundation

  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #endif

  /// Descriptor-level checks shared by project writes and directory mutations.
  enum SecureProjectDescriptorChecks {
    static func validateRoot(_ descriptor: Int32, root: RegisteredRoot) throws {
      var metadata = stat()
      guard fstat(descriptor, &metadata) == 0 else { throw PathSecurityError.writeFailed(errno) }
      guard (metadata.st_mode & S_IFMT) == S_IFDIR else {
        throw PathSecurityError.rootUnavailable
      }
      let identity = FileSystemIdentity(
        device: UInt64(metadata.st_dev),
        inode: UInt64(metadata.st_ino)
      )
      guard identity == root.identity else {
        throw PathSecurityError.rootIdentityChanged
      }
    }

    static func isDirectoryOnRootDevice(_ descriptor: Int32, root: RegisteredRoot) -> Bool {
      var metadata = stat()
      guard fstat(descriptor, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFDIR else {
        return false
      }
      let identity = FileSystemIdentity(
        device: UInt64(metadata.st_dev),
        inode: UInt64(metadata.st_ino)
      )
      return identity.device == root.identity.device
    }

    static func validateRegularFile(_ descriptor: Int32, root: RegisteredRoot) throws -> stat {
      var metadata = stat()
      guard fstat(descriptor, &metadata) == 0 else { throw PathSecurityError.writeFailed(errno) }
      guard (metadata.st_mode & S_IFMT) == S_IFREG else {
        throw PathSecurityError.unsupportedFileType
      }
      let identity = FileSystemIdentity(
        device: UInt64(metadata.st_dev),
        inode: UInt64(metadata.st_ino)
      )
      guard identity.device == root.identity.device else {
        throw PathSecurityError.pathEscapeBlocked
      }
      return metadata
    }

    static func readFull(descriptor: Int32, maximumBytes: Int) throws -> Data {
      var result = Data()
      var buffer = [UInt8](repeating: 0, count: min(16 * 1_024, maximumBytes + 1))
      while result.count <= maximumBytes {
        let requested = min(buffer.count, maximumBytes + 1 - result.count)
        let count = buffer.withUnsafeMutableBytes { bytes in
          POSIXSystem.read(descriptor, bytes.baseAddress, requested)
        }
        if count == 0 { return result }
        guard count > 0 else {
          if errno == EINTR { continue }
          throw PathSecurityError.readFailed(errno)
        }
        result.append(contentsOf: buffer.prefix(count))
      }
      throw PathSecurityError.fileTooLarge(maximumBytes: maximumBytes)
    }
  }
#endif
