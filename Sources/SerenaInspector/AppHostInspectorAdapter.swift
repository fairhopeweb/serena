private import SerenaA11y
private import SerenaCore
private import SerenaLayout
private import SerenaRender
package import SerenaRuntime
package import SerenaUI
private import Synchronization

/// Bridges `@AppActor SerenaAppHost<Root>` and `InspectorKnobStore` to `InspectorTarget`,
/// exposing Serena's full live agent JSON-RPC 2.0 inspection and interaction surface.
@AppActor
package final class AppHostInspectorAdapter<Root: View>: InspectorTarget {
  package nonisolated static var protocolVersion: String { "1.0" }

  package let host: SerenaAppHost<Root>
  package nonisolated let knobs: InspectorKnobStore
  package let sceneController: InspectorSceneController?
  internal var activeThemeOverrides: InspectorThemeOverrides?
  private nonisolated let latestFrameStats: Mutex<FrameStats?>

  package init(
    host: SerenaAppHost<Root>,
    knobs: InspectorKnobStore = InspectorKnobStore(),
    sceneController: InspectorSceneController? = nil
  ) {
    self.host = host
    self.knobs = knobs
    self.sceneController = sceneController
    self.activeThemeOverrides = nil
    self.latestFrameStats = Mutex(nil)
  }

  /// Records external `FrameStats` so `motion.inspect` reflects frames rendered by the host loop.
  package nonisolated func recordFrameStats(_ stats: FrameStats) {
    latestFrameStats.withLock { $0 = stats }
  }

  /// Commits and renders one frame through `host` while recording its `FrameStats`.
  @discardableResult
  package func commitAndRender(
    at timestamp: Double? = nil,
    recordTrace: Bool = false
  ) async throws -> FrameStats {
    let stats = try await host.commitAndRender(at: timestamp, recordTrace: recordTrace)
    recordFrameStats(stats)
    return stats
  }

  @AppActor
  package func handle(method: String, params: JSONValue?) async throws -> JSONValue {
    switch method {
    case "inspector.ping":
      _ = try InspectorAdapterCodec.objectParams(params)
      return await handlePing()
    case "tree.dump":
      return try handleTreeDump(try InspectorAdapterCodec.objectParams(params))
    case "pick.pixel":
      return try await handlePickPixel(try InspectorAdapterCodec.objectParams(params))
    case "layout.explain":
      return try handleLayoutExplain(try InspectorAdapterCodec.objectParams(params))
    case "motion.inspect":
      return try await handleMotionInspect(try InspectorAdapterCodec.objectParams(params))
    case "knob.list":
      _ = try InspectorAdapterCodec.objectParams(params)
      return handleKnobList()
    case "knob.set":
      return try await handleKnobSet(try InspectorAdapterCodec.objectParams(params))
    case "action.invoke":
      return try await handleActionInvoke(try InspectorAdapterCodec.objectParams(params))
    case "input.dispatch":
      return try await handleInputDispatch(try InspectorAdapterCodec.objectParams(params))
    case "capture.png":
      return try await handleCapturePNG(try InspectorAdapterCodec.objectParams(params))
    case "trace.export":
      _ = try InspectorAdapterCodec.objectParams(params)
      return await handleTraceExport()
    case "perf.metrics":
      return try await handlePerfMetrics(try InspectorAdapterCodec.objectParams(params))
    case "a11y.audit":
      return try handleA11yAudit(try InspectorAdapterCodec.objectParams(params))
    case "layout.overlay":
      return try await handleLayoutOverlay(try InspectorAdapterCodec.objectParams(params))
    case "pixel.diff":
      return try await handlePixelDiff(try InspectorAdapterCodec.objectParams(params))
    case "capture.strip":
      return try await handleCaptureStrip(try InspectorAdapterCodec.objectParams(params))
    case "tokens.patch":
      return try await handleTokensPatch(try InspectorAdapterCodec.objectParams(params))
    case "theme.set":
      return try await handleThemeSet(try InspectorAdapterCodec.objectParams(params))
    case "window.resize":
      return try await handleWindowResize(try InspectorAdapterCodec.objectParams(params))
    case "scene.list":
      _ = try InspectorAdapterCodec.objectParams(params)
      return handleSceneList()
    case "scene.switch":
      return try await handleSceneSwitch(try InspectorAdapterCodec.objectParams(params))
    default:
      throw JSONRPCError.makeMethodNotFound(method)
    }
  }
}

