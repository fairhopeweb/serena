private import SerenaCore
private import SerenaLayout

/// Deterministic, single-pass RFC 8259 JSON encoder for `SemanticTree`.
///
/// Uses an iterative explicit stack for cycle-safe encoding of arbitrarily deep trees without
/// recursion stack overflow, writing UTF-8 bytes directly into one pre-reserved buffer with
/// inline RFC 8259 escaping and `NaN`/infinity/`-0.0` float sanitization.
package enum SemanticTreeJSON {
  /// Encodes `tree` as a single deterministic RFC 8259 JSON object.
  package static func encode(
    _ tree: SemanticTree,
    includeProvenance: Bool = true,
    includeBounds: Bool = true
  ) -> String {
    var out: [UInt8] = []
    out.reserveCapacity(128 + tree.nodes.count * 128)
    out.append(contentsOf: "{\"rootID\":".utf8)
    appendUInt64(tree.rootID.rawValue, to: &out)
    out.append(contentsOf: ",\"focusedID\":".utf8)
    if let focusedID = tree.focusedID {
      appendUInt64(focusedID.rawValue, to: &out)
    } else {
      out.append(contentsOf: "null".utf8)
    }
    out.append(contentsOf: ",\"tree\":".utf8)
    encodeRootIterative(
      in: tree,
      includeProvenance: includeProvenance,
      includeBounds: includeBounds,
      into: &out
    )
    out.append(0x7D)  // }
    return String(decoding: out, as: UTF8.self)
  }

  /// Escapes `text` as a double-quoted RFC 8259 JSON string literal.
  package static func escapeString(_ text: String) -> String {
    var out: [UInt8] = []
    out.reserveCapacity(text.utf8.count + 2)
    appendEscapedString(text, to: &out)
    return String(decoding: out, as: UTF8.self)
  }

  /// Formats a finite `Float` deterministically to at most 3 fractional digits without `-0` or NaN.
  package static func formatFloat(_ value: Float) -> String {
    var out: [UInt8] = []
    out.reserveCapacity(16)
    appendFloat(value, to: &out)
    return String(decoding: out, as: UTF8.self)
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
    into out: inout [UInt8]
  ) {
    guard let rootNode = tree.nodes[tree.rootID] else {
      out.append(contentsOf: "null".utf8)
      return
    }
    var visited: Set<SemanticNodeID> = [tree.rootID]
    var stack: [EncodeFrame] = [
      EncodeFrame(node: rootNode, nextChildIndex: 0, emittedChildCount: 0)
    ]
    out.append(0x7B)  // {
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
        if stack[topIdx].emittedChildCount == 0 {
          out.append(contentsOf: ",\"children\":[".utf8)
        } else {
          out.append(0x2C)  // ,
        }
        stack[topIdx].emittedChildCount += 1
        out.append(0x7B)  // {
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
        if finished.emittedChildCount > 0 { out.append(0x5D) }  // ]
        out.append(0x7D)  // }
      }
    }
  }

  private static func appendNodeFields(
    _ node: SemanticNode,
    focusedID: SemanticNodeID?,
    includeProvenance: Bool,
    includeBounds: Bool,
    into out: inout [UInt8]
  ) {
    out.append(contentsOf: "\"id\":".utf8)
    appendUInt64(node.id.rawValue, to: &out)
    out.append(contentsOf: ",\"role\":".utf8)
    appendEscapedString(node.role.jsonName, to: &out)
    if let key = node.key {
      out.append(contentsOf: ",\"key\":".utf8)
      appendEscapedString(key, to: &out)
    }
    if let label = node.label {
      out.append(contentsOf: ",\"label\":".utf8)
      appendEscapedString(label, to: &out)
    }
    if let value = node.value {
      out.append(contentsOf: ",\"value\":".utf8)
      appendEscapedString(value, to: &out)
    }
    if let description = node.description {
      out.append(contentsOf: ",\"description\":".utf8)
      appendEscapedString(description, to: &out)
    }
    if includeBounds { appendBounds(node.bounds, into: &out) }
    appendStatesAndActions(node, focusedID: focusedID, into: &out)
    appendMetadata(node, includeProvenance: includeProvenance, into: &out)
  }

  private static func appendBounds(_ bounds: LayoutRect, into out: inout [UInt8]) {
    out.append(contentsOf: ",\"bounds\":{\"x\":".utf8)
    appendFloat(bounds.x, to: &out)
    out.append(contentsOf: ",\"y\":".utf8)
    appendFloat(bounds.y, to: &out)
    out.append(contentsOf: ",\"width\":".utf8)
    appendFloat(bounds.width, to: &out)
    out.append(contentsOf: ",\"height\":".utf8)
    appendFloat(bounds.height, to: &out)
    out.append(0x7D)  // }
  }

  private static func appendStatesAndActions(
    _ node: SemanticNode,
    focusedID: SemanticNodeID?,
    into out: inout [UInt8]
  ) {
    let effectiveStates =
      focusedID == node.id
      ? node.states.union(.focused)
      : node.states.subtracting(.focused)
    let stateLabels = effectiveStates.labels
    if !stateLabels.isEmpty {
      out.append(contentsOf: ",\"states\":[".utf8)
      for (idx, stateName) in stateLabels.enumerated() {
        if idx > 0 { out.append(0x2C) }
        appendEscapedString(stateName, to: &out)
      }
      out.append(0x5D)  // ]
    }
    if !node.supportedActions.isEmpty {
      out.append(contentsOf: ",\"actions\":[".utf8)
      for (idx, action) in node.supportedActions.enumerated() {
        if idx > 0 { out.append(0x2C) }
        appendEscapedString(action.jsonName, to: &out)
      }
      out.append(0x5D)  // ]
    }
  }

  private static func appendMetadata(
    _ node: SemanticNode,
    includeProvenance: Bool,
    into out: inout [UInt8]
  ) {
    if node.liveRegion != .off {
      out.append(contentsOf: ",\"liveRegion\":".utf8)
      appendEscapedString(node.liveRegion.jsonName, to: &out)
    }
    if let setIndex = node.setIndex {
      out.append(contentsOf: ",\"setIndex\":".utf8)
      appendInt(setIndex, to: &out)
    }
    if let setSize = node.setSize {
      out.append(contentsOf: ",\"setSize\":".utf8)
      appendInt(setSize, to: &out)
    }
    if let selection = node.textSelection {
      out.append(contentsOf: ",\"textSelection\":{\"start\":".utf8)
      appendInt(selection.lowerBound, to: &out)
      out.append(contentsOf: ",\"end\":".utf8)
      appendInt(selection.upperBound, to: &out)
      out.append(0x7D)  // }
    }
    if includeProvenance {
      out.append(contentsOf: ",\"provenance\":".utf8)
      appendEscapedString(node.provenance.description, to: &out)
    }
  }

  private static func appendEscapedString(_ text: String, to out: inout [UInt8]) {
    out.append(0x22)  // "
    for byte in text.utf8 {
      switch byte {
      case 0x22:  // "
        out.append(0x5C)
        out.append(0x22)
      case 0x5C:  // \
        out.append(0x5C)
        out.append(0x5C)
      case 0x08:  // \b
        out.append(0x5C)
        out.append(0x62)
      case 0x0C:  // \f
        out.append(0x5C)
        out.append(0x66)
      case 0x0A:  // \n
        out.append(0x5C)
        out.append(0x6E)
      case 0x0D:  // \r
        out.append(0x5C)
        out.append(0x72)
      case 0x09:  // \t
        out.append(0x5C)
        out.append(0x74)
      case 0x00..<0x20:
        out.append(0x5C)
        out.append(0x75)
        out.append(0x30)
        out.append(0x30)
        out.append(hexDigit(byte >> 4))
        out.append(hexDigit(byte & 0x0F))
      default:
        out.append(byte)
      }
    }
    out.append(0x22)  // "
  }

  @inline(__always)
  private static func hexDigit(_ nibble: UInt8) -> UInt8 {
    nibble < 10 ? (0x30 &+ nibble) : (0x61 &+ (nibble &- 10))
  }

  private static func appendUInt64(_ value: UInt64, to out: inout [UInt8]) {
    if value == 0 {
      out.append(0x30)
      return
    }
    var digits = InlineArray<20, UInt8>(repeating: 0)
    var count = 0
    var remaining = value
    while remaining > 0 {
      digits[count] = 0x30 &+ UInt8(remaining % 10)
      remaining /= 10
      count += 1
    }
    var idx = count
    while idx > 0 {
      idx -= 1
      out.append(digits[idx])
    }
  }

  private static func appendInt(_ value: Int, to out: inout [UInt8]) {
    if value < 0 {
      out.append(0x2D)
      appendUInt64(UInt64(value.magnitude), to: &out)
    } else {
      appendUInt64(UInt64(value), to: &out)
    }
  }

  private static func appendFloat(_ value: Float, to out: inout [UInt8]) {
    guard value.isFinite else {
      out.append(0x30)
      return
    }
    let scaled = (Double(value) * 1_000.0).rounded()
    if scaled == 0.0 {
      out.append(0x30)
      return
    }
    let limit = Double(Int64.max / 2)
    if !scaled.isFinite || abs(scaled) >= limit {
      out.append(contentsOf: "\(value)".utf8)
      return
    }
    let total = Int64(scaled)
    if total < 0 {
      out.append(0x2D)
    }
    let magnitude = total.magnitude
    let whole = magnitude / 1_000
    var frac = magnitude % 1_000
    appendUInt64(whole, to: &out)
    guard frac != 0 else { return }
    out.append(0x2E)
    var width = 3
    while frac % 10 == 0 && width > 1 {
      frac /= 10
      width -= 1
    }
    if width == 3 && frac < 100 { out.append(0x30) }
    if width >= 2 && frac < 10 { out.append(0x30) }
    appendUInt64(frac, to: &out)
  }
}
