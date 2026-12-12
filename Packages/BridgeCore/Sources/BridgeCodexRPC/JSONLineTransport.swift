@preconcurrency import Foundation

#if os(Windows)
  import WinSDK
#endif

private final class SendableFileHandle: @unchecked Sendable {
  let value: FileHandle

  init(_ value: FileHandle) {
    self.value = value
  }
}

private final class TransportChunkGate: @unchecked Sendable {
  private let condition = NSCondition()
  private var availableSlots: Int
  private var isClosed = false

  init(capacity: Int) {
    availableSlots = capacity
  }

  func acquire() -> Bool {
    condition.lock()
    defer { condition.unlock() }
    while availableSlots == 0, !isClosed {
      condition.wait()
    }
    guard !isClosed else { return false }
    availableSlots -= 1
    return true
  }

  func release() {
    condition.lock()
    availableSlots += 1
    condition.signal()
    condition.unlock()
  }

  func close() {
    condition.lock()
    isClosed = true
    condition.broadcast()
    condition.unlock()
  }
}

#if os(Windows)
  private func startWindowsPipeReader(
    output: SendableFileHandle,
    continuation: AsyncStream<Data>.Continuation,
    gate: TransportChunkGate
  ) {
    Thread.detachNewThread {
      defer { continuation.finish() }
      let handle = output.value._handle
      guard handle != INVALID_HANDLE_VALUE else { return }
      var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
      while true {
        var count: DWORD = 0
        let succeeded = buffer.withUnsafeMutableBytes { bytes in
          ReadFile(handle, bytes.baseAddress, DWORD(bytes.count), &count, nil)
        }
        guard succeeded, count > 0, gate.acquire() else { return }
        let data = Data(buffer.prefix(Int(count)))
        if case .terminated = continuation.yield(data) {
          gate.release()
          gate.close()
          return
        }
      }
    }
  }
#endif

public actor JSONLineTransport {
  private static let maximumBufferedChunks = 16

  private let input: SendableFileHandle
  private let output: SendableFileHandle
  private let dispatcher: RPCDispatcher
  private let maximumLineBytes: Int
  private var readerTask: Task<Void, Never>?
  private var readContinuation: AsyncStream<Data>.Continuation?
  private var readGate: TransportChunkGate?
  private var started = false

  init(
    input: FileHandle,
    output: FileHandle,
    dispatcher: RPCDispatcher,
    maximumLineBytes: Int
  ) {
    self.input = SendableFileHandle(input)
    self.output = SendableFileHandle(output)
    self.dispatcher = dispatcher
    self.maximumLineBytes = maximumLineBytes
  }

  func start(onProtocolFailure: @escaping @Sendable () -> Void) throws {
    guard !started else { throw CodexRPCError.alreadyStarted }
    started = true

    let output = output
    let dispatcher = dispatcher
    let maximumLineBytes = maximumLineBytes
    let chunkGate = TransportChunkGate(capacity: Self.maximumBufferedChunks)
    readGate = chunkGate
    let pair = AsyncStream.makeStream(
      of: Data.self,
      bufferingPolicy: .unbounded
    )
    readContinuation = pair.continuation
    #if os(Windows)
      startWindowsPipeReader(output: output, continuation: pair.continuation, gate: chunkGate)
    #else
      output.value.readabilityHandler = { handle in
        let data = handle.availableData
        if data.isEmpty {
          pair.continuation.finish()
        } else {
          guard chunkGate.acquire() else { return }
          if case .terminated = pair.continuation.yield(data) {
            chunkGate.release()
            chunkGate.close()
          }
        }
      }
    #endif
    readerTask = Task.detached(priority: .userInitiated) {
      defer { chunkGate.close() }
      var parser = JSONLineParser(maximumLineBytes: maximumLineBytes)
      do {
        for await data in pair.stream {
          chunkGate.release()
          try Task.checkCancellation()
          for message in try parser.ingest(data) {
            try await dispatcher.receive(message)
          }
        }
        try Task.checkCancellation()
        for message in try parser.finish() {
          try await dispatcher.receive(message)
        }
      } catch is CancellationError {
        return
      } catch let error as CodexRPCError {
        await dispatcher.terminate(with: error)
        onProtocolFailure()
      } catch {
        await dispatcher.terminate(
          with: .malformedMessage(error.localizedDescription)
        )
        onProtocolFailure()
      }
    }
  }

  public func write(_ value: JSONValue) throws {
    guard started else { throw CodexRPCError.notStarted }
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .withoutEscapingSlashes
      var data = try encoder.encode(value)
      data.append(0x0A)
      try input.value.write(contentsOf: data)
    } catch let error as CodexRPCError {
      throw error
    } catch {
      throw CodexRPCError.transportWriteFailed(error.localizedDescription)
    }
  }

  func stop() {
    guard started else { return }
    started = false
    readGate?.close()
    readGate = nil
    output.value.readabilityHandler = nil
    readContinuation?.finish()
    readContinuation = nil
    readerTask?.cancel()
    readerTask = nil
    try? input.value.close()
    try? output.value.close()
  }
}
