import BridgeIPC
import BridgeSecurity
import Foundation

public protocol MessageCenterSecretStorage: Sendable {
  func store(_ secret: Data, for reference: SecretReference) async throws
  func load(_ reference: SecretReference) async throws -> Data
  func remove(_ reference: SecretReference) async throws
}

public struct DirectMessageCenterSecretStorage: MessageCenterSecretStorage {
  private let store: any SecretStore

  public init(_ store: any SecretStore = SecretStoreFactory.defaultStore()) {
    self.store = store
  }

  public func store(_ secret: Data, for reference: SecretReference) async throws {
    try store.store(secret, for: reference)
  }

  public func load(_ reference: SecretReference) async throws -> Data {
    try store.load(reference)
  }

  public func remove(_ reference: SecretReference) async throws {
    try store.remove(reference)
  }
}

public struct ServiceIPCMessageCenterSecretStorage: MessageCenterSecretStorage {
  private let clientProvider: @Sendable () async -> (any BridgeServiceClientProtocol)?

  public init(clientProvider: @escaping @Sendable () async -> (any BridgeServiceClientProtocol)?) {
    self.clientProvider = clientProvider
  }

  public func store(_ secret: Data, for reference: SecretReference) async throws {
    guard let value = String(data: secret, encoding: .utf8), !value.isEmpty else {
      throw SecretStoreError.invalidSecret
    }
    guard let client = await clientProvider() else { throw SecretStoreError.accessDenied }
    _ = try await client.messageCenterSecret(
      IPCMessageCenterSecretRequest(action: "store", reference: reference.rawValue, value: value))
  }

  public func load(_ reference: SecretReference) async throws -> Data {
    guard let client = await clientProvider() else { throw SecretStoreError.accessDenied }
    let response = try await client.messageCenterSecret(
      IPCMessageCenterSecretRequest(action: "load", reference: reference.rawValue))
    guard let value = response.value, !value.isEmpty else { throw SecretStoreError.notFound }
    return Data(value.utf8)
  }

  public func remove(_ reference: SecretReference) async throws {
    guard let client = await clientProvider() else { throw SecretStoreError.accessDenied }
    _ = try await client.messageCenterSecret(
      IPCMessageCenterSecretRequest(action: "remove", reference: reference.rawValue))
  }
}

@MainActor
public final class MessageCenterController {
  public private(set) var state = MessageCenterState() {
    didSet { if oldValue != state { onChange(state) } }
  }

  private let version: String
  private let platform: String
  private let client: MessageCenterClient
  private let secrets: any MessageCenterSecretStorage
  private let onChange: @MainActor @Sendable (MessageCenterState) -> Void
  private var storage: MessageCenterStorage?
  private var saved = MessageCenterSavedState()
  private var refreshTask: Task<Void, Never>?
  private var submissionTask: Task<Void, Never>?
  private var attachmentTasks: [UUID: Task<URL, any Error>] = [:]
  private var timerTask: Task<Void, Never>?
  private var started = false
  private var foregroundVisible = true
  private var lastRefresh: Date?
  private var nextNoticeCursor: String?

  public convenience init(
    currentVersion: String, platform: String,
    secretStorage: (any MessageCenterSecretStorage)? = nil,
    onChange: @escaping @MainActor @Sendable (MessageCenterState) -> Void
  ) {
    self.init(
      currentVersion: currentVersion, platform: platform, client: MessageCenterClient(),
      secretStorage: secretStorage ?? DirectMessageCenterSecretStorage(), root: nil,
      onChange: onChange)
  }

  convenience init(
    currentVersion: String, platform: String, client: MessageCenterClient,
    secrets: any SecretStore, root: URL?,
    onChange: @escaping @MainActor @Sendable (MessageCenterState) -> Void
  ) {
    self.init(
      currentVersion: currentVersion, platform: platform, client: client,
      secretStorage: DirectMessageCenterSecretStorage(secrets), root: root, onChange: onChange)
  }

