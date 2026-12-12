#if os(Windows)
  import Dispatch
  import Foundation
  import WinSDK

  /// Reads and closes the parent ends of a managed process's output pipes.
  final class ManagedWindowsProcessOutput: @unchecked Sendable {
    private struct OutputPipe {
      let file: FileHandle
      let deliver: ManagedStdioProcess.OutputHandler
      var ended = false

      mutating func readAvailable(into buffer: inout [UInt8]) -> Bool {
        guard !ended else { return false }
        let handle = file._handle
        var available: DWORD = 0
        // Foundation can block reading an idle Windows pipe. Read only the bytes
        // already buffered, with a single reader protected by the output lock.
        guard PeekNamedPipe(handle, nil, 0, nil, &available, nil) else {
          ended = true
          return false
        }
        guard available > 0 else { return false }
        var count: DWORD = 0
        let succeeded = buffer.withUnsafeMutableBytes { bytes in
          ReadFile(handle, bytes.baseAddress, min(available, DWORD(bytes.count)), &count, nil)
        }
        guard succeeded, count > 0 else {
          ended = true
          return false
        }
        deliver(Data(buffer.prefix(Int(count))))
        return true
      }
    }

    private let readOutput: Bool
    private let lock = NSLock()
    private var pipes: [OutputPipe]
    private lazy var buffer = [UInt8](repeating: 0, count: 16 * 1_024)
    private var timer: (any DispatchSourceTimer)?
    private var idlePolls = 0
    private static let idleThreshold = 100

    init(
      stdout: FileHandle,
      stderr: FileHandle?,
      onStdout: @escaping ManagedStdioProcess.OutputHandler,
      onStderr: @escaping ManagedStdioProcess.OutputHandler,
      readOutput: Bool
    ) {
      self.readOutput = readOutput
      pipes = [OutputPipe(file: stdout, deliver: onStdout)]
      if let stderr { pipes.append(OutputPipe(file: stderr, deliver: onStderr)) }
      if readOutput {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        self.timer = timer
        timer.resume()
      }
    }

    deinit { timer?.cancel() }

    func prepareForInput() {
      // A consumer can answer from inside an output callback. A busy reader
      // already resumes active polling and must never block that write.
      guard lock.try() else { return }
      defer { lock.unlock() }
      guard let timer else { return }
      resumeActivePolling(timer)
    }

    private func resumeActivePolling(_ timer: any DispatchSourceTimer) {
      if idlePolls == Self.idleThreshold {
        timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
      }
      idlePolls = 0
    }

    func drain(timeout: Duration) {
      lock.withLock {
        guard readOutput else { return }
        stopPolling()
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline, readPipes() {}
      }
    }

    func close() -> Bool {
      lock.withLock {
        guard !pipes.isEmpty else { return false }
        stopPolling()
        for pipe in pipes { pipe.file.closeFile() }
        pipes.removeAll()
        return true
      }
    }

    private func poll() {
      lock.withLock {
        guard let timer else { return }
        // Visit both pipes on each pass and yield after a bounded number of
        // passes so a continuous writer cannot delay shutdown indefinitely.
        if readPipes() {
          resumeActivePolling(timer)
          for _ in 1..<16 {
            if !readPipes() { break }
          }
        } else if idlePolls < Self.idleThreshold {
          idlePolls += 1
          if idlePolls == Self.idleThreshold {
            timer.schedule(
              deadline: .now() + .milliseconds(50), repeating: .milliseconds(50),
              leeway: .milliseconds(5))
          }
        }
        if pipes.allSatisfy(\.ended) { stopPolling() }
      }
    }

    private func readPipes() -> Bool {
      var delivered = false
      for index in pipes.indices {
        if pipes[index].readAvailable(into: &buffer) { delivered = true }
      }
      return delivered
    }

    private func stopPolling() {
      timer?.cancel()
      timer = nil
    }
  }
#endif
