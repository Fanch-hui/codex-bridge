import BridgeServiceAppCore

public enum BridgeDesktopConversationPresentation {
  public static func entry(
    _ entry: TaskConversationModel.Entry,
    providerID: String
  ) -> BridgeDesktopConversationEntry {
    let role =
      entry.role == "user"
      ? "用户" : AgentProviderPresentation.displayName(providerID)
    if entry.kind == "reasoning" {
      return BridgeDesktopConversationEntry(
        id: entry.key,
        role: role,
        text: entry.content,
        kind: entry.kind,
        displayTitle: CodexTranscriptPresentation.reasoningTitle(
          providerID: providerID,
          streaming: !entry.isFinal
        ),
        displayStatus: entry.isFinal ? "" : "进行中",
        symbol: "brain.head.profile",
        isFinal: entry.isFinal,
        status: entry.isFinal ? "final" : "streaming"
      )
    }
    if entry.kind == "tool_call" {
      let displayContent = entry.displayContent
      let toolStatus = CodexTranscriptPresentation.resolvedToolStatus(
        providerID: providerID, name: entry.toolName, status: entry.toolStatus,
        output: displayContent
      )
      let presentation = CodexTranscriptPresentation.tool(
        providerID: providerID,
        name: entry.toolName,
        status: entry.toolStatus
      )
      return BridgeDesktopConversationEntry(
        id: entry.key,
        role: role,
        text: displayContent,
        kind: entry.kind,
        toolName: entry.toolName,
        toolStatus: toolStatus,
        toolArguments: entry.displayToolArguments,
        displayTitle: presentation.title,
        displayStatus: CodexTranscriptPresentation.statusLabel(toolStatus),
        symbol: presentation.systemImage,
        isFinal: entry.isFinal,
        status: entry.isFinal ? "final" : "streaming",
        childRuns: entry.childRuns.map {
          BridgeDesktopChildRun(
            id: $0.id,
            sessionID: $0.sessionID,
            name: $0.name,
            status: $0.status,
            summary: $0.summary,
            workspaceURLs: $0.workspaceURLs
          )
        }
      )
    }
    return BridgeDesktopConversationEntry(
      id: entry.key,
      role: role,
      text: entry.content,
      kind: entry.kind,
      isFinal: entry.isFinal,
      status: entry.isFinal ? "final" : "streaming"
    )
  }
}

/// Reuses rendered conversation entries across state projections.
/// Streaming usually changes only the last entry, so historical Markdown is
/// not parsed again for every token batch.
public struct BridgeDesktopConversationPresentationCache {
  private var taskID: String?
  private var providerID: String?
  private var sourceEntries: [TaskConversationModel.Entry] = []
  private var presentations: [BridgeDesktopConversationEntry] = []

  public init() {}

  public mutating func update(
    taskID: String,
    providerID: String,
    entries: [TaskConversationModel.Entry]
  ) -> [BridgeDesktopConversationEntry] {
    if self.taskID != taskID || self.providerID != providerID {
      self.taskID = taskID
      self.providerID = providerID
      sourceEntries = entries
      presentations = entries.map {
        BridgeDesktopConversationPresentation.entry($0, providerID: providerID)
      }
      return presentations
    }

    guard !entries.isEmpty else {
      sourceEntries.removeAll(keepingCapacity: true)
      presentations.removeAll(keepingCapacity: true)
      return presentations
    }

    let updatePlan = TaskConversationPresentationUpdatePlan(
      previous: sourceEntries,
      next: entries
    )
    guard !updatePlan.needsFullRebuild else {
      sourceEntries = entries
      presentations = entries.map {
        BridgeDesktopConversationPresentation.entry($0, providerID: providerID)
      }
      return presentations
    }

    var next = presentations
    for index in updatePlan.changedEntryIndices {
      next[index] = BridgeDesktopConversationPresentation.entry(
        entries[index], providerID: providerID
      )
    }
    if let appendedRange = updatePlan.appendedEntryRange {
      next.append(
        contentsOf: entries[appendedRange].map {
          BridgeDesktopConversationPresentation.entry($0, providerID: providerID)
        }
      )
    }
    sourceEntries = entries
    presentations = next
    return next
  }

  public mutating func reset() {
    taskID = nil
    providerID = nil
    sourceEntries.removeAll(keepingCapacity: false)
    presentations.removeAll(keepingCapacity: false)
  }
}
