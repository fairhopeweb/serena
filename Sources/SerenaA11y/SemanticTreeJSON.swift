private import SerenaCore
private import SerenaLayout

/// Pure-Swift RFC 8259 deterministic JSON encoder for `SemanticTree` and `SemanticTreeDiff`.
///
/// Shared directly by headless `--tree` CLI dumps and the Phase 4 live agent inspector with zero
/// `Foundation` dependency, deterministic field ordering, iterative cycle-safe encoding, and
/// strict RFC 8259 string escaping for all control characters `< 0x20`.
public enum SemanticTreeJSON {
  /// Encodes `tree` as a single deterministic RFC 8259 JSON object.
  public static func encode(
    _ tree: SemanticTree,
    includeProvenance: Bool = true,
    includeBounds: Bool = true
  ) -> String {
    var out = ""
    out.reserveCapacity(128 + tree.nodes.count * 128)
    out += "{\"rootID\":\(tree.rootID.rawValue),\"focusedID\":"
    if let focusedID = tree.focusedID {
      out += "\(focusedID.rawValue)"
    } else {
      out += "null"
    }
    out += ",\"tree\":"
    encodeRootIterative(
      in: tree,
      includeProvenance: includeProvenance,
      includeBounds: includeBounds,
      into: &out
    )
    out += "}"
    return out
  }

  /// Encodes a minimal `SemanticTreeDiff` as deterministic RFC 8259 JSON for live streaming.
  public static func encodeDiff(
    _ diff: SemanticTreeDiff,
    includeProvenance: Bool = true,
    includeBounds: Bool = true
  ) -> String {
    var out = ""
    out.reserveCapacity(128 + (diff.added.count + diff.updated.count) * 96)
    out += "{\"rootChanged\":\(diff.rootChanged ? "true" : "false")"
    out += ",\"newRootID\":\(diff.newRootID.rawValue)"
    out += ",\"focusChanged\":\(diff.focusChanged ? "true" : "false")"
    out += ",\"newFocusedID\":"
    out += diff.newFocusedID.map { "\($0.rawValue)" } ?? "null"
    out += ",\"added\":["
    appendFlatNodes(
      diff.added,
      focusedID: diff.newFocusedID,
      includeProvenance: includeProvenance,
      includeBounds: includeBounds,
      into: &out
    )
    out += "],\"updated\":["
    appendFlatNodes(
      diff.updated,
      focusedID: diff.newFocusedID,
      includeProvenance: includeProvenance,
      includeBounds: includeBounds,
      into: &out
    )
    out += "],\"removed\":["
    for (idx, id) in diff.removed.enumerated() {
      if idx > 0 { out += "," }
      out += "\(id.rawValue)"
    }
    out += "]}"
    return out
  }