  init(
    currentVersion: String, platform: String, client: MessageCenterClient,
    secretStorage: any MessageCenterSecretStorage, root: URL?,
    onChange: @escaping @MainActor @Sendable (MessageCenterState) -> Void
  ) {
    version = currentVersion
    self.platform = platform
    self.client = client
    self.secrets = secretStorage
    self.onChange = onChange
    state.appVersion = currentVersion
    state.platform = platform
    do {
      let storage = try MessageCenterStorage(root: root)
      saved = try storage.load()
      self.storage = storage
      rebuildPresentation()
    } catch {
      state.error = "无法读取消息中心的本机数据，请检查本机存储。"
    }
  }

  public func start() {
    guard !started else { return }
    started = true
    refresh()
    timerTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1_800))
        guard !Task.isCancelled, let self else { return }
        if foregroundVisible { refresh() }
      }
    }
  }

  public func stop() {
    started = false
    timerTask?.cancel()
    refreshTask?.cancel()
    submissionTask?.cancel()
    for task in attachmentTasks.values { task.cancel() }
    attachmentTasks.removeAll()
    timerTask = nil
    refreshTask = nil
    submissionTask = nil
    state.isRefreshing = false
    state.isSubmitting = false
    do { try storage?.cleanDownloads() } catch { state.error = "无法清理临时图片。" }
  }

  public func setForegroundVisible(_ visible: Bool) {
    let becameVisible = !foregroundVisible && visible
    foregroundVisible = visible
    if started && becameVisible
      && (lastRefresh.map { Date().timeIntervalSince($0) >= 1_800 } ?? true)
    {
      refresh()
    }
  }

  public func refresh() {
    guard refreshTask == nil, let storage else { return }
    state.isRefreshing = true
    state.error = nil
    refreshTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if !Task.isCancelled {
          state.isRefreshing = false
          refreshTask = nil
        }
      }
      do {
        try await refresh(from: storage.load())
      } catch {
        if !Task.isCancelled { reportStorageFailure() }
      }
    }
  }

  private func refresh(from baseline: MessageCenterSavedState) async throws {
    var notices: (records: [MessageCenterNoticeRecord], cursor: String?)?
    var networkUnavailable = false
    do {
      notices = try await fetchNotices()
    } catch {
      try Task.checkCancellation()
      if let networkError = error as? URLError {
        networkUnavailable = [
          .notConnectedToInternet, .timedOut, .cannotConnectToHost, .cannotFindHost,
          .networkConnectionLost, .dnsLookupFailed, .secureConnectionFailed,
        ].contains(networkError.code)
      }
    }
    let feedbacks = networkUnavailable ? [] : try await fetchFeedbacks(baseline.feedbacks)
    try Task.checkCancellation()
    var appliedNotices = false
    try updateSaved { latest in
      if let notices, latest.notices == baseline.notices {
        latest.notices = notices.records
        appliedNotices = true
      }
      for (previous, fetched) in feedbacks {
        guard let fetched,
          let index = latest.feedbacks.firstIndex(where: { $0.feedback.id == fetched.id })
        else { continue }
        let current = latest.feedbacks[index].feedback
        if current.updatedAt < fetched.updatedAt
          || (current == previous && current.updatedAt == fetched.updatedAt)
        {
          latest.feedbacks[index].feedback = fetched
        }
      }
    }
    if appliedNotices { setNoticeCursor(notices?.cursor) }
    lastRefresh = Date()
    let failed = notices == nil || feedbacks.contains { $0.fetched == nil }
    state.error = failed ? "部分消息暂时无法刷新，请稍后重试。" : nil
  }

  private func fetchNotices() async throws -> (
    records: [MessageCenterNoticeRecord], cursor: String?
  ) {
    var records: [MessageCenterNoticeRecord] = []
    var ids: Set<String> = []
    var cursors: Set<String> = []
    var cursor: String?
    for _ in 0..<10 {
      let page = try await client.notices(platform: platform, version: version, cursor: cursor)
      try Task.checkCancellation()
      for notice in page.notices where ids.insert(notice.id).inserted { records.append(notice) }
      cursor = page.nextCursor
      guard let next = cursor else { break }
      guard cursors.insert(next).inserted else { throw MessageCenterClientError.invalidResponse }
    }
    return (records, cursor)
  }

  private typealias FeedbackRefresh = (
    previous: MessageCenterFeedbackRecord, fetched: MessageCenterFeedbackRecord?
  )

  private func fetchFeedbacks(_ entries: [MessageCenterSavedFeedback]) async throws
    -> [FeedbackRefresh]
  {
    let client = self.client
    let secrets = self.secrets
    var results: [FeedbackRefresh] = []
    for start in stride(from: 0, to: entries.count, by: 3) {
      try Task.checkCancellation()
      let batch = entries[start..<min(start + 3, entries.count)]
      await withTaskGroup(of: FeedbackRefresh.self) { group in
        for entry in batch {
          group.addTask {
            do {
              let token = try await Self.loadToken(entry.secretReference, secrets: secrets)
              let feedback = try await client.feedback(id: entry.feedback.id, token: token)
              return (entry.feedback, feedback.id == entry.feedback.id ? feedback : nil)
            } catch {
              return (entry.feedback, nil)
            }
          }
        }
        for await value in group { results.append(value) }
      }
    }
    return results
  }

  public func loadMoreNotices() {
    guard refreshTask == nil, let cursor = nextNoticeCursor, storage != nil else { return }
    let baseline = saved.notices
    state.isRefreshing = true
    state.error = nil
    refreshTask = Task { [weak self] in
      guard let self else { return }
      do {
        let page = try await client.notices(platform: platform, version: version, cursor: cursor)
        try Task.checkCancellation()
        guard page.nextCursor != cursor else { throw MessageCenterClientError.invalidResponse }
        var applied = false
        try updateSaved { latest in
          guard latest.notices == baseline else { return }
          var ids = Set(latest.notices.map(\.id))
          for notice in page.notices where ids.insert(notice.id).inserted {
            latest.notices.append(notice)
          }
          if latest.notices.count > 500 { latest.notices.removeFirst(latest.notices.count - 500) }
          applied = true
        }
        if applied { setNoticeCursor(page.nextCursor) }
      } catch {
        if Task.isCancelled { return }
        state.error = error.localizedDescription
      }
      state.isRefreshing = false
      refreshTask = nil
    }
  }

  public func markRead(kind: String, id: String) {
    if kind == "notice", let notice = saved.notices.first(where: { $0.id == id }) {
      markRead(notices: [notice], feedbacks: [])
    } else if kind == "feedback",
      let feedback = saved.feedbacks.first(where: { $0.feedback.id == id })
    {
      markRead(notices: [], feedbacks: [feedback])
    }
  }

  public func markAllRead() {
    markRead(notices: saved.notices, feedbacks: saved.feedbacks)
  }

  private func markRead(
    notices: [MessageCenterNoticeRecord], feedbacks: [MessageCenterSavedFeedback]
  ) {
    do {
      try updateSaved { latest in
        for notice in notices {
          latest.readNotices[notice.id] = max(latest.readNotices[notice.id] ?? 0, notice.revision)
        }
        for feedback in feedbacks {
          latest.readMessages.formUnion(
            feedback.feedback.messages.lazy.filter { $0.author == "admin" }.map(\.id))
        }
      }
    } catch {
      reportStorageFailure()
    }
  }

  public func submitFeedback(category: String, body: String) {
    guard ["bug", "suggestion", "other"].contains(category) else { return }
    submit(feedbackID: nil, category: category, body: body)
  }

  public func reply(feedbackID: String, body: String) {
    guard UUID(uuidString: feedbackID) != nil,
      let entry = saved.feedbacks.first(where: { $0.feedback.id == feedbackID })
    else { return }
    submit(feedbackID: feedbackID, category: entry.feedback.category, body: body)
  }

  public func addAttachments(paths: [String], feedbackID: String?) {
    guard let storage else {
      state.submissionError = MessageCenterStorageError.storageUnavailable.localizedDescription
      return
    }
    guard !paths.isEmpty else { return }
    guard paths.count <= 3 else {
      state.submissionError = MessageCenterStorageError.attachmentLimit.localizedDescription
      return
    }
    var added: [MessageCenterDraftAttachment] = []
    do {
      for path in paths { added.append(try storage.addDraft(path: path, feedbackID: feedbackID)) }
      try updateSaved { latest in
        if let feedbackID, !latest.feedbacks.contains(where: { $0.feedback.id == feedbackID }) {
          throw MessageCenterStorageError.missingFeedback
        }
        let existing = latest.draftAttachments.filter { $0.feedbackID == feedbackID }
        let attachments = existing + added
        guard attachments.count <= 3, attachments.reduce(0, { $0 + $1.size }) <= 10 * 1_024 * 1_024
        else { throw MessageCenterStorageError.attachmentLimit }
        latest.draftAttachments.append(contentsOf: added)
      }
      state.submissionError = nil
    } catch {
      for item in added { try? storage.removeDraft(id: item.id) }
      state.submissionError = error.localizedDescription
    }
  }

  public func removeAttachment(id: String, feedbackID: String?) {
    guard saved.draftAttachments.contains(where: { $0.id == id && $0.feedbackID == feedbackID })
    else { return }
    var removed = false
    do {
      try updateSaved { latest in
        if let index = latest.draftAttachments.firstIndex(where: {
          $0.id == id && $0.feedbackID == feedbackID
        }) {
          latest.draftAttachments.remove(at: index)
          removed = true
        }
      }
    } catch {
      reportStorageFailure()
      return
    }
    if removed {
      do { try removeUnreferencedDrafts([id]) } catch { state.submissionError = "无法删除本机截图。" }
    }
  }

  public func attachmentURL(id: String, feedbackID: String?) -> URL? {
    guard
      let item = saved.draftAttachments.first(where: { $0.id == id && $0.feedbackID == feedbackID }
      ),
      let storage
    else { return nil }
    do {
      let bytes = try Data(contentsOf: storage.draftURL(id: id), options: .mappedIfSafe)
      guard bytes.count == item.size, storage.imageContentType(bytes) == item.contentType else {
        throw MessageCenterStorageError.invalidImage
      }
      return try storage.saveDownload(id: id, bytes: bytes, contentType: item.contentType)
    } catch {
      state.submissionError = error.localizedDescription
      return nil
    }
  }

  public func downloadAttachment(id: String, feedbackID: String) async throws -> URL {
    let operationID = UUID()
    let task = Task { [weak self] () throws -> URL in
      guard let self else { throw CancellationError() }
      do {
        guard UUID(uuidString: id) != nil,
          let entry = saved.feedbacks.first(where: { $0.feedback.id == feedbackID }),
          let attachment = entry.feedback.messages.lazy.compactMap({ $0.attachments }).joined()
            .first(where: { $0.id == id }),
          let storage
        else { throw MessageCenterStorageError.missingFeedback }
        let token = try await loadToken(entry.secretReference)
        let (bytes, contentType) = try await client.download(id: id, token: token)
        try Task.checkCancellation()
        guard bytes.count == attachment.size,
          storage.imageContentType(bytes) == attachment.contentType,
          contentType?.split(separator: ";").first == Substring(attachment.contentType)
        else { throw MessageCenterClientError.invalidResponse }
        return try storage.saveDownload(id: id, bytes: bytes, contentType: attachment.contentType)
      } catch {
        if !Task.isCancelled { state.error = error.localizedDescription }
        throw error
      }
    }
    attachmentTasks[operationID] = task
    defer { attachmentTasks.removeValue(forKey: operationID) }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func rebuildPresentation() {
    state.notices = saved.notices.map {
      $0.presentation(isRead: (saved.readNotices[$0.id] ?? 0) >= $0.revision)
    }
    state.feedbacks = saved.feedbacks.map {
      $0.feedback.presentation(seenMessages: saved.readMessages)
    }
    .sorted { $0.updatedAt > $1.updatedAt }
    state.unreadCount =
      state.notices.filter { !$0.isRead }.count + state.feedbacks.reduce(0) { $0 + $1.unreadCount }
    state.draftAttachments = saved.draftAttachments
  }

  private func updateSaved(_ change: (inout MessageCenterSavedState) throws -> Void) throws {
    guard let storage else { throw MessageCenterStorageError.storageUnavailable }
    applySaved(try storage.update(change))
  }

  private func applySaved(_ latest: MessageCenterSavedState) {
    if saved.notices != latest.notices { setNoticeCursor(nil) }
    saved = latest
    rebuildPresentation()
  }

  private func setNoticeCursor(_ cursor: String?) {
    nextNoticeCursor = cursor
    state.hasMoreNotices = cursor != nil
  }

  private func reportStorageFailure() {
    state.error = "无法保存消息中心的本机数据，请检查本机存储。"
  }

  private func removeUnreferencedDrafts(_ ids: Set<String>) throws {
    guard let storage else { throw MessageCenterStorageError.storageUnavailable }
    let drafts = Set(saved.draftAttachments.map(\.id))
    let pending = Set(saved.pending.values.lazy.flatMap(\.attachments).map(\.id))
    for id in ids.subtracting(drafts).subtracting(pending) {
      try storage.removeDraft(id: id)
    }
  }

  private func loadToken(_ value: String) async throws -> String {
    try await Self.loadToken(value, secrets: secrets)
  }

  private nonisolated static func loadToken(
    _ value: String, secrets: any MessageCenterSecretStorage
  ) async throws -> String {
    let bytes = try await secrets.load(SecretReference(validating: value))
    guard let token = String(data: bytes, encoding: .utf8), token.count == 64,
      token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else { throw MessageCenterStorageError.missingFeedback }
    return token
  }
}

