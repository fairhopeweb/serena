internal import SerenaInspector

/// Structured MCP tool schema catalog mapping tool names to live `SerenaInspector` RPC methods.
internal enum MCPToolCatalog {
  private static let methodByTool: [String: String] = [
    "serena_tree_dump": "tree.dump",
    "serena_capture_png": "capture.png",
    "serena_action_invoke": "action.invoke",
    "serena_input_dispatch": "input.dispatch",
    "serena_knob_list": "knob.list",
    "serena_knob_set": "knob.set",
    "serena_layout_explain": "layout.explain",
    "serena_pick_pixel": "pick.pixel",
    "serena_perf_metrics": "perf.metrics",
  ]

  internal static func inspectorMethod(for toolName: String) -> String? {
    Self.methodByTool[toolName]
  }

  internal static let allToolsJSON: [JSONValue] = [
    Self.tool(
      name: "serena_tree_dump",
      description: "Dump the live semantic, layout, and source-provenance view tree as JSON.",
      properties: [
        "includeProvenance": Self.prop(
          "boolean",
          "Include #fileID:#line provenance (default: true)."
        ),
        "includeBounds": Self.prop("boolean", "Include computed layout rects (default: true)."),
      ]
    ),
    Self.tool(
      name: "serena_capture_png",
      description: "Capture the live framebuffer as a base64-encoded RGBA8 PNG payload.",
      properties: [
        "flush": Self.prop("boolean", "Commit and render pending updates before capture.")
      ]
    ),
    Self.tool(
      name: "serena_action_invoke",
      description: "Invoke a semantic accessibility action on a node by key or nodeID.",
      properties: [
        "key": Self.prop("string", "Stable .id(...) key of the target node."),
        "nodeID": Self.prop("string", "Numeric uint64 NodeID string of the target node."),
        "action": Self.prop(
          "string",
          "Semantic action to invoke.",
          enumValues: [
            "press", "focus", "blur", "setValue", "select", "scrollIntoView",
            "increment", "decrement", "expand", "collapse", "showContextMenu",
          ]
        ),
        "value": Self.prop("string", "Replacement text value when action is 'setValue'."),
        "commit": Self.prop("boolean", "Commit and render immediately (default: true)."),
        "recordTrace": Self.prop("boolean", "Record motion trace frame on commit."),
      ],
      required: ["action"]
    ),
    Self.tool(
      name: "serena_input_dispatch",
      description: "Dispatch synthetic pointer, keyboard, or scroll events to the live app.",
      properties: [
        "kind": Self.prop("string", "Event kind.", enumValues: ["click", "move", "key", "scroll"]),
        "x": Self.prop("number", "Logical X coordinate for pointer or scroll events."),
        "y": Self.prop("number", "Logical Y coordinate for pointer or scroll events."),
        "button": Self.prop(
          "string",
          "Pointer button.",
          enumValues: ["primary", "secondary", "auxiliary", "back", "forward"]
        ),
        "clickCount": Self.prop("integer", "Click multiplicity (default: 1)."),
        "phase": Self.prop("string", "Pointer or scroll event phase."),
        "code": Self.prop("string", "Key code name for key events."),
        "text": Self.prop("string", "UTF-8 text payload for key events."),
        "isDown": Self.prop("boolean", "Key press state (default: true)."),
        "isRepeat": Self.prop("boolean", "Auto-repeat flag for key events."),
        "deltaX": Self.prop("number", "Horizontal scroll delta."),
        "deltaY": Self.prop("number", "Vertical scroll delta."),
        "modifiers": .object([
          "type": .string("array"),
          "items": .object(["type": .string("string")]),
          "description": .string("Modifier key names (shift, control, alt, meta, capslock)."),
        ]),
        "timestamp": Self.prop("number", "Optional event timestamp in seconds."),
        "commit": Self.prop("boolean", "Commit and render after dispatch (default: true)."),
        "recordTrace": Self.prop("boolean", "Record motion trace frame on commit."),
      ],
      required: ["kind"]
    ),
    Self.tool(
      name: "serena_knob_list",
      description: "List all registered live inspector knob entries, values, and bounds.",
      properties: [:]
    ),
    Self.tool(
      name: "serena_knob_set",
      description: "Update a live inspector knob value by identifier.",
      properties: [
        "id": Self.prop("string", "Registered knob identifier."),
        "value": .object(["description": .string("New knob value (number, boolean, or string).")]),
        "commit": Self.prop("boolean", "Commit and render immediately (default: false)."),
      ],
      required: ["id", "value"]
    ),
    Self.tool(
      name: "serena_layout_explain",
      description: "Explain computed layout constraints, flex delta, and final rect for a node.",
      properties: [
        "key": Self.prop("string", "Stable .id(...) key of the target node."),
        "nodeID": Self.prop("string", "Numeric uint64 NodeID string of the target node."),
      ]
    ),
    Self.tool(
      name: "serena_pick_pixel",
      description: "Hit-test rendered view nodes covering logical coordinates (x, y).",
      properties: [
        "x": Self.prop("number", "Non-negative logical X coordinate."),
        "y": Self.prop("number", "Non-negative logical Y coordinate."),
      ],
      required: ["x", "y"]
    ),
    Self.tool(
      name: "serena_perf_metrics",
      description: "Read live frame-timing percentiles, GPU backend telemetry, and process RSS.",
      properties: [
        "recentLimit": Self.prop("integer", "Recent frame sample count (0...120)."),
        "reset": Self.prop("boolean", "Reset rolling profiler ring after snapshot."),
      ]
    ),
  ]

  private static func tool(
    name: String,
    description: String,
    properties: [String: JSONValue],
    required: [String] = []
  ) -> JSONValue {
    var schema: [String: JSONValue] = [
      "type": .string("object"),
      "properties": .object(properties),
      "additionalProperties": .bool(false),
    ]
    if !required.isEmpty {
      schema["required"] = .array(required.map { .string($0) })
    }
    return .object([
      "name": .string(name),
      "description": .string(description),
      "inputSchema": .object(schema),
    ])
  }

  private static func prop(
    _ type: String,
    _ description: String,
    enumValues: [String]? = nil
  ) -> JSONValue {
    var dict: [String: JSONValue] = [
      "type": .string(type),
      "description": .string(description),
    ]
    if let enumValues {
      dict["enum"] = .array(enumValues.map { .string($0) })
    }
    return .object(dict)
  }
}