  /// Escapes `text` as a double-quoted RFC 8259 JSON string literal, escaping all `< 0x20`
  /// control characters as well as `"`, `\`, `U+2028`, and `U+2029`.
  package static func escapeString(_ text: String) -> String {
    let hex: [Character] = [
      "0", "1", "2", "3", "4", "5", "6", "7",
      "8", "9", "a", "b", "c", "d", "e", "f",
    ]
    var escaped = "\""
    escaped.reserveCapacity(text.utf8.count + 2)
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x22:
        escaped += "\\\""
      case 0x5C:
        escaped += "\\\\"
      case 0x08:
        escaped += "\\b"
      case 0x0C:
        escaped += "\\f"
      case 0x0A:
        escaped += "\\n"
      case 0x0D:
        escaped += "\\r"
      case 0x09:
        escaped += "\\t"
      case 0x00..<0x20:
        let hi = Int((scalar.value >> 4) & 0xF)
        let lo = Int(scalar.value & 0xF)
        escaped += "\\u00\(hex[hi])\(hex[lo])"
      case 0x2028:
        escaped += "\\u2028"
      case 0x2029:
        escaped += "\\u2029"
      default:
        escaped.unicodeScalars.append(scalar)
      }
    }
    escaped += "\""
    return escaped
  }

  /// Formats a finite `Float` deterministically to at most 3 fractional digits without `-0` or NaN.
  package static func formatFloat(_ value: Float) -> String {
    guard value.isFinite else { return "0" }
    let scaled = (Double(value) * 1_000.0).rounded()
    if scaled == 0.0 { return "0" }
    let limit = Double(Int64.max / 2)
    if !scaled.isFinite || abs(scaled) >= limit {
      return "\(value)"
    }
    let total = Int64(scaled)
    let sign = total < 0 ? "-" : ""
    let magnitude = total.magnitude
    let whole = magnitude / 1_000
    var frac = magnitude % 1_000
    if frac == 0 {
      return "\(sign)\(whole)"
    }
    var width = 3
    while frac % 10 == 0 && width > 1 {
      frac /= 10
      width -= 1
    }
    var fracStr = String(frac)
    while fracStr.count < width {
      fracStr = "0" + fracStr
    }
    return "\(sign)\(whole).\(fracStr)"
  }

  private struct EncodeFrame {
    let node: SemanticNode
    var nextChildIndex: Int
    var emittedChildCount: Int
  }

  private static func encodeRootIterative(
    in tree: SemanticTree,
    includeProvenance: Bool,
    includeBounds: Bool,
    into out: inout String
  ) {
    guard let rootNode = tree.nodes[tree.rootID] else {
      out += "null"
      return
    }
    var visited: Set<SemanticNodeID> = [tree.rootID]
    var stack: [EncodeFrame] = [
      EncodeFrame(node: rootNode, nextChildIndex: 0, emittedChildCount: 0)
    ]
    out += "{"
    appendNodeFields(
      rootNode,
      focusedID: tree.focusedID,
      includeProvenance: includeProvenance,
      includeBounds: includeBounds,
      into: &out
    )

    while !stack.isEmpty {
      let topIdx = stack.count - 1
      let parentNode = stack[topIdx].node
      if stack[topIdx].nextChildIndex < parentNode.children.count {
        let childID = parentNode.children[stack[topIdx].nextChildIndex]
        stack[topIdx].nextChildIndex += 1
        guard let childNode = tree.nodes[childID], visited.insert(childID).inserted else {
          continue
        }
        out += stack[topIdx].emittedChildCount == 0 ? ",\"children\":[" : ","
        stack[topIdx].emittedChildCount += 1
        out += "{"
        appendNodeFields(
          childNode,
          focusedID: tree.focusedID,
          includeProvenance: includeProvenance,
          includeBounds: includeBounds,
          into: &out
        )
        stack.append(EncodeFrame(node: childNode, nextChildIndex: 0, emittedChildCount: 0))
      } else {
        let finished = stack.removeLast()
        if finished.emittedChildCount > 0 { out += "]" }
        out += "}"
      }
    }
  }

  private static func appendFlatNodes(
    _ nodes: [SemanticNode],
    focusedID: SemanticNodeID?,
    includeProvenance: Bool,
    includeBounds: Bool,
    into out: inout String
  ) {
    for (idx, node) in nodes.enumerated() {
      if idx > 0 { out += "," }
      out += "{"
      appendNodeFields(
        node,
        focusedID: focusedID,
        includeProvenance: includeProvenance,
        includeBounds: includeBounds,
        into: &out
      )
      if !node.children.isEmpty {
        out += ",\"childIDs\":["
        for (childIdx, childID) in node.children.enumerated() {
          if childIdx > 0 { out += "," }
          out += "\(childID.rawValue)"
        }
        out += "]"
      }
      out += "}"
    }
  }

  private static func appendNodeFields(
    _ node: SemanticNode,
    focusedID: SemanticNodeID?,
    includeProvenance: Bool,
    includeBounds: Bool,
    into out: inout String
  ) {
    out += "\"id\":\(node.id.rawValue)"
    out += ",\"role\":\(escapeString(node.role.jsonName))"
    if let key = node.key { out += ",\"key\":\(escapeString(key))" }
    if let label = node.label { out += ",\"label\":\(escapeString(label))" }
    if let value = node.value { out += ",\"value\":\(escapeString(value))" }
    if let description = node.description {
      out += ",\"description\":\(escapeString(description))"
    }
    if includeBounds { appendBounds(node.bounds, into: &out) }
    appendStatesAndActions(node, focusedID: focusedID, into: &out)
    appendMetadata(node, includeProvenance: includeProvenance, into: &out)
  }

  private static func appendBounds(_ bounds: LayoutRect, into out: inout String) {
    out += ",\"bounds\":{\"x\":\(formatFloat(bounds.x))"
    out += ",\"y\":\(formatFloat(bounds.y))"
    out += ",\"width\":\(formatFloat(bounds.width))"
    out += ",\"height\":\(formatFloat(bounds.height))}"
  }

  private static func appendStatesAndActions(
    _ node: SemanticNode,
    focusedID: SemanticNodeID?,
    into out: inout String
  ) {
    let effectiveStates =
      focusedID == node.id
      ? node.states.union(.focused)
      : node.states.subtracting(.focused)
    let stateLabels = effectiveStates.labels
    if !stateLabels.isEmpty {
      out += ",\"states\":["
      for (idx, stateName) in stateLabels.enumerated() {
        if idx > 0 { out += "," }
        out += escapeString(stateName)
      }
      out += "]"
    }
    if !node.supportedActions.isEmpty {
      out += ",\"actions\":["
      for (idx, action) in node.supportedActions.enumerated() {
        if idx > 0 { out += "," }
        out += escapeString(action.jsonName)
      }
      out += "]"
    }
  }

  private static func appendMetadata(
    _ node: SemanticNode,
    includeProvenance: Bool,
    into out: inout String
  ) {
    if node.liveRegion != .off {
      out += ",\"liveRegion\":\(escapeString(node.liveRegion.jsonName))"
    }
    if let setIndex = node.setIndex { out += ",\"setIndex\":\(setIndex)" }
    if let setSize = node.setSize { out += ",\"setSize\":\(setSize)" }
    if let selection = node.textSelection {
      out += ",\"textSelection\":{\"start\":\(selection.lowerBound),"
      out += "\"end\":\(selection.upperBound)}"
    }
    if includeProvenance {
      out += ",\"provenance\":\(escapeString(node.provenance.description))"
    }
  }
}