extension MessageCenterController {
  private func submit(feedbackID: String?, category: String, body: String) {
    guard submissionTask == nil else { return }
    var nextState = state
    nextState.submissionAttemptID = UUID().uuidString.lowercased()
    guard let storage else {
      nextState.submissionError = MessageCenterStorageError.storageUnavailable.localizedDescription
      state = nextState
      return
    }
    guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      body.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count <= 16_000
    else {
      nextState.submissionError = "请填写不超过 16000 字节的反馈内容。"
      state = nextState
      return
    }
    let attachments = saved.draftAttachments.filter { $0.feedbackID == feedbackID }
    nextState.isSubmitting = true
    nextState.submissionError = nil
    state = nextState
    submissionTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if !Task.isCancelled {
          submissionTask = nil
          state.isSubmitting = false
        }
      }
      do {
        let lock = try storage.lockSubmission()
        defer { withExtendedLifetime(lock) {} }
        applySaved(try storage.load())
        do {
          try await send(
            feedbackID: feedbackID, category: category, body: body, attachments: attachments)
        } catch {
          if !Task.isCancelled { recordDefinitiveFailure(error, scope: feedbackID ?? "new") }
          throw error
        }
      } catch {
        if !Task.isCancelled { state.submissionError = error.localizedDescription }
      }
    }
  }

  private func send(
    feedbackID: String?, category: String, body: String, attachments: [MessageCenterDraftAttachment]
  ) async throws {
    var attachments = attachments
    if let pending = saved.pending[feedbackID ?? "new"] {
      let same =
        pending.category == category && pending.body == body
        && pending.attachments.map(\.id) == attachments.map(\.id)
      if same {
        try await sendAndFinalize(pending)
        return
      }
      if pending.definitivelyRejected == true {
        let replacement = try replaceRejected(
          pending, category: category, body: body, attachments: attachments)
        try await sendAndFinalize(replacement)
        return
      }
      let result = try await execute(pending)
      try Task.checkCancellation()
      try finalize(pending, result: result, keeping: Set(attachments.map(\.id)))
      attachments = try copyReusedAttachments(attachments, previous: pending)
    }
    let pending = try await begin(
      feedbackID: feedbackID, category: category, body: body, attachments: attachments)
    try await sendAndFinalize(pending)
  }

  private func sendAndFinalize(_ pending: MessageCenterPendingSubmission) async throws {
    let result = try await execute(pending)
    try Task.checkCancellation()
    try finalize(pending, result: result, keeping: [])
    state.submissionReceipt = receipt(pending, feedback: result)
  }

  private func recordDefinitiveFailure(_ error: Error, scope: String) {
    guard saved.pending[scope] != nil else { return }
    let rejected: Bool
    switch error {
    case MessageCenterClientError.service(let code, _):
      rejected = [
        "invalid_request", "unauthorized", "forbidden", "not_found", "too_large", "rate_limited",
      ].contains(code)
    case MessageCenterClientError.httpStatus(let status):
      rejected = [400, 401, 403, 404, 413, 422, 429].contains(status)
    default: rejected = false
    }
    guard rejected else { return }
    do {
      try updateSaved { $0.pending[scope]?.definitivelyRejected = true }
    } catch {
      reportStorageFailure()
    }
  }

  private func replaceRejected(
    _ previous: MessageCenterPendingSubmission, category: String,
    body: String, attachments: [MessageCenterDraftAttachment]
  ) throws -> MessageCenterPendingSubmission {
    let replacement = MessageCenterPendingSubmission(
      requestID: UUID().uuidString.lowercased(), feedbackID: previous.feedbackID,
      category: category,
      body: body, secretReference: previous.secretReference, attachments: attachments)
    try savePending(replacement)
    do {
      try removeUnreferencedDrafts(Set(previous.attachments.map(\.id)))
    } catch {
      state.error = "无法删除本机截图副本。"
    }
    return replacement
  }

  private func begin(
    feedbackID: String?, category: String, body: String, attachments: [MessageCenterDraftAttachment]
  ) async throws -> MessageCenterPendingSubmission {
    let reference: String
    if let feedbackID {
      guard let entry = saved.feedbacks.first(where: { $0.feedback.id == feedbackID }) else {
        throw MessageCenterStorageError.missingFeedback
      }
      reference = entry.secretReference
    } else {
      let secretReference = SecretReference.random(prefix: "message-center-feedback")
      var generator = SystemRandomNumberGenerator()
      let token = (0..<32).map { _ in
        String(format: "%02x", UInt8.random(in: 0...255, using: &generator))
      }.joined()
      try await secrets.store(Data(token.utf8), for: secretReference)
      reference = secretReference.rawValue
    }
    let pending = MessageCenterPendingSubmission(
      requestID: UUID().uuidString.lowercased(), feedbackID: feedbackID, category: category,
      body: body, secretReference: reference, attachments: attachments)
    do {
      try savePending(pending)
    } catch {
      if feedbackID == nil { try? await secrets.remove(SecretReference(validating: reference)) }
      throw error
    }
    return pending
  }

  private func savePending(_ pending: MessageCenterPendingSubmission) throws {
    try updateSaved { latest in
      // The composer can only send the attachments this window showed to the user.
      guard pending.attachments.allSatisfy(latest.draftAttachments.contains) else {
        throw MessageCenterStorageError.draftChanged
      }
      latest.pending[pending.feedbackID ?? "new"] = pending
    }
  }

  private func execute(_ pending: MessageCenterPendingSubmission) async throws
    -> MessageCenterFeedbackRecord
  {
    guard let storage else { throw MessageCenterStorageError.storageUnavailable }
    let token = try await loadToken(pending.secretReference)
    for attachment in pending.attachments {
      let bytes = try Data(contentsOf: storage.draftURL(id: attachment.id), options: .mappedIfSafe)
      guard bytes.count == attachment.size,
        storage.imageContentType(bytes) == attachment.contentType
      else {
        throw MessageCenterStorageError.invalidImage
      }
      try await client.upload(attachment, bytes: bytes, token: token)
    }
    let references = pending.attachments.map { MessageCenterAttachmentReference(id: $0.id) }
    let result: MessageCenterFeedbackRecord
    if let feedbackID = pending.feedbackID {
      result = try await client.reply(
        id: feedbackID,
        MessageCenterReplyRequest(
          requestId: pending.requestID, body: pending.body, attachments: references), token: token)
      guard result.id == feedbackID else { throw MessageCenterClientError.invalidResponse }
    } else {
      result = try await client.create(
        MessageCenterCreateRequest(
          requestId: pending.requestID, category: pending.category, body: pending.body,
          appVersion: version, platform: platform, attachments: references), token: token)
    }
    guard UUID(uuidString: result.id) != nil else { throw MessageCenterClientError.invalidResponse }
    return result
  }

  private func finalize(
    _ pending: MessageCenterPendingSubmission, result: MessageCenterFeedbackRecord,
    keeping: Set<String>
  ) throws {
    let ids = Set(pending.attachments.map(\.id)).subtracting(keeping)
    try updateSaved { latest in
      if let index = latest.feedbacks.firstIndex(where: { $0.feedback.id == result.id }) {
        if latest.feedbacks[index].feedback.updatedAt <= result.updatedAt {
          latest.feedbacks[index].feedback = result
        }
      } else {
        latest.feedbacks.append(
          MessageCenterSavedFeedback(feedback: result, secretReference: pending.secretReference))
      }
      latest.pending.removeValue(forKey: pending.feedbackID ?? "new")
      latest.draftAttachments.removeAll { ids.contains($0.id) }
    }
    do { try removeUnreferencedDrafts(ids) } catch { state.error = "无法删除已发送的本机截图。" }
  }

  private func copyReusedAttachments(
    _ attachments: [MessageCenterDraftAttachment], previous: MessageCenterPendingSubmission
  ) throws -> [MessageCenterDraftAttachment] {
    guard let storage else { throw MessageCenterStorageError.storageUnavailable }
    let oldIDs = Set(previous.attachments.map(\.id))
    var replacements: [(MessageCenterDraftAttachment, MessageCenterDraftAttachment)] = []
    do {
      for item in attachments where oldIDs.contains(item.id) {
        let copy = try storage.addDraft(
          path: storage.draftURL(id: item.id).path, feedbackID: item.feedbackID)
        let renamed = MessageCenterDraftAttachment(
          id: copy.id, name: item.name, contentType: copy.contentType,
          size: copy.size, feedbackID: copy.feedbackID)
        replacements.append((item, renamed))
      }
      guard !replacements.isEmpty else { return attachments }
      try updateSaved { latest in
        for (old, new) in replacements {
          guard let index = latest.draftAttachments.firstIndex(of: old) else {
            throw MessageCenterStorageError.draftChanged
          }
          latest.draftAttachments[index] = new
        }
      }
    } catch {
      for (_, item) in replacements { try? storage.removeDraft(id: item.id) }
      throw error
    }
    do {
      try removeUnreferencedDrafts(Set(replacements.map { $0.0.id }))
    } catch {
      state.error = "无法删除本机截图副本。"
    }
    return attachments.map { item in replacements.first(where: { $0.0.id == item.id })?.1 ?? item }
  }

  private func receipt(
    _ pending: MessageCenterPendingSubmission, feedback: MessageCenterFeedbackRecord
  ) -> MessageCenterSubmissionReceipt {
    MessageCenterSubmissionReceipt(
      kind: pending.feedbackID == nil ? "feedback" : "reply",
      id: feedback.id, requestID: pending.requestID)
  }
}
