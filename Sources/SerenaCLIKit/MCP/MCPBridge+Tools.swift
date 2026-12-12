internal import SerenaInspector

/// Structured MCP tool schema catalog mapping all 23 tools to live `SerenaInspector` RPC methods
/// and offline workspace dev-session tools, with full MCP tool annotations.
internal enum MCPToolCatalog {
  internal struct Annotations: Sendable {
    let readOnly: Bool
    let idempotent: Bool
    let destructive: Bool
    let openWorld: Bool

    static let readOnly = Self(
      readOnly: true, idempotent: true, destructive: false, openWorld: false
    )
    static let idempotentWrite = Self(
      readOnly: false, idempotent: true, destructive: false, openWorld: false
    )
    static let mutating = Self(
      readOnly: false, idempotent: false, destructive: false, openWorld: false
    )

    var json: JSONValue {
      .object([
        "readOnlyHint": .bool(readOnly),
        "idempotentHint": .bool(idempotent),
        "destructiveHint": .bool(destructive),
        "openWorldHint": .bool(openWorld),
      ])
    }
  }

  private static let methodByTool: [String: String] = [
    "serena_ping": "inspector.ping",
    "serena_tree_dump": "tree.dump",
    "serena_capture_png": "capture.png",
    "serena_action_invoke": "action.invoke",
    "serena_input_dispatch": "input.dispatch",
    "serena_knob_list": "knob.list",
    "serena_knob_set": "knob.set",
    "serena_layout_explain": "layout.explain",
    "serena_pick_pixel": "pick.pixel",
    "serena_perf_metrics": "perf.metrics",
    "serena_motion_inspect": "motion.inspect",
    "serena_trace_export": "trace.export",
    "serena_a11y_audit": "a11y.audit",
    "serena_pixel_diff": "pixel.diff",
    "serena_layout_overlay": "layout.overlay",
    "serena_capture_strip": "capture.strip",
    "serena_tokens_patch": "tokens.patch",
    "serena_theme_set": "theme.set",
    "serena_window_resize": "window.resize",
    "serena_scene_list": "scene.list",
    "serena_scene_switch": "scene.switch",
  ]

  private static let localTools: Set<String> = [
    "serena_dev_status",
    "serena_dev_logs",
  ]

  internal static func inspectorMethod(for toolName: String) -> String? {
    Self.methodByTool[toolName]
  }

  internal static func isLocalDevTool(_ toolName: String) -> Bool {
    Self.localTools.contains(toolName)
  }

  /// Base64 image field key to extract as a native MCP `type: "image"` content block.
  internal static func multimodalImageKey(for toolName: String) -> String? {
    switch toolName {
    case "serena_capture_png": return "data"
    case "serena_layout_overlay": return "pngBase64"
    case "serena_capture_strip": return "pngBase64"
    case "serena_pixel_diff": return "diffPngBase64"
    default: return nil
    }
  }

  internal static let allToolsJSON: [JSONValue] =
    Self.inspectionTools + Self.interactionTools + Self.visualAndAuditTools + Self.stateAndDevTools
}

extension MCPToolCatalog {
  private static let inspectionTools: [JSONValue] = [
    Self.tool(
      name: "serena_ping",
      description: "Check live inspector connectivity, viewport size, scale, and frame count.",
      properties: [:],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_tree_dump",
      description: "Dump the live semantic tree with windowID, semanticRevision, and pending state."
        + " Pass semanticRevision as expectedRevision to serena_action_invoke.",
      properties: [
        "includeProvenance": Self.prop(
          "boolean",
          "Include #fileID:#line provenance (default: true)."
        ),
        "includeBounds": Self.prop("boolean", "Include computed layout rects (default: true)."),
      ],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_layout_explain",
      description: "Explain computed layout constraints, flex delta, and final rect for a node.",
      properties: [
        "key": Self.prop("string", "Stable .id(...) key of the target node."),
        "nodeID": Self.prop("string", "Numeric uint64 NodeID string of the target node."),
      ],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_pick_pixel",
      description: "Hit-test rendered view nodes covering logical coordinates (x, y).",
      properties: [
        "x": Self.prop("number", "Non-negative logical X coordinate."),
        "y": Self.prop("number", "Non-negative logical Y coordinate."),
      ],
      required: ["x", "y"],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_perf_metrics",
      description: "Read live frame-timing percentiles, GPU backend telemetry, and process RSS.",
      properties: [
        "recentLimit": Self.prop("integer", "Recent frame sample count (0...120)."),
        "reset": Self.prop("boolean", "Reset rolling profiler ring after snapshot."),
      ],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_motion_inspect",
      description: "Inspect active animations, mounted/exiting motion nodes, and hitch status.",
      properties: [
        "key": Self.prop("string", "Optional .id(...) key of a node to inspect."),
        "nodeID": Self.prop("string", "Optional uint64 NodeID string of a node to inspect."),
      ],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_trace_export",
      description: "Export recorded motion-lint trace frames as JSONL.",
      properties: [:],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_knob_list",
      description: "List all registered live inspector knob entries, values, and bounds.",
      properties: [:],
      annotations: .readOnly
    ),
  ]

