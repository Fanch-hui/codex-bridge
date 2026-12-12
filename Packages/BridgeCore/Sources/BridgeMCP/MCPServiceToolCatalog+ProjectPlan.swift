import MCP

extension MCPServiceToolCatalog {
  static let planItemStatusSchema: Value = [
    "type": "string", "enum": ["todo", "doing", "done", "dropped"],
  ]

  static let planLinkInputSchema = objectSchema(
    properties: [
      "kind": ["type": "string", "enum": ["task", "session"]],
      "id": boundedStringSchema(maximum: 128),
    ],
    required: ["kind", "id"]
  )

  static let planLinkSchema = objectSchema(
    properties: [
      "kind": stringSchema, "id": stringSchema, "status": ["type": ["string", "null"]],
    ],
    required: ["kind", "id"]
  )

  static let projectPlanSchema = objectSchema(
    properties: [
      "project_id": stringSchema,
      "goal": stringSchema,
      "revision": integerSchema(minimum: 0),
      "updated_at": ["type": ["string", "null"]],
      "updated_by": ["type": ["string", "null"]],
      "items": arraySchema(
        objectSchema(
          properties: [
            "item_id": stringSchema,
            "milestone": ["type": ["string", "null"]],
            "title": stringSchema,
            "note": stringSchema,
            "status": planItemStatusSchema,
            "links": arraySchema(planLinkSchema),
            "updated_at": stringSchema,
            "updated_by": stringSchema,
          ],
          required: ["item_id", "title", "note", "status", "links", "updated_at", "updated_by"]
        )),
    ],
    required: ["project_id", "goal", "revision", "items"]
  )

  static let projectPlanOutputSchema = outputSchema(
    properties: ["plan": projectPlanSchema, "next_cursor": stringSchema], required: ["plan"])

  static let getProjectPlan = Tool(
    name: MCPServiceToolName.getProjectPlan.rawValue,
    title: "Get project plan",
    description: """
      Read the project's goal and ordered plan items with their status and linked tasks. \
      When next_cursor is present, pass it as cursor to read more of the same revision. \
      A linked task finishing does not complete its item; mark items done only when the work is done.
      """,
    inputSchema: objectSchema(
      properties: [
        "project_id": opaqueProjectIDSchema, "cursor": boundedStringSchema(maximum: 224),
      ],
      required: ["project_id"]),
    annotations: readAnnotations,
    outputSchema: projectPlanOutputSchema
  )

  static let updateProjectPlan = Tool(
    name: MCPServiceToolName.updateProjectPlan.rawValue,
    title: "Update project plan",
    description: """
      Apply edits to the project plan in order, all or nothing. Pass the revision from \
      get_project_plan as base_revision (0 for a project without a plan). Operations: \
      set_goal {goal}; add {title, note?, milestone?, status?, links?, index?}; \
      update {item_id, title?, note?, milestone?, status?, links?}; move {item_id, index}; \
      remove {item_id}. If next_cursor is present, continue reading through get_project_plan. \
      On project_plan_conflict read the plan again before retrying.
      """,
    inputSchema: objectSchema(
      properties: [
        "project_id": opaqueProjectIDSchema,
        "base_revision": integerSchema(minimum: 0),
        "operations": [
          "type": "array", "minItems": 1, "maxItems": 100,
          "items": objectSchema(
            properties: [
              "op": ["type": "string", "enum": ["set_goal", "add", "update", "move", "remove"]],
              "goal": boundedStringSchema(maximum: 2000),
              "item_id": boundedStringSchema(maximum: 64),
              "title": boundedStringSchema(maximum: 500),
              "note": boundedStringSchema(maximum: 4000),
              "milestone": nullableStringSchema(maximum: 200),
              "status": planItemStatusSchema,
              "links": arraySchema(planLinkInputSchema),
              "index": integerSchema(minimum: 0),
            ],
            required: ["op"]
          ),
        ],
      ],
      required: ["project_id", "base_revision", "operations"]
    ),
    annotations: Tool.Annotations(
      readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false),
    outputSchema: projectPlanOutputSchema
  )
}
