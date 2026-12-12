enum EmbeddedDSHDirectoryMember {
  case directory
  case symbolicLink
  case file(UInt64)
}

#if canImport(Darwin)
  import Darwin

  enum EmbeddedDSHDarwinDirectory {
    static func walk(
      root: UnsafeMutablePointer<CChar>,
      observe: (String, EmbeddedDSHDirectoryMember) throws -> Void
    ) throws {
      // FTS_PHYSICAL reports links without descending into them. FTS_NOCHDIR
      // keeps the process working directory intact throughout the scan.
      var paths = [root, nil]
      guard let hierarchy = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else {
        throw EmbeddedDSHRuntimeError.resourcesUnavailable
      }
      defer { _ = fts_close(hierarchy) }
      let prefixLength = strlen(root) + (root[1] == 0 ? 0 : 1)
      while true {
        errno = 0
        guard let pointer = fts_read(hierarchy) else {
          if errno != 0 { throw EmbeddedDSHRuntimeError.resourcesUnavailable }
          return
        }
        let member = pointer.pointee
        if member.fts_level == 0 {
          guard member.fts_info == FTS_D || member.fts_info == FTS_DP else {
            throw EmbeddedDSHRuntimeError.resourcesUnavailable
          }
          continue
        }
        if member.fts_info == FTS_DP { continue }
        guard member.fts_pathlen > prefixLength,
          let path = String(validatingCString: member.fts_path.advanced(by: prefixLength))
        else { throw EmbeddedDSHRuntimeError.invalidManifest }
        if path == "runtime.json" { continue }
        switch Int32(member.fts_info) {
        case FTS_D:
          try observe(path, .directory)
        case FTS_SL, FTS_SLNONE:
          try observe(path, .symbolicLink)
        case FTS_F:
          guard let stat = member.fts_statp, let size = UInt64(exactly: stat.pointee.st_size)
          else { throw EmbeddedDSHRuntimeError.resourceChanged(path) }
          try observe(path, .file(size))
        default:
          throw EmbeddedDSHRuntimeError.resourceChanged(path)
        }
      }
    }
  }
#endif