  private static let interactionTools: [JSONValue] = [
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
        "expectedRevision": Self.prop(
          "string",
          "Opaque semanticRevision from serena_tree_dump. Rejects stale windows or pending changes;"
            + " refresh the tree and verify the target before retrying."
        ),
        "value": Self.prop("string", "Replacement text value when action is 'setValue'."),
        "commit": Self.prop("boolean", "Commit and render immediately (default: true)."),
        "recordTrace": Self.prop("boolean", "Record motion trace frame on commit."),
      ],
      required: ["action"],
      annotations: .mutating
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
      required: ["kind"],
      annotations: .mutating
    ),
    Self.tool(
      name: "serena_knob_set",
      description: "Update a live inspector knob value by identifier.",
      properties: [
        "id": Self.prop("string", "Registered knob identifier."),
        "value": .object(["description": .string("New knob value (number, boolean, or string).")]),
        "commit": Self.prop("boolean", "Commit and render immediately (default: false)."),
      ],
      required: ["id", "value"],
      annotations: .idempotentWrite
    ),
  ]

  private static let visualAndAuditTools: [JSONValue] = [
    Self.tool(
      name: "serena_capture_png",
      description: "Capture the live framebuffer as a native PNG image block plus metadata.",
      properties: [
        "flush": Self.prop("boolean", "Commit and render pending updates before capture.")
      ],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_layout_overlay",
      description: "Render colored layout bounding boxes over the live framebuffer as a PNG image.",
      properties: [
        "flush": Self.prop("boolean", "Commit and render pending updates before capture.")
      ],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_pixel_diff",
      description: "Compare live framebuffer against a baseline PNG and return diff + PSNR.",
      properties: [
        "baselineBase64": Self.prop("string", "Base64-encoded baseline PNG image."),
        "baselinePath": Self.prop("string", "Filesystem path to a baseline PNG file (<= 32 MiB)."),
        "channelTolerance": Self.prop("integer", "Allowed per-channel delta 0...255 (default: 0)."),
        "includeDiffPng": Self.prop("boolean", "Include magenta diff image (default: true)."),
        "flush": Self.prop("boolean", "Commit and render pending updates before diffing."),
      ],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_capture_strip",
      description: "Capture a horizontal multi-frame animation contact strip as a PNG image.",
      properties: [
        "frameCount": Self.prop("integer", "Frame count clamped to 1...12 (default: 4)."),
        "stepSeconds": Self.prop("number", "Virtual clock delta between frames (default: 0.05)."),
      ],
      annotations: .mutating
    ),
    Self.tool(
      name: "serena_a11y_audit",
      description: "Audit visible nodes for missing labels, duplicate keys, targets, and focus.",
      properties: [
        "minTargetSize": Self.prop("number", "Minimum interactive target size in pt (default: 24).")
      ],
      annotations: .readOnly
    ),
  ]

  private static let stateAndDevTools: [JSONValue] = [
    Self.tool(
      name: "serena_tokens_patch",
      description: "Patch live palette, radii, spacing, or scheme tokens onto the active theme.",
      properties: [
        "patch": .object([
          "type": .string("object"),
          "description": .string(
            "JSON token override object (palette, radii, spacing, colorScheme)."
          ),
        ]),
        "json": Self.prop("string", "JSON string encoding token overrides."),
      ],
      annotations: .idempotentWrite
    ),
    Self.tool(
      name: "serena_theme_set",
      description: "Switch the live application theme between light and dark modes.",
      properties: [
        "mode": Self.prop("string", "Target color scheme mode.", enumValues: ["light", "dark"]),
        "preserveOverrides": Self.prop(
          "boolean",
          "Preserve custom token overrides across mode switches (default: true)."
        ),
      ],
      required: ["mode"],
      annotations: .idempotentWrite
    ),
    Self.tool(
      name: "serena_window_resize",
      description: "Resize the live application viewport (clamped 64...8192) and re-render.",
      properties: [
        "width": Self.prop("number", "Target logical viewport width (64...8192)."),
        "height": Self.prop("number", "Target logical viewport height (64...8192)."),
      ],
      required: ["width", "height"],
      annotations: .idempotentWrite
    ),
    Self.tool(
      name: "serena_scene_list",
      description: "List registered application scenes and identify the active scene.",
      properties: [:],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_scene_switch",
      description: "Switch the live application root to another registered scene by id.",
      properties: [
        "id": Self.prop("string", "Target scene identifier from serena_scene_list.")
      ],
      required: ["id"],
      annotations: .idempotentWrite
    ),
    Self.tool(
      name: "serena_dev_status",
      description: "Read local .serena/dev-session.json status even when the app is offline.",
      properties: [
        "workspace": Self.prop("string", "Optional workspace directory path.")
      ],
      annotations: .readOnly
    ),
    Self.tool(
      name: "serena_dev_logs",
      description: "Read recent build and application log lines from .serena/dev.log.",
      properties: [
        "workspace": Self.prop("string", "Optional workspace directory path."),
        "maxLines": Self.prop("integer", "Trailing line limit (1...2000; default: 100)."),
      ],
      annotations: .readOnly
    ),
  ]

  private static func tool(
    name: String,
    description: String,
    properties: [String: JSONValue],
    required: [String] = [],
    annotations: Annotations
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
      "annotations": annotations.json,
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
