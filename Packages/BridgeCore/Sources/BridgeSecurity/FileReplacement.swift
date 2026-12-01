import Foundation

#if os(Windows)
  import WinSDK
#elseif os(Linux)
  import Glibc
#endif

/// Publishes a staged sibling file at its final location, replacing any existing file.
public enum FileReplacement {
  public struct Failure: Error, Equatable {
    public let code: Int32
  }

  public static func publish(_ staged: URL, at destination: URL) throws {
    #if os(Windows)
      // Corelibs Foundation's replaceItemAt traps on Windows.
      let moved = staged.path.withCString(encodedAs: UTF16.self) { source in
        destination.path.withCString(encodedAs: UTF16.self) { target in
          MoveFileExW(
            source, target, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
        }
      }
      guard moved else { throw Failure(code: Int32(GetLastError())) }
    #elseif os(Linux)
      // Corelibs Foundation can remove the destination before a replacement fails.
      guard Glibc.rename(staged.path, destination.path) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
    #else
      let manager = FileManager.default
      if manager.fileExists(atPath: destination.path) {
        _ = try manager.replaceItemAt(destination, withItemAt: staged)
      } else {
        try manager.moveItem(at: staged, to: destination)
      }
    #endif
  }
}
