internal import SerenaInspector

/// MCP `resources/*` and `prompts/*` handlers for `MCPServerBridge`.
internal enum MCPResourcesAndPrompts {
  internal static let resourceDefinitions: [JSONValue] = [
    .object([
      "uri": .string("serena://tree"),
      "name": .string("Live Semantic Tree"),
      "description": .string(
        "Current semantic, accessibility, layout, and source-provenance view tree."
      ),
      "mimeType": .string("application/json"),
    ]),
    .object([
      "uri": .string("serena://tokens"),
      "name": .string("Workspace Design Tokens"),
      "description": .string("Workspace tokens.json palette, radii, and spacing overrides."),
      "mimeType": .string("application/json"),
    ]),
    .object([
      "uri": .string("serena://dev/session"),
      "name": .string("Dev Session Metadata"),
      "description": .string(
        "Active .serena/dev-session.json inspector endpoint, build status, and log metadata."
      ),
      "mimeType": .string("application/json"),
    ]),
    .object([
      "uri": .string("serena://docs/llms"),
      "name": .string("Serena LLMs Quick Reference"),
      "description": .string(
        "Workspace llms.txt or built-in Swift \(SerenaCLIInfo.minimumSwiftVersion)+ and MCP guide."
      ),
      "mimeType": .string("text/markdown"),
    ]),
  ]

  internal static let promptDefinitions: [JSONValue] = [
    .object([
      "name": .string("visual-qa-review"),
      "description": .string(
        "Capture the live UI and layout overlay, audit accessibility, and report visual defects."
      ),
      "arguments": .array([
        .object([
          "name": .string("focusArea"),
          "description": .string("Optional area or view component to prioritize."),
          "required": .bool(false),
        ])
      ]),
    ]),
    .object([
      "name": .string("a11y-audit-fix"),
      "description": .string(
        "Run serena_a11y_audit, inspect flagged nodes, and propose concrete accessibility fixes."
      ),
      "arguments": .array([
        .object([
          "name": .string("scene"),
          "description": .string("Optional scene identifier to switch to before auditing."),
          "required": .bool(false),
        ])
      ]),
    ]),
    .object([
      "name": .string("motion-hitch-check"),
      "description": .string(
        "Capture an animation strip, inspect motion tracks and frame metrics, and diagnose hitches."
      ),
      "arguments": .array([
        .object([
          "name": .string("interaction"),
          "description": .string("Optional user interaction to trigger before capturing."),
          "required": .bool(false),
        ])
      ]),
    ]),
  ]

  internal static func handleResourcesList(id: JSONRPCID, params: JSONValue?) -> String {
    if let params, !params.isNull, params.objectValue == nil {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("resources/list params must be a JSON object")
      ).encode()
    }
    return JSONRPCResponse.success(
      id: id,
      result: .object(["resources": .array(Self.resourceDefinitions)])
    ).encode()
  }

  internal static func handleResourcesRead(
    id: JSONRPCID,
    params: JSONValue?,
    client: any MCPInspectorTransport,
    workspacePath: String
  ) async -> String {
    guard let dict = params?.objectValue,
      let uri = dict["uri"]?.stringValue,
      !uri.isEmpty
    else {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("resources/read requires non-empty string 'uri'")
      ).encode()
    }

    switch uri {
    case "serena://tree":
      return await Self.readLiveTree(id: id, uri: uri, client: client)
    case "serena://tokens":
      return Self.readTokensResource(id: id, uri: uri, workspacePath: workspacePath)
    case "serena://dev/session":
      return Self.readDevSessionResource(id: id, uri: uri, workspacePath: workspacePath)
    case "serena://docs/llms":
      return Self.readDocsResource(id: id, uri: uri, workspacePath: workspacePath)
    default:
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("Unknown resource URI '\(uri)'")
      ).encode()
    }
  }

  internal static func handlePromptsList(id: JSONRPCID, params: JSONValue?) -> String {
    if let params, !params.isNull, params.objectValue == nil {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("prompts/list params must be a JSON object")
      ).encode()
    }
    return JSONRPCResponse.success(
      id: id,
      result: .object(["prompts": .array(Self.promptDefinitions)])
    ).encode()
  }

  internal static func handlePromptsGet(id: JSONRPCID, params: JSONValue?) -> String {
    guard let dict = params?.objectValue,
      let name = dict["name"]?.stringValue,
      !name.isEmpty
    else {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("prompts/get requires non-empty string 'name'")
      ).encode()
    }
    let args: [String: JSONValue]
    if let rawArgs = dict["arguments"], !rawArgs.isNull {
      guard let obj = rawArgs.objectValue else {
        return JSONRPCResponse.failure(
          id: id,
          error: .makeInvalidParams("prompts/get 'arguments' must be a JSON object")
        ).encode()
      }
      args = obj
    } else {
      args = [:]
    }
    guard let (description, text) = Self.resolvePromptContent(name: name, args: args) else {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("Unknown prompt '\(name)'")
      ).encode()
    }
    return Self.promptResponse(id: id, description: description, text: text)
  }
}

