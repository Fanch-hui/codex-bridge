import Foundation

#if os(Windows)
  import WinSDK
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

public struct FileSystemEntryMetadata: Sendable {
  public let isDirectory: Bool
  public let isRegularFile: Bool
  public let isSymbolicLink: Bool
  public let fileSize: Int?
  public let modificationDate: Date

  public init(at url: URL) throws {
    #if os(Windows)
      var attributes = WIN32_FILE_ATTRIBUTE_DATA()
      let path = url.path.replacingOccurrences(of: "/", with: "\\")
      guard
        path.withCString(
          encodedAs: UTF16.self,
          {
            GetFileAttributesExW($0, GetFileExInfoStandard, &attributes)
          })
      else {
        throw NSError(domain: "NSWin32ErrorDomain", code: Int(GetLastError()))
      }
      isDirectory = attributes.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
      isSymbolicLink = attributes.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
      isRegularFile = !isDirectory && !isSymbolicLink
      fileSize = Int(
        exactly: (UInt64(attributes.nFileSizeHigh) << 32) | UInt64(attributes.nFileSizeLow))
      let fileTime = attributes.ftLastWriteTime
      let ticks = (UInt64(fileTime.dwHighDateTime) << 32) | UInt64(fileTime.dwLowDateTime)
      // FILETIME counts 100 ns intervals since 1601-01-01.
      modificationDate = Date(
        timeIntervalSince1970: TimeInterval(ticks / 10_000_000) - 11_644_473_600
          + TimeInterval(ticks % 10_000_000) / 10_000_000)
    #else
      // `lstat` describes the entry itself, so a symbolic link is never followed.
      var metadata = stat()
      guard url.path.withCString({ lstat($0, &metadata) }) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
      let type = metadata.st_mode & S_IFMT
      isDirectory = type == S_IFDIR
      isRegularFile = type == S_IFREG
      isSymbolicLink = type == S_IFLNK
      fileSize = Int(exactly: metadata.st_size)
      let timespec = metadata.modificationTime
      modificationDate = Date(
        timeIntervalSince1970: TimeInterval(timespec.tv_sec)
          + TimeInterval(timespec.tv_nsec) / 1_000_000_000)
    #endif
  }
}
