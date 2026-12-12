import BridgeAgentCore
import BridgeDomain
import Foundation

actor PiRPCExecution {
  nonisolated let events: AsyncThrowingStream<AgentEventEnvelope, any Error>
  private let eventDelivery: AgentEventStreamDelivery<AgentEventEnvelope>
  let client: PiRPCClient
  let request: AgentExecutionRequest
  var initialImages: [PiJSONValue]
  let binding: AgentBinding
  let nonce: String
  let usageEnabled: Bool
  let selectedSkillStage: PiSelectedSkillStage?
  let writeGate: PiToolWriteGateCoordinator?
  let continuation: AsyncThrowingStream<AgentEventEnvelope, any Error>.Continuation
  let initialSequence: Int64
  var normalizer = PiEventNormalizer()
  var consumedSequence: Int64
  var sequence: Int64 = 0
  var phase = Phase.active
  var inFlightInputs = 0
  var pendingInputs: [String] = []
  var pendingInputBytes = 0
  var initialInputSeen = false
  var settledObserved = false
  var settledAborted = false
  var settlementGeneration: Int64 = 0
  var approvals: [String: PiExtensionApproval] = [:]
  var userInputs: [String: PiExtensionUserInput] = [:]
  var reader: Task<Void, Never>?
  var settlement: Task<Void, Never>?
  var watchdog: Task<Void, Never>?
  var usageRefresh: Task<Void, Never>?
  var lastUsage: AgentUsageStatistics?
  var lastActivity = ContinuousClock.now

  enum Phase { case active, stopping, closing, closed }

  init(
    client: PiRPCClient, request: AgentExecutionRequest, binding: AgentBinding,
    nonce: String, initialSequence: Int64, usageEnabled: Bool,
    initialImages: [PiJSONValue] = [], selectedSkillStage: PiSelectedSkillStage? = nil
  ) {
    self.client = client
    self.request = request
    self.initialImages = initialImages
    self.binding = binding
    self.nonce = nonce
    self.usageEnabled = usageEnabled
    self.selectedSkillStage = selectedSkillStage
    writeGate = request.toolWriteGate.map { PiToolWriteGateCoordinator(gate: $0, client: client) }
    self.initialSequence = initialSequence
    consumedSequence = initialSequence
    let stream = AsyncThrowingStream.makeStream(
      of: AgentEventEnvelope.self,
      throwing: (any Error).self, bufferingPolicy: .bufferingOldest(256))
    events = stream.stream
    continuation = stream.continuation
    eventDelivery = AgentEventStreamDelivery(stream.continuation)
  }

  func start() {
    guard reader == nil else { return }
    let source = client.events
    reader = Task { [weak self] in
      do {
        for try await event in source {
          guard let self else { return }
          await self.consume(event)
        }
        await self?.streamEnded()
      } catch { await self?.fail(error) }
    }
    Task { [weak self] in
      guard let self else { return }
      await self.sendInitialPrompt()
    }
    watchdog = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
        await self?.checkActivity()
      }
    }
  }

  private func sendInitialPrompt() async {
    do {
      try await sendInput(
        request.executionPrompt, command: "prompt", initial: true, images: initialImages)
      initialImages.removeAll(keepingCapacity: false)
    } catch {
      await fail(error)
    }
  }

  private func consume(_ event: PiRPCEvent) async {
    guard phase == .active || phase == .stopping else { return }
    guard event.sequence >= initialSequence else { return }
    consumedSequence = event.sequence + 1
    lastActivity = .now
    do {
      switch event.value["type"]?.stringValue {
      case "agent_start":
        settledObserved = false
        settledAborted = false
      case "agent_settled":
        guard settlementGeneration < Int64.max else { throw PiRPCError.invalidRecord }
        settlementGeneration += 1
        settledObserved = true
        settledAborted = event.value["aborted"]?.boolValue == true
        scheduleSettlement()
      case "extension_ui_request":
        try await handleUI(event.value)
        if let entries = try PiExtensionPlanBridge.plan(
          event.value, nonce: nonce, taskID: request.taskID
        ) {
          try await emit(.plan(entries))
        }
      case "message_start": try await observeUserInput(event.value)
      case "tool_execution_end":
        if let callID = event.value["toolCallId"]?.stringValue {
          await writeGate?.toolEnded(callID)
        }
      default: break
      }
      for normalized in try normalizer.normalize(event.value) { try await emit(normalized) }
      if isAssistantMessageEnd(event.value) { scheduleUsageRefresh() }
    } catch { await fail(error) }
  }

  private func isAssistantMessageEnd(_ value: PiJSONValue) -> Bool {
    value["type"]?.stringValue == "message_end"
      && value["message"]?["role"]?.stringValue == "assistant"
  }

  private func scheduleUsageRefresh() {
    guard usageEnabled, phase == .active, usageRefresh == nil else { return }
    usageRefresh = Task { [weak self] in await self?.refreshUsage() }
  }

  func refreshUsage() async {
    defer { usageRefresh = nil }
    do {
      let response = try await client.request("get_session_stats", timeout: .seconds(10))
      guard phase == .active, let statistics = try PiUsageNormalizer.normalize(response.data),
        statistics != lastUsage
      else { return }
      try await emit(.usageStatistics(statistics))
      lastUsage = statistics
    } catch {
      // Usage is optional telemetry; the execution stream remains authoritative.
    }
  }

  private func observeUserInput(_ event: PiJSONValue) async throws {
    guard let message = event["message"], message["role"]?.stringValue == "user" else { return }
    let text =
      message["content"]?.stringValue
      ?? message["content"]?.arrayValue?.compactMap { $0["text"]?.stringValue }.joined(
        separator: "\n")
    guard let text else { return }
    if !initialInputSeen && text == request.executionPrompt {
      initialInputSeen = true
      return
    }
    guard let expected = pendingInputs.first, expected == text else { return }
    pendingInputs.removeFirst()
    pendingInputBytes -= expected.utf8.count
    try await emit(.steerDispatched(text))
  }

  private func handleUI(_ value: PiJSONValue) async throws {
    if let gateRequest = try PiToolWriteGateRequest.parse(
      value, nonce: nonce, taskID: request.taskID)
    {
      try await admitWriteGate(gateRequest)
      return
    }
    if let approval = try PiExtensionUIBridge.approval(
      value, nonce: nonce, taskID: request.taskID, binding: binding)
    {
      if phase == .stopping {
        try await client.answerUI(id: approval.wireID, fields: ["cancelled": .bool(true)])
        return
      }
      guard phase == .active, approvals.count < 32,
        !approvals.values.contains(where: { $0.wireID == approval.wireID })
      else {
        throw PiRPCError.invalidRecord
      }
      approvals[approval.request.approvalID] = approval
      try await emit(.approvalRequested(approval.request))
      return
    }
    if let input = try PiExtensionUserInputBridge.request(
      value, taskID: request.taskID, binding: binding
    ) {
      guard phase == .active else {
        try await client.answerUI(id: input.wireID, fields: ["cancelled": .bool(true)])
        return
      }
      guard userInputs.count < 32,
        userInputs[input.request.inputID] == nil
      else { throw PiRPCError.invalidRecord }
      userInputs[input.request.inputID] = input
      try await emit(.userInputRequested(input.request))
    }
  }

  func scheduleSettlement() {
    guard phase == .active, settledObserved, inFlightInputs == 0, settlement == nil else { return }
    settlement = Task { [weak self] in await self?.settle() }
  }

  private func settle() async {
    let generation = settlementGeneration
    // A stats request for the final message may finish while get_state is in flight.
    let pendingUsage = usageRefresh
    defer {
      settlement = nil
      if settlementGeneration != generation { scheduleSettlement() }
    }
    do {
      let state = try await client.request("get_state")
      try await waitForEvents(state.eventSequenceBarrier)
      guard phase == .active, inFlightInputs == 0, settledObserved,
        generation == settlementGeneration
      else { return }
      if let refresh = usageRefresh ?? pendingUsage {
        await refresh.value
      } else if usageEnabled {
        await refreshUsage()
      }
      guard phase == .active, inFlightInputs == 0, settledObserved,
        generation == settlementGeneration
      else { return }
      guard state.data?["isStreaming"]?.boolValue == false,
        state.data?["isCompacting"]?.boolValue == false,
        state.data?["pendingMessageCount"]?.integerValue == 0
      else { return }
      guard normalizer.activeToolCount == 0, approvals.isEmpty, userInputs.isEmpty,
        pendingInputs.isEmpty
      else {
        throw PiRPCError.invalidArgument("pi_unsettled_resources")
      }
      if settledAborted {
        await finish(.interrupted)
        return
      }
      guard normalizer.stopReason == "stop", normalizer.failure == nil,
        !normalizer.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        throw PiRPCError.invalidArgument("pi_incomplete_response")
      }
      await finish(.completed(summary: normalizer.summary, stopReason: "agent_settled"))
    } catch { await fail(error) }
  }

  func waitForEvents(_ barrier: Int64) async throws {
    while consumedSequence < barrier {
      guard phase == .active || phase == .stopping else {
        throw PiRPCError.closed
      }
      try await Task.sleep(for: .milliseconds(2))
    }
  }

  func emit(_ event: AgentEvent) async throws {
    guard sequence < Int64.max else { throw PiRPCError.invalidRecord }
    let value = try AgentEventEnvelope(
      taskID: request.taskID, providerID: .pi,
      providerSessionID: binding.providerSessionID, providerRunID: binding.providerRunID,
      providerSequence: sequence, event: event)
    sequence += 1
    guard await eventDelivery.enqueue(value) else { throw PiRPCError.closed }
  }

  func fail(_ error: any Error) async {
    guard phase == .active || phase == .stopping else { return }
    await finish(
      .failed(code: "pi_execution_failed", summary: PiRPCProvider.failureDescription(error)))
  }

  private func streamEnded() async {
    guard phase == .active || phase == .stopping else { return }
    await fail(PiRPCError.closed)
  }

  private func checkActivity() async {
    guard !(await eventDelivery.hasPendingDelivery) else { return }
    guard phase == .active, approvals.isEmpty, userInputs.isEmpty,
      ContinuousClock.now - lastActivity > .seconds(10 * 60)
    else { return }
    // Waiting for another Agent's write is not task inactivity.
    if let writeGate, await writeGate.isWaiting { return }
    await fail(PiRPCError.timedOut)
  }

  func finish(_ event: AgentEvent?) async {
    guard phase != .closed && phase != .closing else { return }
    phase = .closing
    watchdog?.cancel()
    usageRefresh?.cancel()
    usageRefresh = nil
    let inputs = Array(userInputs.values)
    userInputs.removeAll()
    for input in inputs {
      try? await client.answerUI(id: input.wireID, fields: ["cancelled": .bool(true)])
    }
    await writeGate?.cancelPending()
    await client.shutdown()
    await writeGate?.releaseAll()
    selectedSkillStage?.cleanup()
    reader?.cancel()
    approvals.removeAll()
    pendingInputs.removeAll()
    pendingInputBytes = 0
    if let event {
      do { try await emit(event) } catch { continuation.finish(throwing: error) }
    }
    phase = .closed
    continuation.finish()
  }

  func shutdown() async {
    continuation.finish()
    await finish(nil)
  }
}