extension MCPResourcesAndPrompts {
  private static func resolvePromptContent(
    name: String,
    args: [String: JSONValue]
  ) -> (description: String, text: String)? {
    switch name {
    case "visual-qa-review":
      let focus = args["focusArea"]?.stringValue
      let suffix = focus.map { " Pay particular attention to: \($0)." } ?? ""
      return (
        "Visual QA and layout verification workflow for a live Serena app.",
        "Perform a visual QA review of the running Serena app:\n"
          + "1. Call serena_capture_png and serena_layout_overlay to inspect rendered pixels and "
          + "bounding boxes.\n"
          + "2. Call serena_a11y_audit to check labels, hit targets, duplicate keys, and focus.\n"
          + "3. Toggle serena_theme_set between 'light' and 'dark' and verify contrast/clipping.\n"
          + "4. Summarize concrete visual or layout defects with node keys and coordinates."
          + suffix
      )
    case "a11y-audit-fix":
      let scene = args["scene"]?.stringValue
      let switchStep =
        scene.map { "0. Call serena_scene_switch with id='\($0)' first.\n" } ?? ""
      return (
        "Automated Serena accessibility audit and remediation workflow.",
        "Audit and fix accessibility issues in the running Serena app:\n"
          + switchStep
          + "1. Call serena_a11y_audit to list all missing labels, duplicate keys, small targets, "
          + "and invalid focus states.\n"
          + "2. Call serena_tree_dump with includeProvenance=true to locate exact #fileID:#line "
          + "definitions.\n"
          + "3. Propose concrete Swift edits (.accessibilityLabel, unique .id, >=24pt targets) "
          + "and re-run serena_a11y_audit until errorCount == 0."
      )
    case "motion-hitch-check":
      let interaction = args["interaction"]?.stringValue
      let trigger =
        interaction.map {
          " Trigger interaction '\($0)' first via serena_action_invoke or "
            + "serena_input_dispatch.\n"
        } ?? "\n"
      return (
        "Motion smoothness and frame-pacing hitch diagnostic workflow.",
        "Inspect animation continuity and frame pacing in the running Serena app:"
          + trigger
          + "1. Call serena_capture_strip to visually inspect frame-by-frame motion progression.\n"
          + "2. Call serena_motion_inspect and serena_perf_metrics (recentLimit=30) to inspect "
          + "active tracks, p95TotalMs, and traceHasHitch.\n"
          + "3. Call serena_trace_export if hitches appear and diagnose the offending animation "
          + "or layout stall."
      )
    default:
      return nil
    }
  }

