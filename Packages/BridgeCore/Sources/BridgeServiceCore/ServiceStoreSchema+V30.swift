import GRDB

extension ServiceStoreSchema {
  static func ensureProjectProgressIndexes(_ database: DatabaseQueue) throws {
    try database.write { db in
      try db.execute(
        sql: """
          CREATE INDEX IF NOT EXISTS bridge_service_workbench_conversations_project_recent
          ON bridge_service_workbench_conversations(project_id, updated_at)
          WHERE project_id IS NOT NULL
          """)
    }
  }

  /// Project plans: one goal and an ordered item list per project. Plans share the project's
  /// lifetime, like its tasks, so removing a project removes its plan.
  static func createVersionThirty(in db: Database) throws {
    try db.execute(
      sql: """
        CREATE TABLE bridge_service_project_plans (
          project_id TEXT PRIMARY KEY NOT NULL
            REFERENCES bridge_service_projects(project_id) ON DELETE CASCADE,
          goal TEXT NOT NULL CHECK(length(goal) <= 2000),
          revision INTEGER NOT NULL CHECK(revision >= 1),
          updated_at REAL NOT NULL,
          updated_by TEXT NOT NULL CHECK(length(updated_by) BETWEEN 1 AND 128)
        );
        CREATE TABLE bridge_service_project_plan_items (
          item_id TEXT PRIMARY KEY NOT NULL CHECK(length(item_id) BETWEEN 1 AND 64),
          project_id TEXT NOT NULL
            REFERENCES bridge_service_project_plans(project_id) ON DELETE CASCADE,
          position INTEGER NOT NULL CHECK(position >= 0),
          milestone TEXT CHECK(milestone IS NULL OR length(milestone) BETWEEN 1 AND 200),
          title TEXT NOT NULL CHECK(length(title) BETWEEN 1 AND 500),
          note TEXT NOT NULL CHECK(length(note) <= 4000),
          status TEXT NOT NULL CHECK(status IN ('todo', 'doing', 'done', 'dropped')),
          links_json TEXT NOT NULL CHECK(length(CAST(links_json AS BLOB)) <= 16384),
          created_at REAL NOT NULL,
          updated_at REAL NOT NULL,
          created_by TEXT NOT NULL CHECK(length(created_by) BETWEEN 1 AND 128),
          updated_by TEXT NOT NULL CHECK(length(updated_by) BETWEEN 1 AND 128),
          UNIQUE(project_id, position)
        );
        UPDATE bridge_service_meta SET schema_version = 30 WHERE singleton = 1;
        """)
  }
}
