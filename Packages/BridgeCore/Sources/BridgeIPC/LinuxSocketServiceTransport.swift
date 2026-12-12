#if os(Linux)
  import Foundation

  public final class LinuxSocketServiceTransport: IPCReadDeadlineTransport, @unchecked Sendable {
    private struct Pending {
      let channel: LinuxSocketChannel
      let completion: IPCResponseCompletion
    }

    private let path: String
    private let lock = NSLock()
    private var channel: LinuxSocketChannel?
    private var pendingFIFO: [Pending] = []
    private var pendingTagged: [UInt64: Pending] = [:]
    private var nextTag: UInt64 = 1
    private var multiplexingEnabled: Bool
    private var multiplexedConfirmed = false
    private var invalidated = false
    private var handler: (@Sendable (Data) -> Void)?

    public init(path: String = LinuxServiceEndpoint.socketPath, multiplexed: Bool = true) {
      self.path = path
      self.multiplexingEnabled = multiplexed
    }

    deinit { invalidate() }

    public var streamHandler: (@Sendable (Data) -> Void)? {
      get { lock.withLock { handler } }
      set { lock.withLock { handler = newValue } }
    }

    public func perform(_ data: Data) async throws -> Data {
      try await perform(data, readResponseTimeout: nil)
    }

    func perform(_ data: Data, readResponseTimeout: TimeInterval?) async throws -> Data {
      let useMultiplexed = lock.withLock { multiplexingEnabled }
      do {
        return try await performOnce(
          data, multiplexed: useMultiplexed, readResponseTimeout: readResponseTimeout)
      } catch BridgeServiceClientError.unavailable
        where useMultiplexed && lock.withLock({ !multiplexingEnabled && !multiplexedConfirmed })
        && ServiceMultiplexedFrame.allowsLegacyFallback(for: data)
      {
        return try await performOnce(
          data, multiplexed: false, readResponseTimeout: readResponseTimeout)
      }
    }

    private func performOnce(
      _ data: Data, multiplexed: Bool, readResponseTimeout: TimeInterval?
    ) async throws -> Data {
      try await withCheckedThrowingContinuation { continuation in
        let active: LinuxSocketChannel
        do {
          active = try connection()
        } catch {
          continuation.resume(throwing: BridgeServiceClientError.unavailable)
          return
        }
        let completion = IPCResponseCompletion(continuation)
        var registered = false
        let allocatedTag: UInt64
        if multiplexed {
          allocatedTag = lock.withLock {
            let tag = nextTag
            nextTag &+= 1
            if nextTag == 0 { nextTag = 1 }
            return tag
          }
        } else {
          allocatedTag = 0
        }
        let kind =
          multiplexed ? ServiceFrameKind.multiplexedRequest : ServiceFrameKind.legacyRequest
        do {
          try active.writeFrame(kind: kind, payload: data, tag: multiplexed ? allocatedTag : nil) {
            try lock.withLock {
              guard !invalidated, channel === active else { throw LinuxSocketError.closed }
              let entry = Pending(channel: active, completion: completion)
              if multiplexed {
                pendingTagged[allocatedTag] = entry
              } else {
                pendingFIFO.append(entry)
              }
              registered = true
            }
          }
          if let readResponseTimeout {
            completion.scheduleTimeout(
              after: readResponseTimeout, throwing: ServiceResponseTimeout()
            ) {
              [weak self] in
              // FIFO replies must still consume their original position when they arrive late.
              guard multiplexed, let self else { return }
              _ = self.lock.withLock { self.pendingTagged.removeValue(forKey: allocatedTag) }
            }
          }
        } catch {
          if registered {
            retire(active)
          } else {
            completion.resume(throwing: BridgeServiceClientError.unavailable)
          }
        }
      }
    }

    public func invalidate() {
      let active = lock.withLock {
        invalidated = true
        return channel
      }
      if let active { retire(active) }
    }

    private func connection() throws -> LinuxSocketChannel {
      try lock.withLock {
        guard !invalidated else { throw LinuxSocketError.closed }
        if let channel { return channel }
        let opened = try LinuxSocketChannel.connect(path: path)
        guard
          LinuxSocketIdentity.accepts(
            descriptor: opened.descriptor, executableNames: ["codex-bridge-service"]
          )
        else {
          opened.close()
          throw LinuxSocketError.invalidIdentity
        }
        channel = opened
        let reader = Thread { [weak self, opened] in
          // Hold the transport while routing a frame, not while waiting for traffic.
          while let frame = try? opened.readFrame() {
            guard self?.deliver(frame, from: opened) == true else { break }
          }
          if let self {
            self.retire(opened)
          } else {
            opened.close()
          }
        }
        reader.name = "codex-bridge.socket-client"
        reader.start()
        return opened
      }
    }

    private func deliver(
      _ frame: (kind: UInt8, payload: Data), from active: LinuxSocketChannel
    ) -> Bool {
      switch frame.kind {
      case ServiceFrameKind.legacyResponse:
        let response = lock.withLock { () -> Pending? in
          guard let index = pendingFIFO.firstIndex(where: { $0.channel === active }) else {
            return nil
          }
          return pendingFIFO.remove(at: index)
        }
        response?.completion.resume(returning: frame.payload)
      case ServiceFrameKind.multiplexedResponse:
        guard let (tag, body) = ServiceMultiplexedFrame.decode(frame.payload) else { return false }
        let response = lock.withLock { () -> Pending? in
          guard channel === active else { return nil }
          multiplexedConfirmed = true
          guard let entry = pendingTagged[tag], entry.channel === active else { return nil }
          return pendingTagged.removeValue(forKey: tag)
        }
        response?.completion.resume(returning: body)
      case ServiceFrameKind.streamPush:
        let callback = lock.withLock { channel === active ? handler : nil }
        callback?(frame.payload)
      default:
        return false
      }
      return true
    }

    private func retire(_ active: LinuxSocketChannel) {
      let failed = lock.withLock { () -> [Pending] in
        if channel === active { channel = nil }
        let failedFIFO = pendingFIFO.filter { $0.channel === active }
        pendingFIFO.removeAll { $0.channel === active }
        var failedTagged: [Pending] = []
        for (tag, entry) in pendingTagged where entry.channel === active {
          failedTagged.append(entry)
          pendingTagged.removeValue(forKey: tag)
        }
        if multiplexingEnabled && !multiplexedConfirmed && !active.receivedAnyFrame
          && !failedTagged.isEmpty
        {
          multiplexingEnabled = false
        }
        return failedFIFO + failedTagged
      }
      active.close()
      for response in failed {
        response.completion.resume(throwing: BridgeServiceClientError.unavailable)
      }
    }
  }
#endif
