internal import SerenaA11y
internal import SerenaCore
internal import SerenaHost
internal import SerenaLayout
internal import SerenaMotion
internal import SerenaRuntime

/// Non-generic JSON parameter parsing and encoding helpers for `AppHostInspectorAdapter`.
internal enum InspectorAdapterCodec {
  internal struct MotionSnapshot: Sendable {
    let mountedCount: Int
    let exitingCount: Int
    let renderedFrameCount: UInt64
    let lastCommitID: UInt64
    let traceFrameCount: Int
    let traceHasHitch: Bool
    let nodeJSON: JSONValue?
  }

  @RenderActor
  internal static func inspectMotion(
    on pipeline: RenderPipeline,
    targetNodeID: NodeID?
  ) -> MotionSnapshot {
    var nodeJSON: JSONValue?
    if let targetNodeID, let presented = pipeline.presentedNode(for: targetNodeID) {
      let phase =
        pipeline.presencePhase(for: targetNodeID).map(presencePhaseName) ?? "unknown"
      nodeJSON = .object([
        "nodeID": .string(String(targetNodeID.rawValue)),
        "phase": .string(phase),
        "rect": encodeRect(presented.rect),
        "opacity": .double(presented.opacity),
        "scale": .double(presented.scale.x),
        "scaleY": .double(presented.scale.y),
        "rotation": .double(presented.rotation),
        "blur": .double(presented.blur),
      ])
    }
    return MotionSnapshot(
      mountedCount: pipeline.mountedMotionNodeCount,
      exitingCount: pipeline.exitingMotionNodeCount,
      renderedFrameCount: pipeline.renderedFrameCount,
      lastCommitID: pipeline.lastCommitID,
      traceFrameCount: pipeline.trace.frameCount,
      traceHasHitch: pipeline.trace.hasHitch(),
      nodeJSON: nodeJSON
    )
  }

  @RenderActor
  internal static func exportTrace(on pipeline: RenderPipeline) -> (jsonl: String, frameCount: Int)
  {
    (pipeline.exportTraceJSONL(), pipeline.trace.frameCount)
  }

  internal static func objectParams(_ params: JSONValue?) throws -> [String: JSONValue] {
    guard let params, !params.isNull else { return [:] }
    guard case .object(let dict) = params else {
      throw JSONRPCError.makeInvalidParams("Params must be a JSON object")
    }
    return dict
  }

  internal static func optionalBool(
    _ args: [String: JSONValue],
    key: String,
    default defaultValue: Bool
  ) throws -> Bool {
    guard let raw = args[key], !raw.isNull else { return defaultValue }
    guard let value = raw.boolValue else {
      throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be a boolean")
    }
    return value
  }

  internal static func optionalString(
    _ args: [String: JSONValue],
    key: String
  ) throws -> String? {
    guard let raw = args[key], !raw.isNull else { return nil }
    guard let value = raw.stringValue else {
      throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be a string")
    }
    return value
  }

  internal static func optionalPositiveInt(
    _ args: [String: JSONValue],
    key: String,
    default defaultValue: Int
  ) throws -> Int {
    guard let raw = args[key], !raw.isNull else { return defaultValue }
    guard let value = raw.intValue, value > 0, value <= Int64(Int.max) else {
      throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be a positive integer")
    }
    return Int(value)
  }

  internal static func requiredFiniteFloat(
    _ args: [String: JSONValue],
    key: String,
    allowNegative: Bool = true
  ) throws -> Float {
    guard let value = args[key]?.doubleValue, value.isFinite else {
      throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be a finite number")
    }
    let converted = Float(value)
    guard converted.isFinite else {
      throw JSONRPCError.makeInvalidParams("Parameter '\(key)' overflows Float range")
    }
    if !allowNegative && converted < 0 {
      throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be non-negative")
    }
    return converted
  }