extension AppHostInspectorAdapter {
  private func handlePing() async -> JSONValue {
    let viewport = host.environment.viewportSize
    let scale = Double(host.scale)
    let needsCommit = host.needsCommit
    let frameCount = await host.pipeline.renderedFrameCount
    return .object([
      "version": .string(Self.protocolVersion),
      "viewport": .object([
        "width": .double(Double(viewport.x)),
        "height": .double(Double(viewport.y)),
      ]),
      "scale": .double(scale),
      "frameCount": .int(Int64(clamping: frameCount)),
      "needsCommit": .bool(needsCommit),
    ])
  }

  private func handleTreeDump(_ args: [String: JSONValue]) throws -> JSONValue {
    let params = try InspectorRequestPayloads.decode(
      InspectorRequestPayloads.TreeDump.self, from: args
    )
    return InspectorAdapterCodec.encodeSemanticTree(
      host.semanticTree, revision: InspectorTreeRevision(host),
      includeProvenance: params.includeProvenance ?? true,
      includeBounds: params.includeBounds ?? true
    )
  }

  private func handlePickPixel(_ args: [String: JSONValue]) async throws -> JSONValue {
    let params = try InspectorRequestPayloads.decode(
      InspectorRequestPayloads.PickPixel.self, from: args
    )
    let result = await host.pick(at: try params.validatedPoint())
    let encodedHits: [JSONValue] = result.hits.map { hit in
      .object([
        "nodeID": .string(String(hit.nodeID.rawValue)),
        "key": hit.key.map { .string($0) } ?? .null,
        "role": .string(hit.role),
        "label": hit.label.map { .string($0) } ?? .null,
        "rect": InspectorAdapterCodec.encodeRect(hit.rect),
        "instanceRange": .object([
          "start": .int(Int64(hit.instanceIndices.lowerBound)),
          "end": .int(Int64(hit.instanceIndices.upperBound)),
        ]),
        "provenance": .string(hit.provenance.description),
      ])
    }
    return .object([
      "point": .object([
        "x": .double(Double(result.point.x)),
        "y": .double(Double(result.point.y)),
      ]),
      "hits": .array(encodedHits),
    ])
  }

  private func handleLayoutExplain(_ args: [String: JSONValue]) throws -> JSONValue {
    let resolvedID = try resolveNodeID(from: args)
    guard let explanation = host.explainLayout(nodeID: resolvedID) else {
      throw JSONRPCError.makeInvalidParams(
        "No layout explanation for nodeID \(resolvedID.rawValue)"
      )
    }
    return .object([
      "nodeID": .string(String(resolvedID.rawValue)),
      "layoutNodeID": .int(Int64(explanation.nodeID.rawValue)),
      "display": .string(InspectorAdapterCodec.displayModeName(explanation.display)),
      "availableWidth": explanation.availableWidth.map { .double(Double($0)) } ?? .null,
      "availableHeight": explanation.availableHeight.map { .double(Double($0)) } ?? .null,
      "intrinsicSize": .object([
        "width": .double(Double(explanation.intrinsicSize.x)),
        "height": .double(Double(explanation.intrinsicSize.y)),
      ]),
      "clampedByMinMax": .bool(explanation.clampedByMinMax),
      "flexDelta": .double(Double(explanation.flexDelta)),
      "finalRect": InspectorAdapterCodec.encodeRect(explanation.finalRect),
      "reason": .string(explanation.reason),
    ])
  }

