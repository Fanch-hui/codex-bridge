import Foundation
import MCP
@preconcurrency import NIOCore
@preconcurrency import NIOHTTP1

package final class MCPHTTPHandler: ChannelInboundHandler, @unchecked Sendable {
  package typealias InboundIn = HTTPServerRequestPart
  package typealias OutboundOut = HTTPServerResponsePart

  private struct RequestState {
    let head: HTTPRequestHead
    let authentication: MCPClientAuthentication
    let sessionID: String?
    let isGeminiCloud: Bool
    let cloudGeneration: UInt64?
  }

  private enum InputState {
    case waiting
    case receiving(RequestState)
    case rejecting
    case responding
    case closing
  }

  private let configuration: MCPHTTPConfiguration
  private let clientAdmission: MCPClientAdmissionGate?
  private let routeBytes: [UInt8]
  private let handler: MCPAuthenticatedHTTPRequestHandler
  private let emissionObserver: MCPHTTPEmissionObserver?
  private let admission: MCPHTTPAdmission
  private let writability = MCPHTTPWritability()
  private var inputState = InputState.waiting
  private var requestBody: ByteBuffer?
  private var requestLease: MCPHTTPRequestLease?
  private var headerTimeout: Scheduled<Void>?
  private var bodyTimeout: Scheduled<Void>?
  private var responseTimeout: Scheduled<Void>?
  private var responseTask: Task<Void, Never>?
  private var activeResponseSessionID: String?
  private var connectionReleased = false
  private var hasSeenRequestHead = false

  package init(
    configuration: MCPHTTPConfiguration,
    authenticatedHandler: @escaping MCPAuthenticatedHTTPRequestHandler,
    clientAdmission: MCPClientAdmissionGate? = nil,
    emissionObserver: MCPHTTPEmissionObserver?,
    admission: MCPHTTPAdmission
  ) {
    self.configuration = configuration
    self.clientAdmission = clientAdmission
    routeBytes = configuration.routeBytes
    self.handler = authenticatedHandler
    self.emissionObserver = emissionObserver
    self.admission = admission
  }

  package convenience init(
    configuration: MCPHTTPConfiguration,
    handler: @escaping MCPHTTPRequestHandler,
    emissionObserver: MCPHTTPEmissionObserver?,
    admission: MCPHTTPAdmission
  ) {
    self.init(
      configuration: configuration,
      authenticatedHandler: { request in await handler(request.request) },
      emissionObserver: emissionObserver,
      admission: admission
    )
  }

  package func channelActive(context: ChannelHandlerContext) {
    scheduleHeaderTimeout(context: context)
    let isWritable = context.channel.isWritable
    writability.update(isWritable: isWritable, isOpen: true)
    context.fireChannelActive()
  }

  package func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    if case .closing = inputState { return }
    switch unwrapInboundIn(data) {
    case .head(let head):
      receiveHead(head, context: context)
    case .body(var body):
      receiveBody(&body, context: context)
    case .end:
      receiveEnd(context: context)
    }
  }

  package func channelWritabilityChanged(context: ChannelHandlerContext) {
    let isWritable = context.channel.isWritable
    let isOpen = context.channel.isActive
    writability.update(
      isWritable: isWritable,
      isOpen: isOpen
    )
    context.fireChannelWritabilityChanged()
  }

  package func channelInactive(context: ChannelHandlerContext) {
    cancelTimeouts()
    requestBody = nil
    responseTask?.cancel()
    if responseTask == nil { releaseRequest() }
    releaseConnection(context.channel)
    writability.update(isWritable: false, isOpen: false)
    context.fireChannelInactive()
  }

  package func errorCaught(context: ChannelHandlerContext, error: any Error) {
    cancelTimeouts()
    requestBody = nil
    responseTask?.cancel()
    if responseTask == nil { releaseRequest() }
    context.close(promise: nil)
  }

  private func receiveHead(_ head: HTTPRequestHead, context: ChannelHandlerContext) {
    var head = head
    hasSeenRequestHead = true
    guard case .waiting = inputState else {
      context.close(promise: nil)
      return
    }
    headerTimeout?.cancel()
    headerTimeout = nil

    guard head.uri.utf8.count <= configuration.maximumRequestTargetBytes else {
      reject(status: .uriTooLong, context: context)
      return
    }
    let isOAuth = head.method == .GET && isOAuthProtectedResourceRoute(head.uri)
    let isGeminiCloud = head.uri.hasPrefix(GeminiCloudHTTPRequest.pathPrefix)
    let cloudGeneration =
      isGeminiCloud ? configuration.geminiCloudAccessGate?.currentGeneration : nil
    let authentication: MCPClientAuthentication
    if !isOAuth {
      if isGeminiCloud {
        guard cloudGeneration != nil,
          let key = GeminiCloudHTTPRequest.accessKey(from: head),
          let authenticated = configuration.clientAuthenticator?.authenticateGeminiCloud(
            key, admission: clientAdmission)
        else {
          reject(status: .notFound, context: context)
          return
        }
        authentication = authenticated
        head = GeminiCloudHTTPRequest.localHead(
          from: head, port: context.channel.localAddress?.port ?? configuration.port)
      } else {
        guard isExactRoute(head.uri), let authenticatedClient = authenticate(head.headers) else {
          reject(status: .notFound, context: context)
          return
        }
        authentication = authenticatedClient
      }
      guard isAllowedMethod(head.method) else {
        reject(status: .methodNotAllowed, allow: "POST, GET, DELETE", context: context)
        return
      }
    } else {
      guard isAllowedOAuthAuthorityAndOrigin(head, channel: context.channel) else {
        reject(status: .forbidden, context: context)
        return
      }
      authentication = MCPClientAuthentication(clientID: .chatGPT, admissionToken: nil)
    }
    guard aggregateHeaderBytes(head.headers) <= configuration.maximumHeaderBytes else {
      reject(status: .requestHeaderFieldsTooLarge, context: context)
      return
    }
    guard let lease = admission.admitRequest() else {
      reject(status: .tooManyRequests, context: context)
      return
    }
    requestLease = lease

    guard let contentLength = validContentLength(head.headers) else {
      reject(status: .badRequest, context: context)
      return
    }
    guard contentLength <= configuration.maximumRequestBodyBytes else {
      reject(status: .payloadTooLarge, context: context)
      return
    }

    requestBody = context.channel.allocator.buffer(capacity: min(contentLength, 16 * 1_024))
    inputState = .receiving(
      RequestState(
        head: head,
        authentication: authentication,
        sessionID: head.headers.first(name: HTTPHeaderName.sessionID),
        isGeminiCloud: isGeminiCloud,
        cloudGeneration: cloudGeneration
      )
    )
    scheduleBodyTimeout(context: context)
  }

  private func receiveBody(_ body: inout ByteBuffer, context: ChannelHandlerContext) {
    guard case .receiving = inputState, let byteCount = requestBody?.readableBytes else { return }
    let (nextCount, overflowed) = byteCount.addingReportingOverflow(body.readableBytes)
    guard !overflowed, nextCount <= configuration.maximumRequestBodyBytes else {
      reject(status: .payloadTooLarge, context: context)
      return
    }
    // Mutate the sole buffer in place. Copying it out of the request state before
    // each write would retain its previous storage and copy the accumulated prefix.
    requestBody?.writeBuffer(&body)
  }

  private func receiveEnd(context: ChannelHandlerContext) {
    switch inputState {
    case .receiving(let request):
      bodyTimeout?.cancel()
      bodyTimeout = nil
      inputState = .responding
      _ = context.channel.setOption(ChannelOptions.autoRead, value: false)
      let channel = context.channel
      let eventLoop = context.eventLoop
      activeResponseSessionID = request.sessionID
      let lease = requestLease
      requestLease = nil
      guard let lease else {
        reject(status: .badRequest, context: context)
        return
      }
      if request.head.method == .GET && isOAuthProtectedResourceRoute(request.head.uri) {
        requestBody = nil
        serveOAuthProtectedResource(channel: channel, context: context, lease: lease)
        return
      }
      let body: Data? = requestBody.flatMap { buffer in
        buffer.readableBytes == 0 ? nil : buffer.withUnsafeReadableBytes { Data($0) }
      }
      requestBody = nil
      scheduleResponseTimeout(channel: channel, eventLoop: eventLoop, request: request, body: body)
      nonisolated(unsafe) let sendableContext = context
      responseTask = Task {
        await handle(
          request,
          body: body,
          channel: channel,
          eventLoop: eventLoop,
          context: sendableContext,
          lease: lease
        )
      }
    case .rejecting, .closing:
      break
    case .waiting, .responding:
      reject(status: .badRequest, context: context)
    }
  }

  private func handle(
    _ state: RequestState,
    body: Data?,
    channel: any Channel,
    eventLoop: any EventLoop,
    context: ChannelHandlerContext,
    lease: MCPHTTPRequestLease
  ) async {
    defer { lease.release() }
    let request = makeRequest(state, body: body)
    let response: MCP.HTTPResponse
    if state.isGeminiCloud && configuration.geminiCloudAccessGate?.isEnabled != true {
      response = .error(statusCode: 503, .internalError("MCP client unavailable"))
    } else {
      response = await handler(request)
    }
    let sessionID = state.sessionID ?? responseSessionID(response)
    try? await eventLoop.submit {
      self.activeResponseSessionID = sessionID
      if response.isStream {
        self.responseTimeout?.cancel()
        self.responseTimeout = nil
      }
    }.get()
    do {
      try Task.checkCancellation()
      try await write(
        response,
        sessionID: sessionID,
        version: state.head.version,
        keepAlive: state.head.isKeepAlive,
        channel: channel
      )
      try await finishResponse(
        keepAlive: state.head.isKeepAlive,
        context: context,
        channel: channel,
        lease: lease
      )
    } catch {
      let disconnected = Task.isCancelled || !channel.isActive
      if state.head.method == .POST || !disconnected {
        await notifyEmission(sessionID: sessionID, byteCount: 0, kind: .sessionTerminated)
      }
      guard !disconnected else { return }
      try? await channel.close().get()
    }
  }

  private func write(
    _ response: MCP.HTTPResponse,
    sessionID: String?,
    version: HTTPVersion,
    keepAlive: Bool,
    channel: any Channel
  ) async throws {
    switch response {
    case .stream(let stream, let headers):
      try await writeHead(
        statusCode: response.statusCode,
        headers: headers,
        bodyLength: nil,
        version: version,
        keepAlive: keepAlive,
        flush: true,
        channel: channel
      )
      do {
        for try await event in stream {
          guard event.count <= configuration.maximumResponseChunkBytes else {
            throw MCPHTTPWriteError.responseChunkTooLarge
          }
          try Task.checkCancellation()
          try await writability.waitUntilWritable()
          try await writeBody(event, flush: true, channel: channel)
          await notifyEmission(
            sessionID: sessionID,
            byteCount: event.count,
            kind: .streamEvent
          )
        }
      } catch {
        throw error
      }

    default:
      let body = response.bodyData
      guard (body?.count ?? 0) <= configuration.maximumResponseChunkBytes else {
        throw MCPHTTPWriteError.responseChunkTooLarge
      }
      try await writeHead(
        statusCode: response.statusCode,
        headers: response.headers,
        bodyLength: body?.count ?? 0,
        version: version,
        keepAlive: keepAlive,
        flush: true,
        channel: channel
      )
      if let body, !body.isEmpty {
        try await writeBody(body, flush: true, channel: channel)
      }
      await notifyEmission(
        sessionID: sessionID,
        byteCount: body?.count ?? 0,
        kind: .responseBody
      )
    }
  }

  private func writeHead(
    statusCode: Int,
    headers: [String: String],
    bodyLength: Int?,
    version: HTTPVersion,
    keepAlive: Bool,
    flush: Bool,
    channel: any Channel
  ) async throws {
    var head = HTTPResponseHead(
      version: version,
      status: HTTPResponseStatus(statusCode: statusCode)
    )
    for (name, value) in headers {
      head.headers.add(name: name, value: value)
    }
    if let bodyLength {
      head.headers.replaceOrAdd(name: "Content-Length", value: String(bodyLength))
    }
    if !keepAlive {
      head.headers.replaceOrAdd(name: "Connection", value: "close")
    }
    let part = HTTPServerResponsePart.head(head)
    if flush {
      try await channel.writeAndFlush(part).get()
    } else {
      try await channel.write(part).get()
    }
  }

  private func writeBody(
    _ data: Data,
    flush: Bool,
    channel: any Channel
  ) async throws {
    var buffer = channel.allocator.buffer(capacity: data.count)
    buffer.writeBytes(data)
    let part = HTTPServerResponsePart.body(.byteBuffer(buffer))
    if flush {
      try await channel.writeAndFlush(part).get()
    } else {
      try await channel.write(part).get()
    }
  }

  private func finishResponse(
    keepAlive: Bool,
    context: ChannelHandlerContext,
    channel: any Channel,
    lease: MCPHTTPRequestLease
  ) async throws {
    try Task.checkCancellation()
    nonisolated(unsafe) let sendableContext = context
    try await channel.eventLoop.flatSubmit { () -> EventLoopFuture<Void> in
      guard channel.isActive, case .responding = self.inputState else {
        return channel.eventLoop.makeFailedFuture(MCPHTTPWriteError.channelClosed)
      }
      self.responseTimeout?.cancel()
      self.responseTimeout = nil
      self.activeResponseSessionID = nil
      self.responseTask = nil
      self.inputState = keepAlive ? .waiting : .closing
      // The completed body has flushed. NIO may synchronously deliver buffered
      // pipelined requests while writing .end, so clear the old state and lease first.
      lease.release()
      let end = channel.writeAndFlush(HTTPServerResponsePart.end(nil))
      if keepAlive, case .waiting = self.inputState {
        self.scheduleHeaderTimeout(context: sendableContext)
      }
      switch self.inputState {
      case .waiting, .receiving:
        _ = channel.setOption(ChannelOptions.autoRead, value: true)
        sendableContext.read()
      case .responding, .rejecting, .closing:
        break
      }
      return end
    }.get()
    if !keepAlive { try? await channel.close().get() }
  }

  private func makeRequest(_ state: RequestState, body: Data?) -> AuthenticatedMCPRequest {
    var headers: [String: String] = [:]
    for (name, value) in state.head.headers {
      guard name.lowercased() != MCPHTTPConfiguration.tunnelAuthenticationHeader.lowercased(),
        !MCPTrustedContextHeaders.names.contains(name.lowercased())
      else { continue }
      if let existing = headers[name] {
        headers[name] = "\(existing), \(value)"
      } else {
        headers[name] = value
      }
    }
    if let token = state.authentication.admissionToken {
      headers[MCPTrustedContextHeaders.generation] = String(token.generation)
      headers[MCPTrustedContextHeaders.route] =
        state.isGeminiCloud
        ? "cloud"
        : state.authentication.clientID == .chatGPT ? "shared" : "local"
      if let generation = state.cloudGeneration {
        headers[MCPTrustedContextHeaders.cloudGeneration] = String(generation)
      }
    }
    return AuthenticatedMCPRequest(
      request: MCP.HTTPRequest(
        method: state.head.method.rawValue,
        headers: headers,
        body: body,
        path: state.head.uri
      ),
      clientID: state.authentication.clientID,
      admissionToken: state.authentication.admissionToken
    )
  }

  private func reject(
    status: HTTPResponseStatus,
    allow: String? = nil,
    context: ChannelHandlerContext
  ) {
    cancelTimeouts()
    inputState = .rejecting
    requestBody = nil
    releaseRequest()
    guard hasSeenRequestHead else {
      context.close(promise: nil)
      return
    }
    var head = HTTPResponseHead(version: .http1_1, status: status)
    head.headers.add(name: "Content-Length", value: "0")
    head.headers.add(name: "Connection", value: "close")
    if let allow {
      head.headers.add(name: "Allow", value: allow)
    }
    let channel = context.channel
    context.write(wrapOutboundOut(.head(head)), promise: nil)
    context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in
      channel.close(promise: nil)
    }
  }

  private func isOAuthProtectedResourceRoute(_ uri: String) -> Bool {
    uri == "/.well-known/oauth-protected-resource/mcp"
      || uri == "/.well-known/oauth-protected-resource"
  }

  private func isAllowedOAuthAuthorityAndOrigin(
    _ head: HTTPRequestHead,
    channel: any Channel
  ) -> Bool {
    let port = channel.localAddress?.port ?? configuration.port
    let authorities = ["127.0.0.1:\(port)", "localhost:\(port)", "[::1]:\(port)"]
    if let host = head.headers.first(name: "Host"), !authorities.contains(host) {
      return false
    }
    guard let origin = head.headers.first(name: "Origin") else { return true }
    return [
      "http://127.0.0.1:\(port)",
      "http://localhost:\(port)",
      "http://[::1]:\(port)",
      "https://chatgpt.com",
      "https://chat.openai.com",
      "https://platform.openai.com",
    ].contains(origin)
  }

  private func serveOAuthProtectedResource(
    channel: any Channel,
    context: ChannelHandlerContext,
    lease: MCPHTTPRequestLease
  ) {
    defer { lease.release() }
    cancelTimeouts()
    let port = channel.localAddress?.port ?? configuration.port
    let body = """
      {"resource":"http://127.0.0.1:\(port)/mcp","authorization_servers":[],"scopes_supported":["read","write"]}
      """
    let bodyData = Data(body.utf8)
    var head = HTTPResponseHead(version: .http1_1, status: .ok)
    head.headers.add(name: "Content-Type", value: "application/json")
    head.headers.add(name: "Content-Length", value: "\(bodyData.count)")
    head.headers.add(name: "Connection", value: "close")
    var buffer = channel.allocator.buffer(capacity: bodyData.count)
    buffer.writeBytes(bodyData)
    context.write(wrapOutboundOut(.head(head)), promise: nil)
    context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
    context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in
      channel.close(promise: nil)
    }
  }

  private func isExactRoute(_ target: String) -> Bool {
    let candidate: [UInt8]
    if configuration.usesHeaderAuthentication {
      let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
      let cleanPath = path.split(separator: "#", maxSplits: 1).first.map(String.init) ?? path
      candidate = Array(cleanPath.utf8)
    } else {
      candidate = Array(target.utf8)
      guard !candidate.contains(63), !candidate.contains(35) else {
        return false
      }
    }
    guard !candidate.contains(37) else {
      return false
    }
    return constantTimeEqual(candidate, routeBytes)
  }

  private func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
    var difference = lhs.count ^ rhs.count
    for index in 0..<max(lhs.count, rhs.count) {
      let left = index < lhs.count ? lhs[index] : 0
      let right = index < rhs.count ? rhs[index] : 0
      difference |= Int(left ^ right)
    }
    return difference == 0
  }

  private func authenticate(_ headers: HTTPHeaders) -> MCPClientAuthentication? {
    guard let authenticator = configuration.clientAuthenticator else {
      let token = clientAdmission?.token(for: .chatGPT)
      guard clientAdmission == nil || token != nil else { return nil }
      return MCPClientAuthentication(clientID: .chatGPT, admissionToken: token)
    }
    let values = headers[canonicalForm: MCPHTTPConfiguration.tunnelAuthenticationHeader]
    return authenticator.authenticate(values.map(String.init), admission: clientAdmission)
  }

  private func isAllowedMethod(_ method: HTTPMethod) -> Bool {
    method == .POST || method == .GET || method == .DELETE
  }

  private func aggregateHeaderBytes(_ headers: HTTPHeaders) -> Int {
    headers.reduce(into: 0) { count, header in
      let (nameCount, nameOverflow) = count.addingReportingOverflow(header.name.utf8.count)
      let (total, valueOverflow) = nameCount.addingReportingOverflow(header.value.utf8.count)
      count = nameOverflow || valueOverflow ? Int.max : total
    }
  }

  private func validContentLength(_ headers: HTTPHeaders) -> Int? {
    let values = headers[canonicalForm: "content-length"]
    guard values.count <= 1 else { return nil }
    guard let raw = values.first else { return 0 }
    guard let value = Int(raw), value >= 0 else { return nil }
    return value
  }

  private func scheduleHeaderTimeout(context: ChannelHandlerContext) {
    headerTimeout?.cancel()
    let delay = TimeAmount(configuration.headerDeadline)
    nonisolated(unsafe) let sendableContext = context
    headerTimeout = context.eventLoop.scheduleTask(in: delay) { [weak self] in
      guard let self, case .waiting = self.inputState else { return }
      self.cancelTimeouts()
      self.releaseRequest()
      sendableContext.close(promise: nil)
    }
  }

  private func scheduleBodyTimeout(context: ChannelHandlerContext) {
    bodyTimeout?.cancel()
    let delay = TimeAmount(configuration.bodyDeadline)
    nonisolated(unsafe) let sendableContext = context
    bodyTimeout = context.eventLoop.scheduleTask(in: delay) { [weak self] in
      guard let self, case .receiving = self.inputState else { return }
      self.reject(status: .requestTimeout, context: sendableContext)
    }
  }

  private func scheduleResponseTimeout(
    channel: any Channel,
    eventLoop: any EventLoop,
    request: RequestState,
    body: Data?
  ) {
    responseTimeout?.cancel()
    let duration: Duration
    if request.head.method == .POST, let body {
      duration = MCPHTTPResponseDeadline.duration(
        body: body, defaultDuration: configuration.responseDeadline)
    } else {
      duration = configuration.responseDeadline
    }
    let delay = TimeAmount(duration)
    responseTimeout = eventLoop.scheduleTask(in: delay) { [weak self] in
      guard let self, case .responding = self.inputState else { return }
      let sessionID = self.activeResponseSessionID
      self.responseTask?.cancel()
      Task {
        await self.notifyEmission(
          sessionID: sessionID,
          byteCount: 0,
          kind: .sessionTerminated
        )
        try? await channel.close().get()
      }
    }
  }

  private func cancelTimeouts() {
    headerTimeout?.cancel()
    bodyTimeout?.cancel()
    responseTimeout?.cancel()
    headerTimeout = nil
    bodyTimeout = nil
    responseTimeout = nil
  }

  private func releaseRequest() {
    let lease = requestLease
    requestLease = nil
    lease?.release()
  }

  private func releaseConnection(_ channel: any Channel) {
    guard !connectionReleased else { return }
    connectionReleased = true
    admission.unregister(channel)
  }

  private func notifyEmission(
    sessionID: String?,
    byteCount: Int,
    kind: MCPHTTPEmission.Kind
  ) async {
    guard let emissionObserver else { return }
    let emission = MCPHTTPEmission(sessionID: sessionID, byteCount: byteCount, kind: kind)
    await emissionObserver(emission)
  }

  private func responseSessionID(_ response: MCP.HTTPResponse) -> String? {
    response.headers.first { name, _ in
      name.caseInsensitiveCompare(HTTPHeaderName.sessionID) == .orderedSame
    }?.value
  }
}

extension MCP.HTTPResponse {
  fileprivate var isStream: Bool {
    if case .stream = self { return true }
    return false
  }
}
