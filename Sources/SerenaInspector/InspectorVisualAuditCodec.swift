internal import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
internal import SerenaRender
internal import SerenaRuntime

internal enum InspectorVisualAuditCodec {
  static let maxBaselineBytes: Int = 32 * 1_024 * 1_024
  static let maxBaselineBase64Bytes: Int = 44 * 1_024 * 1_024
  static let minHitTargetPoints: Float = 24.0
  static let maxStripDimension: Int = 16_384
  static let maxStripBytes: Int = 64 * 1_024 * 1_024
  static let stripSeparatorWidth: Int = 2
  static let stripSeparatorColor = RGBA8Pixel(r: 32, g: 36, b: 44, a: 255)

  static let focusedOutlineColor = RGBA8Pixel(r: 255, g: 196, b: 0, a: 255)
  static let interactiveOutlineColor = RGBA8Pixel(r: 0, g: 190, b: 255, a: 255)
  static let keyedOutlineColor = RGBA8Pixel(r: 52, g: 211, b: 153, a: 255)
  static let genericOutlineColor = RGBA8Pixel(r: 192, g: 132, b: 252, a: 255)

  static func isInteractiveRole(_ role: SemanticRole) -> Bool {
    switch role {
    case .button, .switchControl, .checkbox, .radio, .textField, .multilineTextField,
      .link, .slider, .menuItem, .tab:
      return true
    default:
      return false
    }
  }

  static func makeIssue(
    severity: String,
    code: String,
    node: SemanticNode,
    bounds: LayoutRect,
    message: String
  ) -> JSONValue {
    .object([
      "severity": .string(severity),
      "code": .string(code),
      "nodeID": .string(String(node.id.rawValue)),
      "key": node.key.map { .string($0) } ?? .null,
      "role": .string(node.role.jsonName),
      "message": .string(message),
      "bounds": InspectorAdapterCodec.encodeRect(bounds),
    ])
  }

  static func drawOutline(
    in framebuffer: inout RGBA8Framebuffer,
    rect: LayoutRect,
    scale: Double,
    color: RGBA8Pixel,
    thickness: Int
  ) {
    guard framebuffer.width > 0 && framebuffer.height > 0,
      scale.isFinite && scale > 0.0,
      rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite,
      rect.width > 0.0 && rect.height > 0.0
    else {
      return
    }
    let maxX = Double(framebuffer.width - 1)
    let maxY = Double(framebuffer.height - 1)
    let dLeft = (Double(rect.x) * scale).rounded(.down)
    let dTop = (Double(rect.y) * scale).rounded(.down)
    let dRight = ((Double(rect.x) + Double(rect.width)) * scale).rounded(.up) - 1.0
    let dBottom = ((Double(rect.y) + Double(rect.height)) * scale).rounded(.up) - 1.0
    guard dLeft.isFinite && dTop.isFinite && dRight.isFinite && dBottom.isFinite else {
      return
    }
    guard dRight >= 0.0 && dBottom >= 0.0 && dLeft <= maxX && dTop <= maxY else {
      return
    }
    let x0 = Int(min(max(dLeft, 0.0), maxX))
    let y0 = Int(min(max(dTop, 0.0), maxY))
    let x1 = Int(min(max(dRight, Double(x0)), maxX))
    let y1 = Int(min(max(dBottom, Double(y0)), maxY))

    let strokes = max(thickness, 1)
    for inset in 0..<strokes {
      let lx = x0 + inset
      let rx = x1 - inset
      let ty = y0 + inset
      let by = y1 - inset
      guard lx <= rx && ty <= by else { break }
      for x in lx...rx {
        framebuffer.setPixel(x: x, y: ty, color)
        framebuffer.setPixel(x: x, y: by, color)
      }
      for y in ty...by {
        framebuffer.setPixel(x: lx, y: y, color)
        framebuffer.setPixel(x: rx, y: y, color)
      }
    }
  }