  private func handleMotionInspect(_ args: [String: JSONValue]) async throws -> JSONValue {
    let hasKey = args["key"].map { !$0.isNull } ?? false
    let hasNodeID = args["nodeID"].map { !$0.isNull } ?? false
    let targetNodeID: NodeID? = (hasKey || hasNodeID) ? try resolveNodeID(from: args) : nil

    let pipeline = host.pipeline
    let snapshot = await InspectorAdapterCodec.inspectMotion(
      on: pipeline,
      targetNodeID: targetNodeID
    )
    let latestStats = latestFrameStats.withLock { $0 }
    let activeAnimations = latestStats?.activeAnimations ?? snapshot.exitingCount
    var payload: [String: JSONValue] = [
      "mountedMotionNodes": .int(Int64(snapshot.mountedCount)),
      "exitingMotionNodes": .int(Int64(snapshot.exitingCount)),
      "activeAnimations": .int(Int64(activeAnimations)),
      "renderedFrameCount": .int(Int64(clamping: snapshot.renderedFrameCount)),
      "lastCommitID": .int(Int64(clamping: snapshot.lastCommitID)),
      "traceFrameCount": .int(Int64(snapshot.traceFrameCount)),
      "traceHasHitch": .bool(snapshot.traceHasHitch),
      "latestFrame": latestStats.map(InspectorAdapterCodec.encodeFrameStats) ?? .null,
    ]
    if targetNodeID != nil {
      payload["node"] = snapshot.nodeJSON ?? .null
    }
    return .object(payload)
  }

  private func handleKnobList() -> JSONValue {
    let entries = knobs.list().map { $0.toJSON() }
    return .object(["knobs": .array(entries)])
  }

  private func handleKnobSet(_ args: [String: JSONValue]) async throws -> JSONValue {
    guard let id = args["id"]?.stringValue, !id.isEmpty else {
      throw JSONRPCError.makeInvalidParams("Parameter 'id' must be a non-empty string")
    }
    guard let incomingValue = args["value"], !incomingValue.isNull else {
      throw JSONRPCError.makeInvalidParams("Parameter 'value' is required")
    }
    let shouldCommit = try InspectorAdapterCodec.optionalBool(args, key: "commit", default: false)
    let updated = try knobs.set(id: id, jsonValue: incomingValue)
    host.invalidateAllSubtrees()
    if shouldCommit {
      let stats = try await host.commitAndRender(recordTrace: false)
      recordFrameStats(stats)
    }
    return .object([
      "knob": updated.toJSON(),
      "needsCommit": .bool(host.needsCommit),
    ])
  }

  private func handleActionInvoke(_ args: [String: JSONValue]) async throws -> JSONValue {
    guard let actionName = args["action"]?.stringValue else {
      throw JSONRPCError.makeInvalidParams("Parameter 'action' must be a string")
    }
    let action = try InspectorAdapterCodec.parseSemanticAction(actionName)
    let value = try InspectorAdapterCodec.optionalString(args, key: "value")
    if action == .setValue && value == nil {
      throw JSONRPCError.makeInvalidParams("Action 'setValue' requires string parameter 'value'")
    }
    let shouldCommit = try InspectorAdapterCodec.optionalBool(args, key: "commit", default: true)
    let recordTrace = try InspectorAdapterCodec.optionalBool(
      args,
      key: "recordTrace",
      default: false
    )
    // Reject a stale tree before resolving even a vanished key. No suspension until dispatch.
    try InspectorTreeRevision(host).validate(args["expectedRevision"])
    let resolvedID = try resolveNodeID(from: args)
    let invoked = host.invokeSemanticAction(action, on: resolvedID, value: value)
    if invoked && shouldCommit {
      let stats = try await host.commitAndRender(recordTrace: recordTrace)
      recordFrameStats(stats)
    }
    return .object([
      "invoked": .bool(invoked),
      "nodeID": .string(String(resolvedID.rawValue)),
      "action": .string(action.jsonName),
      "needsCommit": .bool(host.needsCommit),
    ])
  }