  internal static func optionalFiniteFloat(
    _ args: [String: JSONValue],
    key: String
  ) throws -> Float? {
    guard let raw = args[key], !raw.isNull else { return nil }
    guard let value = raw.doubleValue, value.isFinite else {
      throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be a finite number")
    }
    let converted = Float(value)
    guard converted.isFinite else {
      throw JSONRPCError.makeInvalidParams("Parameter '\(key)' overflows Float range")
    }
    return converted
  }

  internal static func optionalFiniteDouble(
    _ args: [String: JSONValue],
    key: String
  ) throws -> Double? {
    guard let raw = args[key], !raw.isNull else { return nil }
    guard let value = raw.doubleValue, value.isFinite else {
      throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be a finite number")
    }
    return value
  }

  internal static func encodeRect(_ rect: LayoutRect) -> JSONValue {
    .object([
      "x": .double(Self.roundLayoutFloat(rect.x)),
      "y": .double(Self.roundLayoutFloat(rect.y)),
      "width": .double(Self.roundLayoutFloat(rect.width)),
      "height": .double(Self.roundLayoutFloat(rect.height)),
    ])
  }

  internal static func roundLayoutFloat(_ value: Float) -> Double {
    guard value.isFinite else { return 0.0 }
    let rounded = (Double(value) * 1_000.0).rounded() / 1_000.0
    return rounded == 0.0 ? 0.0 : rounded
  }

  internal static func encodeFrameStats(_ stats: FrameStats) -> JSONValue {
    .object([
      "frameIndex": .int(Int64(clamping: stats.frameIndex)),
      "timestamp": .double(stats.timestamp),
      "commitID": .int(Int64(clamping: stats.commitID)),
      "instanceCount": .int(Int64(stats.instanceCount)),
      "activeAnimations": .int(Int64(stats.activeAnimations)),
      "damageRectCount": .int(Int64(stats.damageRectCount)),
      "stagedBytes": .int(Int64(stats.stagedBytes)),
      "wasWholeRedraw": .bool(stats.wasWholeRedraw),
    ])
  }

  internal static func displayModeName(_ mode: DisplayMode) -> String {
    switch mode {
    case .flex: return "flex"
    case .grid: return "grid"
    case .block: return "block"
    case .none: return "none"
    case .custom: return "custom"
    }
  }

  internal static func presencePhaseName(_ phase: PresencePhase) -> String {
    switch phase {
    case .entering: return "entering"
    case .present: return "present"
    case .exiting: return "exiting"
    }
  }

  internal static func parseSemanticAction(_ name: String) throws -> SemanticAction {
    switch name {
    case "press": return .press
    case "focus": return .focus
    case "blur": return .blur
    case "setValue", "set-value": return .setValue
    case "select": return .select
    case "scrollIntoView", "scroll-into-view": return .scrollIntoView
    case "increment": return .increment
    case "decrement": return .decrement
    case "expand": return .expand
    case "collapse": return .collapse
    case "showContextMenu", "show-context-menu": return .showContextMenu
    default:
      throw JSONRPCError.makeInvalidParams("Unsupported semantic action: \(name)")
    }
  }

  internal static func buildHostEvents(
    kind: String,
    args: [String: JSONValue],
    modifiers: KeyModifiers,
    timestamp: Double
  ) throws -> [HostEvent] {
    switch kind {
    case "click":
      return try buildClickEvents(args: args, modifiers: modifiers, timestamp: timestamp)
    case "move":
      return try buildMoveEvents(args: args, modifiers: modifiers, timestamp: timestamp)
    case "key":
      return try buildKeyEvents(args: args, modifiers: modifiers, timestamp: timestamp)
    case "scroll":
      return try buildScrollEvents(args: args, modifiers: modifiers, timestamp: timestamp)
    default:
      throw JSONRPCError.makeInvalidParams("Unsupported input kind: \(kind)")
    }
  }