  static func loadBaselinePNGBytes(from args: [String: JSONValue]) throws -> [UInt8] {
    let rawBase64 = args["baselineBase64"].flatMap { $0.isNull ? nil : $0 }
    let rawPath = args["baselinePath"].flatMap { $0.isNull ? nil : $0 }
    guard (rawBase64 != nil) != (rawPath != nil) else {
      throw JSONRPCError.makeInvalidParams(
        "Specify exactly one of 'baselineBase64' or 'baselinePath'"
      )
    }
    if let rawBase64 {
      guard let text = rawBase64.stringValue, !text.isEmpty else {
        throw JSONRPCError.makeInvalidParams(
          "Parameter 'baselineBase64' must be a non-empty string"
        )
      }
      guard text.utf8.count <= Self.maxBaselineBase64Bytes else {
        throw JSONRPCError.makeInvalidParams("Baseline base64 payload exceeds 32 MiB limit")
      }
      do {
        let bytes = try Base64Codec.decode(text)
        guard bytes.count <= Self.maxBaselineBytes else {
          throw JSONRPCError.makeInvalidParams("Decoded baseline PNG exceeds 32 MiB limit")
        }
        return bytes
      } catch let rpcError as JSONRPCError {
        throw rpcError
      } catch {
        throw JSONRPCError.makeInvalidParams("Invalid baselineBase64 encoding: \(error)")
      }
    }
    guard let path = rawPath?.stringValue, !path.isEmpty, !path.utf8.contains(0) else {
      throw JSONRPCError.makeInvalidParams(
        "Parameter 'baselinePath' must be a non-empty path without NUL bytes"
      )
    }
    return try Self.readBoundedRegularFile(at: path, maxBytes: Self.maxBaselineBytes)
  }

  static func renderVisualDiff(
    baseline: RGBA8Framebuffer,
    current: RGBA8Framebuffer,
    tolerance: UInt8
  ) -> RGBA8Framebuffer {
    var out = RGBA8Framebuffer(width: current.width, height: current.height)
    let count = current.bytes.count
    var offset = 0
    while offset < count {
      let dr = Self.absDiff(baseline.bytes[offset], current.bytes[offset])
      let dg = Self.absDiff(baseline.bytes[offset + 1], current.bytes[offset + 1])
      let db = Self.absDiff(baseline.bytes[offset + 2], current.bytes[offset + 2])
      let da = Self.absDiff(baseline.bytes[offset + 3], current.bytes[offset + 3])
      let maxDelta = max(max(dr, dg), max(db, da))
      if maxDelta > tolerance {
        out.bytes[offset] = 255
        out.bytes[offset + 1] = 0
        out.bytes[offset + 2] = 220
        out.bytes[offset + 3] = 255
      } else {
        out.bytes[offset] = current.bytes[offset] / 3
        out.bytes[offset + 1] = current.bytes[offset + 1] / 3
        out.bytes[offset + 2] = current.bytes[offset + 2] / 3
        out.bytes[offset + 3] = 255
      }
      offset += 4
    }
    return out
  }

  static func validateStripDimensions(
    frameWidth: Int,
    frameHeight: Int,
    frameCount: Int,
    separatorWidth: Int = stripSeparatorWidth
  ) throws -> (totalWidth: Int, height: Int) {
    guard frameWidth > 0 && frameHeight > 0 && frameCount > 0 else {
      throw JSONRPCError.makeInternalError("Cannot compose contact strip from empty framebuffer")
    }
    let sep = max(separatorWidth, 0)
    let (framesW, ov1) = frameWidth.multipliedReportingOverflow(by: frameCount)
    let (gapsW, ov2) = sep.multipliedReportingOverflow(by: max(frameCount - 1, 0))
    let (totalW, ov3) = framesW.addingReportingOverflow(gapsW)
    guard
      !ov1 && !ov2 && !ov3 && totalW <= Self.maxStripDimension
        && frameHeight <= Self.maxStripDimension
    else {
      throw JSONRPCError.makeInvalidParams(
        "Contact strip dimensions exceed maximum allowed size (\(Self.maxStripDimension)px)"
      )
    }
    let (pixels, ov4) = totalW.multipliedReportingOverflow(by: frameHeight)
    let (byteCount, ov5) = pixels.multipliedReportingOverflow(by: 4)
    guard !ov4 && !ov5 && byteCount <= Self.maxStripBytes else {
      throw JSONRPCError.makeInvalidParams(
        "Contact strip buffer exceeds maximum allowed size (\(Self.maxStripBytes) bytes)"
      )
    }
    return (totalW, frameHeight)
  }

  static func tileHorizontalStrip(
    _ frames: [RGBA8Framebuffer],
    separatorWidth: Int = stripSeparatorWidth
  ) throws -> RGBA8Framebuffer {
    guard let first = frames.first, first.width > 0 && first.height > 0 else {
      throw JSONRPCError.makeInternalError("Cannot compose contact strip from empty framebuffer")
    }
    let fw = first.width
    let fh = first.height
    for (index, frame) in frames.enumerated() where frame.width != fw || frame.height != fh {
      throw JSONRPCError.makeInternalError(
        "Strip frame \(index) dimensions \(frame.width)x\(frame.height) differ from \(fw)x\(fh)"
      )
    }
    let sep = max(separatorWidth, 0)
    let (totalW, _) = try Self.validateStripDimensions(
      frameWidth: fw,
      frameHeight: fh,
      frameCount: frames.count,
      separatorWidth: sep
    )
    var sheet = RGBA8Framebuffer(width: totalW, height: fh, clear: Self.stripSeparatorColor)
    let rowBytes = fw * 4
    let dstStride = totalW * 4
    for (index, frame) in frames.enumerated() {
      let dstX = index * (fw + sep)
      for y in 0..<fh {
        let srcStart = y * rowBytes
        let dstStart = y * dstStride + dstX * 4
        sheet.bytes.replaceSubrange(
          dstStart..<(dstStart + rowBytes),
          with: frame.bytes[srcStart..<(srcStart + rowBytes)]
        )
      }
    }
    return sheet
  }