  private func handleInputDispatch(_ args: [String: JSONValue]) async throws -> JSONValue {
    guard let kind = args["kind"]?.stringValue else {
      throw JSONRPCError.makeInvalidParams("Parameter 'kind' must be a string")
    }
    let modifiers = try InspectorAdapterCodec.parseModifiers(args["modifiers"])
    let timestamp = try InspectorAdapterCodec.optionalFiniteDouble(args, key: "timestamp")
    let shouldCommit = try InspectorAdapterCodec.optionalBool(args, key: "commit", default: true)
    let recordTrace = try InspectorAdapterCodec.optionalBool(
      args,
      key: "recordTrace",
      default: false
    )

    let events = try InspectorAdapterCodec.buildHostEvents(
      kind: kind,
      args: args,
      modifiers: modifiers,
      timestamp: timestamp ?? 0.0
    )
    for event in events {
      try await host.dispatch(event, at: timestamp)
    }
    if shouldCommit && host.needsCommit {
      let stats = try await host.commitAndRender(at: timestamp, recordTrace: recordTrace)
      recordFrameStats(stats)
    }
    return .object([
      "dispatched": .bool(true),
      "kind": .string(kind),
      "eventCount": .int(Int64(events.count)),
      "needsCommit": .bool(host.needsCommit),
    ])
  }

  private func handleCapturePNG(_ args: [String: JSONValue]) async throws -> JSONValue {
    let params = try InspectorRequestPayloads.decode(
      InspectorRequestPayloads.Flush.self, from: args
    )
    let flush = params.flush ?? true
    let renderedFrames = await host.pipeline.renderedFrameCount
    if flush && (host.needsCommit || renderedFrames == 0) {
      let stats = try await host.commitAndRender(recordTrace: false)
      recordFrameStats(stats)
    }
    let pngBytes = try await host.capturePNG()
    let framebuffer = await host.pipeline.framebuffer()
    let encoded = Base64Codec.encode(pngBytes)
    return .object([
      "format": .string("png"),
      "encoding": .string("base64"),
      "width": .int(Int64(framebuffer.width)),
      "height": .int(Int64(framebuffer.height)),
      "byteCount": .int(Int64(pngBytes.count)),
      "data": .string(encoded),
    ])
  }

  private func handleTraceExport() async -> JSONValue {
    let (jsonl, frameCount) = await InspectorAdapterCodec.exportTrace(on: host.pipeline)
    return .object([
      "format": .string("jsonl"),
      "frameCount": .int(Int64(frameCount)),
      "jsonl": .string(jsonl),
    ])
  }

  private func resolveNodeID(from args: [String: JSONValue]) throws -> NodeID {
    if let rawKey = args["key"], !rawKey.isNull {
      guard let key = rawKey.stringValue, !key.isEmpty else {
        throw JSONRPCError.makeInvalidParams("Parameter 'key' must be a non-empty string")
      }
      guard let nodeID = host.nodeID(forKey: key) else {
        throw JSONRPCError.makeInvalidParams("Unknown node key: \(key)")
      }
      return nodeID
    }
    if let rawID = args["nodeID"], !rawID.isNull {
      if let str = rawID.stringValue, let parsed = UInt64(str) {
        return NodeID(parsed)
      }
      if let intVal = rawID.intValue {
        guard intVal >= 0 else {
          throw JSONRPCError.makeInvalidParams("Parameter 'nodeID' must be non-negative")
        }
        return NodeID(UInt64(intVal))
      }
      throw JSONRPCError.makeInvalidParams(
        "Parameter 'nodeID' must be a non-negative uint64 string or integer"
      )
    }
    throw JSONRPCError.makeInvalidParams("Expected parameter 'key' or 'nodeID'")
  }
}