  internal static func parseModifiers(_ value: JSONValue?) throws -> KeyModifiers {
    guard let value, !value.isNull else { return [] }
    guard let array = value.arrayValue else {
      throw JSONRPCError.makeInvalidParams("Parameter 'modifiers' must be an array of strings")
    }
    var result: KeyModifiers = []
    for item in array {
      guard let name = item.stringValue else {
        throw JSONRPCError.makeInvalidParams("Modifier entries must be strings")
      }
      switch name.lowercased() {
      case "shift": result.insert(.shift)
      case "control", "ctrl": result.insert(.control)
      case "alt", "option": result.insert(.alt)
      case "meta", "cmd", "command", "super": result.insert(.meta)
      case "capslock": result.insert(.capsLock)
      default:
        throw JSONRPCError.makeInvalidParams("Unknown modifier: \(name)")
      }
    }
    return result
  }
}

extension InspectorAdapterCodec {
  private static func buildClickEvents(
    args: [String: JSONValue],
    modifiers: KeyModifiers,
    timestamp: Double
  ) throws -> [HostEvent] {
    let x = try requiredFiniteFloat(args, key: "x")
    let y = try requiredFiniteFloat(args, key: "y")
    let buttonName = try optionalString(args, key: "button")
    let button = try parsePointerButton(buttonName)
    let clicks = try optionalPositiveInt(args, key: "clickCount", default: 1)
    let pos = SIMD2(x, y)
    return [
      .pointer(
        PointerEvent(
          position: pos,
          button: button,
          phase: .down,
          clickCount: clicks,
          modifiers: modifiers,
          timestamp: timestamp
        )
      ),
      .pointer(
        PointerEvent(
          position: pos,
          button: button,
          phase: .up,
          clickCount: clicks,
          modifiers: modifiers,
          timestamp: timestamp
        )
      ),
    ]
  }

  private static func buildMoveEvents(
    args: [String: JSONValue],
    modifiers: KeyModifiers,
    timestamp: Double
  ) throws -> [HostEvent] {
    let x = try requiredFiniteFloat(args, key: "x")
    let y = try requiredFiniteFloat(args, key: "y")
    let phaseName = try optionalString(args, key: "phase")
    let phase = try parsePointerPhase(phaseName)
    let buttonName = try optionalString(args, key: "button")
    let button = try buttonName.map { try parsePointerButton($0) }
    return [
      .pointer(
        PointerEvent(
          position: SIMD2(x, y),
          button: button,
          phase: phase,
          modifiers: modifiers,
          timestamp: timestamp
        )
      )
    ]
  }

  private static func buildKeyEvents(
    args: [String: JSONValue],
    modifiers: KeyModifiers,
    timestamp: Double
  ) throws -> [HostEvent] {
    let text = try optionalString(args, key: "text")
    let codeName = try optionalString(args, key: "code")
    guard text != nil || codeName != nil else {
      throw JSONRPCError.makeInvalidParams("Key input requires 'code' or 'text'")
    }
    let code = try codeName.map(parseKeyCode) ?? .unknown
    let isDown = try optionalBool(args, key: "isDown", default: true)
    let isRepeat = try optionalBool(args, key: "isRepeat", default: false)
    return [
      .key(
        KeyEvent(
          code: code,
          text: text,
          modifiers: modifiers,
          isRepeat: isRepeat,
          isDown: isDown,
          timestamp: timestamp
        )
      )
    ]
  }

  private static func buildScrollEvents(
    args: [String: JSONValue],
    modifiers: KeyModifiers,
    timestamp: Double
  ) throws -> [HostEvent] {
    let x = try requiredFiniteFloat(args, key: "x")
    let y = try requiredFiniteFloat(args, key: "y")
    let dx = try optionalFiniteFloat(args, key: "deltaX") ?? 0.0
    let dy = try optionalFiniteFloat(args, key: "deltaY") ?? 0.0
    let phaseName = try optionalString(args, key: "phase")
    let phase = try parseScrollPhase(phaseName)
    return [
      .scroll(
        ScrollEvent(
          position: SIMD2(x, y),
          delta: SIMD2(dx, dy),
          phase: phase,
          modifiers: modifiers,
          timestamp: timestamp
        )
      )
    ]
  }

