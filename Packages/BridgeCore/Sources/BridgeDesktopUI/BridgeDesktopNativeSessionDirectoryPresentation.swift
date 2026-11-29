import BridgeAgentCore
import BridgeMCP

public struct BridgeDesktopNativeSessionInstallationCandidate: Equatable, Sendable {
  public let installationID: String
  public let providerID: String
  public let displayName: String
  public let region: String?
  public let isEnabled: Bool
  public let availability: String
  public let operations: [String]?

  public init(
    installationID: String,
    providerID: String,
    displayName: String,
    region: String?,
    isEnabled: Bool,
    availability: String,
    operations: [String]? = nil
  ) {
    self.installationID = installationID
    self.providerID = providerID
    self.displayName = displayName
    self.region = region
    self.isEnabled = isEnabled
    self.availability = availability
    self.operations = operations
  }
}

public enum BridgeDesktopNativeSessionDirectoryPresentation {
  /// State while `request` is in flight or after it failed.
  public static func requesting(
    _ request: MCPNativeSessionDirectoryRequest, prior: BridgeDesktopNativeSessionDirectoryState?,
    isLoading: Bool, status: String?, error: String?
  ) -> BridgeDesktopNativeSessionDirectoryState {
    let sameScope =
      prior?.projectID == request.projectID
      && prior?.installationID == request.installationID
    let sameSelection = request.operation != .read || request.sessionID == prior?.selectedSessionID
    return BridgeDesktopNativeSessionDirectoryState(
      installations: prior?.installations ?? [],
      projectID: request.projectID, installationID: request.installationID,
      selectedSessionID: request.sessionID ?? (sameScope ? prior?.selectedSessionID : nil),
      sessions: sameScope ? (prior?.sessions ?? []) : [],
      transcript: sameScope && sameSelection ? (prior?.transcript ?? []) : [],
      nextOffset: sameScope ? prior?.nextOffset : nil,
      transcriptNextOffset: sameScope && sameSelection ? prior?.transcriptNextOffset : nil,
      isOpen: true, isLoading: isLoading, statusMessage: status, errorMessage: error)
  }

  /// State after `request` returned `response`.
  public static func applying(
    _ response: MCPNativeSessionDirectoryResponse, to request: MCPNativeSessionDirectoryRequest,
    prior: BridgeDesktopNativeSessionDirectoryState?, status: String?,
    deletingSessionID: String? = nil
  ) -> BridgeDesktopNativeSessionDirectoryState {
    let sessions: [AgentNativeSessionSummary]
    if let page = response.page {
      sessions = request.offset == 0 ? page.sessions : (prior?.sessions ?? []) + page.sessions
    } else {
      sessions = prior?.sessions ?? []
    }
    let deletedSelection = deletingSessionID != nil && deletingSessionID == prior?.selectedSessionID
    let transcript: [AgentNativeSessionMessage]
    if let page = response.transcript {
      transcript = request.offset == 0 ? page.messages : (prior?.transcript ?? []) + page.messages
    } else if deletedSelection {
      transcript = []
    } else {
      transcript = prior?.transcript ?? []
    }
    let nextOffset: Int?
    if let page = response.page {
      nextOffset = page.nextOffset
    } else {
      nextOffset = prior?.nextOffset
    }
    let transcriptNextOffset: Int?
    if let page = response.transcript {
      transcriptNextOffset = page.nextOffset
    } else {
      transcriptNextOffset = deletedSelection ? nil : prior?.transcriptNextOffset
    }
    return BridgeDesktopNativeSessionDirectoryState(
      installations: prior?.installations ?? [],
      projectID: request.projectID, installationID: request.installationID,
      selectedSessionID: deletedSelection ? nil : (request.sessionID ?? prior?.selectedSessionID),
      sessions: sessions, transcript: transcript,
      nextOffset: nextOffset, transcriptNextOffset: transcriptNextOffset,
      isOpen: true, statusMessage: status, errorMessage: nil)
  }

  public static func closed(
    _ prior: BridgeDesktopNativeSessionDirectoryState
  ) -> BridgeDesktopNativeSessionDirectoryState {
    BridgeDesktopNativeSessionDirectoryState(
      installations: prior.installations,
      projectID: prior.projectID, installationID: prior.installationID,
      selectedSessionID: prior.selectedSessionID, sessions: prior.sessions,
      transcript: prior.transcript, nextOffset: prior.nextOffset,
      transcriptNextOffset: prior.transcriptNextOffset, isOpen: false,
      statusMessage: prior.statusMessage, errorMessage: prior.errorMessage)
  }

  /// Listing to reload after an index, rename or delete; nil for list/read.
  public static func refreshRequest(
    after request: MCPNativeSessionDirectoryRequest
  ) -> MCPNativeSessionDirectoryRequest? {
    guard
      request.operation == .index || request.operation == .rename
        || request.operation == .delete
    else { return nil }
    return MCPNativeSessionDirectoryRequest(
      operation: .list, projectID: request.projectID,
      installationID: request.installationID, offset: 0, limit: 50)
  }

  public static func successMessage(_ operation: MCPNativeSessionDirectoryOperation) -> String {
    switch operation {
    case .index: "原生会话已导入，可在续写时选择。"
    case .rename: "原生会话名称已更新。"
    case .delete: "原生会话已删除。"
    case .list, .read: ""
    }
  }

  public static func state(
    candidates: [BridgeDesktopNativeSessionInstallationCandidate],
    prior: BridgeDesktopNativeSessionDirectoryState?
  ) -> BridgeDesktopNativeSessionDirectoryState {
    let installations: [BridgeDesktopNativeSessionInstallation] = candidates.compactMap {
      candidate in
      let operations =
        candidate.operations
        ?? BridgeDesktopNativeSessionOperations.legacy(for: candidate.providerID)
      guard operations.contains("list"),
        candidate.isEnabled, candidate.availability == "available"
      else { return nil }
      return BridgeDesktopNativeSessionInstallation(
        installationID: candidate.installationID,
        providerID: candidate.providerID,
        displayName: candidate.displayName,
        region: candidate.region,
        operations: operations
      )
    }
    return BridgeDesktopNativeSessionDirectoryState(
      installations: installations,
      projectID: prior?.projectID,
      installationID: prior?.installationID,
      selectedSessionID: prior?.selectedSessionID,
      sessions: prior?.sessions ?? [],
      transcript: prior?.transcript ?? [],
      nextOffset: prior?.nextOffset,
      transcriptNextOffset: prior?.transcriptNextOffset,
      isOpen: prior?.isOpen ?? false,
      isLoading: prior?.isLoading ?? false,
      statusMessage: prior?.statusMessage,
      errorMessage: prior?.errorMessage
    )
  }
}
