import Foundation

/// A project's goal and ordered item list, as MCP clients and the desktop read it.
public struct MCPProjectPlan: Codable, Equatable, Sendable {
  public struct Link: Codable, Equatable, Hashable, Sendable {
    /// `task` or `session`.
    public let kind: String
    public let id: String
    /// Current task status for task links; nil for sessions or tasks that no longer exist.
    public let status: String?

    public init(kind: String, id: String, status: String? = nil) {
      self.kind = kind
      self.id = id
      self.status = status
    }
  }

  public struct Item: Codable, Equatable, Sendable {
    public let itemID: String
    public let milestone: String?
    public let title: String
    public let note: String
    /// `todo`, `doing`, `done` or `dropped`.
    public let status: String
    public let links: [Link]
    public let updatedAt: String
    public let updatedBy: String

    public init(
      itemID: String, milestone: String?, title: String, note: String, status: String,
      links: [Link], updatedAt: String, updatedBy: String
    ) {
      self.itemID = itemID
      self.milestone = milestone
      self.title = title
      self.note = note
      self.status = status
      self.links = links
      self.updatedAt = updatedAt
      self.updatedBy = updatedBy
    }

    enum CodingKeys: String, CodingKey {
      case itemID = "item_id"
      case milestone, title, note, status, links
      case updatedAt = "updated_at"
      case updatedBy = "updated_by"
    }
  }

  public let projectID: String
  public let goal: String
  /// 0 until the plan is first saved; pass it back as `base_revision` when editing.
  public let revision: Int64
  public let updatedAt: String?
  public let updatedBy: String?
  public let items: [Item]

  public init(
    projectID: String, goal: String, revision: Int64, updatedAt: String?, updatedBy: String?,
    items: [Item]
  ) {
    self.projectID = projectID
    self.goal = goal
    self.revision = revision
    self.updatedAt = updatedAt
    self.updatedBy = updatedBy
    self.items = items
  }

  enum CodingKeys: String, CodingKey {
    case projectID = "project_id"
    case goal, revision
    case updatedAt = "updated_at"
    case updatedBy = "updated_by"
    case items
  }
}

/// One edit in an `update_project_plan` batch. Nil fields keep their stored value.
public enum MCPProjectPlanChange: Equatable, Sendable {
  case setGoal(String)
  case add(
    title: String, note: String?, milestone: String?, status: String?, links: [MCPProjectPlan.Link],
    index: Int?)
  case update(
    itemID: String, title: String?, note: String?, milestone: String??, status: String?,
    links: [MCPProjectPlan.Link]?)
  case move(itemID: String, index: Int)
  case remove(itemID: String)
}