  private static func parsePointerButton(_ name: String?) throws -> PointerButton {
    guard let name else { return .primary }
    switch name.lowercased() {
    case "primary", "left": return .primary
    case "secondary", "right": return .secondary
    case "auxiliary", "middle": return .auxiliary
    case "back": return .back
    case "forward": return .forward
    default:
      throw JSONRPCError.makeInvalidParams("Unknown pointer button: \(name)")
    }
  }

  private static func parsePointerPhase(_ name: String?) throws -> PointerPhase {
    guard let name else { return .moved }
    switch name.lowercased() {
    case "moved", "move": return .moved
    case "down": return .down
    case "up": return .up
    case "entered", "enter": return .entered
    case "exited", "exit": return .exited
    case "cancelled", "cancel": return .cancelled
    default:
      throw JSONRPCError.makeInvalidParams("Unknown pointer phase: \(name)")
    }
  }

  private static func parseScrollPhase(_ name: String?) throws -> ScrollPhase {
    guard let name else { return .changed }
    switch name.lowercased() {
    case "maybegin", "may-begin": return .mayBegin
    case "began": return .began
    case "changed": return .changed
    case "ended": return .ended
    case "momentum": return .momentum
    case "cancelled": return .cancelled
    case "discrete": return .discrete
    default:
      throw JSONRPCError.makeInvalidParams("Unknown scroll phase: \(name)")
    }
  }

  private static let keyCodeTable: [String: KeyCode] = [
    "a": .a, "b": .b, "c": .c, "d": .d, "e": .e, "f": .f, "g": .g, "h": .h,
    "i": .i, "j": .j, "k": .k, "l": .l, "m": .m, "n": .n, "o": .o, "p": .p,
    "q": .q, "r": .r, "s": .s, "t": .t, "u": .u, "v": .v, "w": .w, "x": .x,
    "y": .y, "z": .z,
    "0": .digit0, "digit0": .digit0, "1": .digit1, "digit1": .digit1,
    "2": .digit2, "digit2": .digit2, "3": .digit3, "digit3": .digit3,
    "4": .digit4, "digit4": .digit4, "5": .digit5, "digit5": .digit5,
    "6": .digit6, "digit6": .digit6, "7": .digit7, "digit7": .digit7,
    "8": .digit8, "digit8": .digit8, "9": .digit9, "digit9": .digit9,
    "enter": .enter, "return": .enter, "escape": .escape, "esc": .escape,
    "tab": .tab, "backspace": .backspace, "delete": .delete, "space": .space,
    "arrowup": .arrowUp, "up": .arrowUp, "arrowdown": .arrowDown, "down": .arrowDown,
    "arrowleft": .arrowLeft, "left": .arrowLeft, "arrowright": .arrowRight, "right": .arrowRight,
    "home": .home, "end": .end, "pageup": .pageUp, "pagedown": .pageDown,
    "f1": .f1, "f2": .f2, "f3": .f3, "f4": .f4, "f5": .f5, "f6": .f6,
    "f7": .f7, "f8": .f8, "f9": .f9, "f10": .f10, "f11": .f11, "f12": .f12,
  ]

  private static func parseKeyCode(_ name: String) throws -> KeyCode {
    guard let code = keyCodeTable[name.lowercased()] else {
      throw JSONRPCError.makeInvalidParams("Unknown key code: \(name)")
    }
    return code
  }
}

extension InspectorAdapterCodec {
  private struct SemanticEncodeFrame {
    let node: SemanticNode
    var nextChildIndex: Int
    var encodedChildren: [JSONValue]
  }