  private static func readLiveTree(
    id: JSONRPCID,
    uri: String,
    client: any MCPInspectorTransport
  ) async -> String {
    do {
      let tree = try await client.call(method: "tree.dump", params: .object([:]))
      return Self.resourceTextResponse(
        id: id,
        uri: uri,
        mimeType: "application/json",
        text: tree.encode(pretty: true)
      )
    } catch let rpcError as JSONRPCError {
      return JSONRPCResponse.failure(id: id, error: rpcError).encode()
    } catch {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInternalError("Failed to read live tree: \(error)")
      ).encode()
    }
  }

  private static func readTokensResource(
    id: JSONRPCID,
    uri: String,
    workspacePath: String
  ) -> String {
    let searchRoot =
      MCPDiscovery.discoverDevSession(startingAt: workspacePath)?.workspaceRoot ?? workspacePath
    if let path = MCPDiscovery.discoverFileUpward(
      relativePath: "tokens.json", startingAt: searchRoot
    ) {
      let parentDir = PackageFileSystem.parentDirectory(of: path)
      if let text = MCPDiscovery.readBoundedUTF8(at: path, withinDirectory: parentDir) {
        return Self.resourceTextResponse(id: id, uri: uri, mimeType: "application/json", text: text)
      }
    }
    return Self.resourceTextResponse(id: id, uri: uri, mimeType: "application/json", text: "{}\n")
  }

  private static func readDevSessionResource(
    id: JSONRPCID,
    uri: String,
    workspacePath: String
  ) -> String {
    if let discovered = MCPDiscovery.discoverDevSession(startingAt: workspacePath) {
      let serenaDir = DevRunner.serenaStateDirectory(forPackagePath: discovered.workspaceRoot)
      if let text = MCPDiscovery.readBoundedUTF8(
        at: discovered.sessionFilePath,
        withinDirectory: serenaDir,
        maxBytes: DevRunner.maxDevSessionBytes,
        noFollow: true
      ) {
        return Self.resourceTextResponse(id: id, uri: uri, mimeType: "application/json", text: text)
      }
    }
    let offline: JSONValue = .object([
      "active": .bool(false),
      "workspacePath": .string(workspacePath),
    ])
    return Self.resourceTextResponse(
      id: id,
      uri: uri,
      mimeType: "application/json",
      text: offline.encode(pretty: true)
    )
  }

  private static func readDocsResource(
    id: JSONRPCID,
    uri: String,
    workspacePath: String
  ) -> String {
    if let path = MCPDiscovery.discoverFileUpward(
      relativePath: "llms.txt", startingAt: workspacePath
    ) {
      let parentDir = PackageFileSystem.parentDirectory(of: path)
      if let text = MCPDiscovery.readBoundedUTF8(at: path, withinDirectory: parentDir) {
        return Self.resourceTextResponse(id: id, uri: uri, mimeType: "text/markdown", text: text)
      }
    }
    let fallback = [
      "# Serena Quick Reference",
      "",
      "- Actors: UI state/@Observable run on @AppActor; GPU submission runs on @RenderActor.",
      "- App Entry: Conform to ToolingApp for CLI flags, --inspector-sock, and --inspector-tcp.",
      "- Agent Hooks: Attach stable .id(...) keys and .accessibilityLabel(...) to controls.",
      "- MCP Loop: serena_capture_png, serena_layout_overlay, serena_a11y_audit,",
      "  serena_pixel_diff, serena_tokens_patch, serena_theme_set, serena_window_resize,",
      "  serena_scene_list/switch, serena_dev_status, and serena_dev_logs.",
    ].joined(separator: "\n")
    return Self.resourceTextResponse(id: id, uri: uri, mimeType: "text/markdown", text: fallback)
  }

  private static func resourceTextResponse(
    id: JSONRPCID,
    uri: String,
    mimeType: String,
    text: String
  ) -> String {
    JSONRPCResponse.success(
      id: id,
      result: .object([
        "contents": .array([
          .object([
            "uri": .string(uri),
            "mimeType": .string(mimeType),
            "text": .string(text),
          ])
        ])
      ])
    ).encode()
  }

  private static func promptResponse(id: JSONRPCID, description: String, text: String) -> String {
    JSONRPCResponse.success(
      id: id,
      result: .object([
        "description": .string(description),
        "messages": .array([
          .object([
            "role": .string("user"),
            "content": .object([
              "type": .string("text"),
              "text": .string(text),
            ]),
          ])
        ]),
      ])
    ).encode()
  }
}