  static func auditSemanticTree(
    _ tree: SemanticTree,
    layoutRect: (NodeID) -> LayoutRect?,
    minTarget: Float = minHitTargetPoints
  ) -> JSONValue {
    let visibleNodes = tree.preOrderNodes(skipHiddenSubtrees: true)
    var issues: [JSONValue] = []
    var errorCount = 0
    var warningCount = 0
    var seenKeys: Set<String> = []

    for node in visibleNodes {
      let bounds = layoutRect(NodeID(node.id.rawValue)) ?? node.bounds
      if let key = node.key, !key.isEmpty, !seenKeys.insert(key).inserted {
        errorCount += 1
        issues.append(
          Self.makeIssue(
            severity: "error", code: "duplicate-key", node: node, bounds: bounds,
            message: "Duplicate node key '\(key)' across visible nodes"
          )
        )
      }
      if Self.isInteractiveRole(node.role) {
        let label = node.label?.trimmingASCIIWhitespace() ?? ""
        if label.isEmpty {
          errorCount += 1
          issues.append(
            Self.makeIssue(
              severity: "error", code: "missing-label", node: node, bounds: bounds,
              message: "Interactive \(node.role.jsonName) is missing an accessibility label"
            )
          )
        }
        if !bounds.width.isFinite || !bounds.height.isFinite
          || bounds.width < minTarget || bounds.height < minTarget
        {
          warningCount += 1
          let w = InspectorAdapterCodec.roundLayoutFloat(bounds.width)
          let h = InspectorAdapterCodec.roundLayoutFloat(bounds.height)
          issues.append(
            Self.makeIssue(
              severity: "warning", code: "small-hit-target", node: node, bounds: bounds,
              message:
                "Interactive \(node.role.jsonName) hit target (\(w)x\(h)pt) is smaller than "
                + "\(Int(minTarget))x\(Int(minTarget))pt"
            )
          )
        }
      }
    }

    let focusIssues = Self.collectInvalidFocusIssues(in: tree, layoutRect: layoutRect)
    errorCount += focusIssues.count
    issues.append(contentsOf: focusIssues)

    return .object([
      "passed": .bool(errorCount == 0),
      "errorCount": .int(Int64(errorCount)),
      "warningCount": .int(Int64(warningCount)),
      "nodeCount": .int(Int64(visibleNodes.count)),
      "issues": .array(issues),
    ])
  }

  private static func collectInvalidFocusIssues(
    in tree: SemanticTree,
    layoutRect: (NodeID) -> LayoutRect?
  ) -> [JSONValue] {
    var focusedIDs: [SemanticNodeID] = []
    var seenFocused: Set<SemanticNodeID> = []
    if let fid = tree.focusedID, seenFocused.insert(fid).inserted {
      focusedIDs.append(fid)
    }
    for node in tree.preOrderNodes(skipHiddenSubtrees: false)
    where node.states.contains(.focused) && seenFocused.insert(node.id).inserted {
      focusedIDs.append(node.id)
    }
    var issues: [JSONValue] = []
    for fid in focusedIDs {
      guard let node = tree.node(for: fid) else { continue }
      let isDisabledOrHidden =
        node.states.contains(.disabled) || node.states.contains(.hidden) || !tree.isInteractive(fid)
      if isDisabledOrHidden {
        let bounds = layoutRect(NodeID(node.id.rawValue)) ?? node.bounds
        issues.append(
          Self.makeIssue(
            severity: "error",
            code: "focused-disabled-or-hidden",
            node: node,
            bounds: bounds,
            message: "Disabled or hidden node holds active keyboard focus"
          )
        )
      }
    }
    return issues
  }

  internal static func readBoundedRegularFile(at path: String, maxBytes: Int) throws -> [UInt8] {
    do {
      return try BoundedFileReader.readAll(at: path, maxBytes: maxBytes, noFollow: false)
    } catch {
      throw JSONRPCError.makeInvalidParams("Unable to read baselinePath '\(path)': \(error)")
    }
  }

  private static func absDiff(_ a: UInt8, _ b: UInt8) -> UInt8 {
    a >= b ? (a - b) : (b - a)
  }
}