  /// Builds `JSONValue` directly from `SemanticTree` iteratively and cycle-safely without
  /// intermediate JSON string encoding or reparsing.
  internal static func encodeSemanticTree(
    _ tree: SemanticTree,
    includeProvenance: Bool,
    includeBounds: Bool
  ) -> JSONValue {
    let encodedRoot: JSONValue
    if let rootNode = tree.nodes[tree.rootID] {
      encodedRoot = encodeSemanticRoot(
        rootNode,
        in: tree,
        includeProvenance: includeProvenance,
        includeBounds: includeBounds
      )
    } else {
      encodedRoot = .null
    }
    return .object([
      "rootID": .int(Int64(clamping: tree.rootID.rawValue)),
      "focusedID": tree.focusedID.map { .int(Int64(clamping: $0.rawValue)) } ?? .null,
      "tree": encodedRoot,
    ])
  }

  private static func encodeSemanticRoot(
    _ rootNode: SemanticNode,
    in tree: SemanticTree,
    includeProvenance: Bool,
    includeBounds: Bool
  ) -> JSONValue {
    var visited: Set<SemanticNodeID> = [rootNode.id]
    var stack: [SemanticEncodeFrame] = [
      SemanticEncodeFrame(node: rootNode, nextChildIndex: 0, encodedChildren: [])
    ]

    while !stack.isEmpty {
      let top = stack.count - 1
      let parentNode = stack[top].node
      if stack[top].nextChildIndex < parentNode.children.count {
        let childID = parentNode.children[stack[top].nextChildIndex]
        stack[top].nextChildIndex += 1
        guard let childNode = tree.nodes[childID], visited.insert(childID).inserted else {
          continue
        }
        stack.append(SemanticEncodeFrame(node: childNode, nextChildIndex: 0, encodedChildren: []))
      } else {
        let finished = stack.removeLast()
        let encoded = encodeSemanticNode(
          finished.node,
          focusedID: tree.focusedID,
          includeProvenance: includeProvenance,
          includeBounds: includeBounds,
          children: finished.encodedChildren
        )
        if stack.isEmpty {
          return encoded
        }
        stack[stack.count - 1].encodedChildren.append(encoded)
      }
    }
    return .null
  }

  private static func encodeSemanticNode(
    _ node: SemanticNode,
    focusedID: SemanticNodeID?,
    includeProvenance: Bool,
    includeBounds: Bool,
    children: [JSONValue]
  ) -> JSONValue {
    var fields: [String: JSONValue] = [
      "id": .int(Int64(clamping: node.id.rawValue)),
      "role": .string(node.role.jsonName),
    ]
    if let key = node.key { fields["key"] = .string(key) }
    if let label = node.label { fields["label"] = .string(label) }
    if let value = node.value { fields["value"] = .string(value) }
    if let description = node.description { fields["description"] = .string(description) }
    if includeBounds { fields["bounds"] = encodeRect(node.bounds) }
    let effectiveStates =
      focusedID == node.id
      ? node.states.union(.focused)
      : node.states.subtracting(.focused)
    let stateLabels = effectiveStates.labels
    if !stateLabels.isEmpty {
      fields["states"] = .array(stateLabels.map(JSONValue.string))
    }
    if !node.supportedActions.isEmpty {
      fields["actions"] = .array(node.supportedActions.map { .string($0.jsonName) })
    }
    if node.liveRegion != .off {
      fields["liveRegion"] = .string(node.liveRegion.jsonName)
    }
    if let setIndex = node.setIndex { fields["setIndex"] = .int(Int64(setIndex)) }
    if let setSize = node.setSize { fields["setSize"] = .int(Int64(setSize)) }
    if let selection = node.textSelection {
      fields["textSelection"] = .object([
        "start": .int(Int64(selection.lowerBound)),
        "end": .int(Int64(selection.upperBound)),
      ])
    }
    if includeProvenance {
      fields["provenance"] = .string(node.provenance.description)
    }
    if !children.isEmpty {
      fields["children"] = .array(children)
    }
    return .object(fields)
  }
}
