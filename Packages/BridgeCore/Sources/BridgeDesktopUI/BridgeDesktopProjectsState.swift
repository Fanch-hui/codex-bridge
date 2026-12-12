import BridgeIPC
import BridgeMCP
import BridgeServiceAppCore
import Foundation

public struct BridgeDesktopProjectRow: Codable, Equatable, Sendable {
  public let projectID: String
  public let name: String
  public let path: String?
  public let rootChange: IPCProjectRootChange?
  public let detail: String?
  public let gitState: String?
  public let selected: Bool
  /// Bridge-managed default workspace; it cannot be removed.
  public let isDefault: Bool

  public init(
    projectID: String,
    name: String,
    path: String? = nil,
    rootChange: IPCProjectRootChange? = nil,
    detail: String? = nil,
    gitState: String? = nil,
    selected: Bool = false,
    isDefault: Bool = false
  ) {
    self.projectID = projectID
    self.name = name
    self.path = path
    self.rootChange = rootChange
    self.detail = detail
    self.gitState = gitState
    self.selected = selected
    self.isDefault = isDefault
  }
}

public struct BridgeDesktopWorkspaceCommand: Codable, Equatable, Sendable {
  public let commandID: String
  public let name: String
  public let executable: String
  public let arguments: [String]
  public let workingDirectory: String?
  public let requiresNetwork: Bool
  public let risk: String

  public init(
    commandID: String,
    name: String,
    executable: String,
    arguments: [String] = [],
    workingDirectory: String? = nil,
    requiresNetwork: Bool = false,
    risk: String = "normal"
  ) {
    self.commandID = commandID
    self.name = name
    self.executable = executable
    self.arguments = arguments
    self.workingDirectory = workingDirectory
    self.requiresNetwork = requiresNetwork
    self.risk = risk
  }
}

public struct BridgeDesktopBlacklistRule: Codable, Equatable, Sendable {
  public let ruleID: String
  public let executable: String?
  public let pattern: String?

  public init(ruleID: String, executable: String? = nil, pattern: String? = nil) {
    self.ruleID = ruleID
    self.executable = executable
    self.pattern = pattern
  }
}

public struct BridgeDesktopWorkspaceState: Codable, Equatable, Sendable {
  public let commandMode: String
  public let commandModeOptions: [BridgeDesktopChoice]
  public let commands: [BridgeDesktopWorkspaceCommand]
  public let blacklist: [BridgeDesktopBlacklistRule]
  public let canSaveMode: Bool
  public let canSaveCommand: Bool
  public let canRemoveCommand: Bool
  public let canSaveBlacklist: Bool
  public let canRemoveBlacklist: Bool

  public init(
    commandMode: String,
    commandModeOptions: [BridgeDesktopChoice] = [],
    commands: [BridgeDesktopWorkspaceCommand] = [],
    blacklist: [BridgeDesktopBlacklistRule] = [],
    canSaveMode: Bool = true,
    canSaveCommand: Bool = true,
    canRemoveCommand: Bool = true,
    canSaveBlacklist: Bool = true,
    canRemoveBlacklist: Bool = true
  ) {
    self.commandMode = commandMode
    self.commandModeOptions = commandModeOptions
    self.commands = commands
    self.blacklist = blacklist
    self.canSaveMode = canSaveMode
    self.canSaveCommand = canSaveCommand
    self.canRemoveCommand = canRemoveCommand
    self.canSaveBlacklist = canSaveBlacklist
    self.canRemoveBlacklist = canRemoveBlacklist
  }
}

public struct BridgeDesktopThreadRow: Codable, Equatable, Sendable {
  public let threadID: String
  public let title: String
  public let status: String
  public let updatedAt: String?
  public let preview: String?

  public init(
    threadID: String,
    title: String,
    status: String,
    updatedAt: String? = nil,
    preview: String? = nil
  ) {
    self.threadID = threadID
    self.title = title
    self.status = status
    self.updatedAt = updatedAt
    self.preview = preview
  }
}

public struct BridgeDesktopSkillRow: Codable, Equatable, Sendable {
  public let skillID: String
  public let name: String
  public let scope: String?
  public let description: String?
  public let descriptionHTML: String?
  public let actionCount: Int
  public let enabled: Bool

  public init(
    skillID: String,
    name: String,
    scope: String? = nil,
    description: String? = nil,
    actionCount: Int = 0,
    enabled: Bool = true
  ) {
    self.skillID = skillID
    self.name = name
    self.scope = scope
    self.description = description
    self.descriptionHTML = description.map {
      AgentMarkdownHTMLRenderer.render($0)
    }
    self.actionCount = actionCount
    self.enabled = enabled
  }
}

public struct BridgeDesktopProjectsState: Codable, Equatable, Sendable {
  public let header: BridgeDesktopPageHeader
  public let rows: [BridgeDesktopProjectRow]
  public let selectedProjectID: String?
  public let selectedProjectDetail: String?
  public let workspace: BridgeDesktopWorkspaceState?
  public let verificationCommands: [String]
  public let threadCount: Int?
  public let sessions: [BridgeDesktopTaskRow]
  public let threads: [BridgeDesktopThreadRow]
  public let selectedThreadID: String?
  public let selectedThreadTitle: String?
  public let selectedThreadConversation: [BridgeDesktopConversationEntry]
  public let skills: [BridgeDesktopSkillRow]
  public let canRegister: Bool
  public let canRemove: Bool
  /// Activity summary of every project; empty when the service does not provide it.
  public let progress: [BridgeProjectProgressSummary]
  /// Progress detail and plan of `selectedProjectID`, when loaded.
  public let progressDetail: BridgeProjectProgressDetail?
  public let canEditPlan: Bool

  public init(
    header: BridgeDesktopPageHeader,
    rows: [BridgeDesktopProjectRow] = [],
    selectedProjectID: String? = nil,
    selectedProjectDetail: String? = nil,
    workspace: BridgeDesktopWorkspaceState? = nil,
    verificationCommands: [String] = [],
    threadCount: Int? = nil,
    sessions: [BridgeDesktopTaskRow] = [],
    threads: [BridgeDesktopThreadRow] = [],
    selectedThreadID: String? = nil,
    selectedThreadTitle: String? = nil,
    selectedThreadConversation: [BridgeDesktopConversationEntry] = [],
    skills: [BridgeDesktopSkillRow] = [],
    canRegister: Bool = true,
    canRemove: Bool = false,
    progress: [BridgeProjectProgressSummary] = [],
    progressDetail: BridgeProjectProgressDetail? = nil,
    canEditPlan: Bool = false
  ) {
    self.header = header
    self.rows = rows
    self.selectedProjectID = selectedProjectID
    self.selectedProjectDetail = selectedProjectDetail
    self.workspace = workspace
    self.verificationCommands = verificationCommands
    self.threadCount = threadCount
    self.sessions = sessions
    self.threads = threads
    self.selectedThreadID = selectedThreadID
    self.selectedThreadTitle = selectedThreadTitle
    self.selectedThreadConversation = selectedThreadConversation
    self.skills = skills
    self.canRegister = canRegister
    self.canRemove = canRemove
    self.progress = progress
    self.progressDetail = progressDetail
    self.canEditPlan = canEditPlan
  }
}
