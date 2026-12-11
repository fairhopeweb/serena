private import SerenaA11y
private import SerenaCore
private import SerenaLayout
private import SerenaRender
private import SerenaRuntime
private import SerenaUI

extension AppHostInspectorAdapter {
  internal func handleA11yAudit(_ args: [String: JSONValue]) throws -> JSONValue {
    let minTarget = try Self.parseOptionalMinTarget(args)
    return InspectorVisualAuditCodec.auditSemanticTree(
      host.semanticTree,
      layoutRect: { host.layoutRect(for: $0) },
      minTarget: minTarget
    )
  }

  internal func handleLayoutOverlay(_ args: [String: JSONValue]) async throws -> JSONValue {
    let flush = try InspectorAdapterCodec.optionalBool(args, key: "flush", default: true)
    try await ensureRenderedFrameIfNeeded(flush: flush)
    var fb = await host.pipeline.framebuffer()
    guard fb.width > 0 && fb.height > 0 else {
      throw JSONRPCError.makeInternalError("Live framebuffer has zero dimensions")
    }

    let tree = host.semanticTree
    let visibleNodes = tree.preOrderNodes(skipHiddenSubtrees: true)
    let scale = Double(host.scale)
    var annotations: [JSONValue] = []
    var deferredHighlights: [(rect: LayoutRect, isFocused: Bool)] = []

    for node in visibleNodes {
      let rect = host.layoutRect(for: NodeID(node.id.rawValue)) ?? node.bounds
      guard rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0 else {
        continue
      }
      annotations.append(
        .object([
          "nodeID": .string(String(node.id.rawValue)),
          "key": node.key.map { .string($0) } ?? .null,
          "role": .string(node.role.jsonName),
          "x": .double(InspectorAdapterCodec.roundLayoutFloat(rect.x)),
          "y": .double(InspectorAdapterCodec.roundLayoutFloat(rect.y)),
          "width": .double(InspectorAdapterCodec.roundLayoutFloat(rect.width)),
          "height": .double(InspectorAdapterCodec.roundLayoutFloat(rect.height)),
        ])
      )
      let isFocused = tree.focusedID == node.id || node.states.contains(.focused)
      if isFocused || InspectorVisualAuditCodec.isInteractiveRole(node.role) {
        deferredHighlights.append((rect: rect, isFocused: isFocused))
      } else {
        let color =
          (node.key?.isEmpty == false)
          ? InspectorVisualAuditCodec.keyedOutlineColor
          : InspectorVisualAuditCodec.genericOutlineColor
        InspectorVisualAuditCodec.drawOutline(
          in: &fb, rect: rect, scale: scale, color: color, thickness: 1
        )
      }
    }

    for entry in deferredHighlights where !entry.isFocused {
      InspectorVisualAuditCodec.drawOutline(
        in: &fb, rect: entry.rect, scale: scale,
        color: InspectorVisualAuditCodec.interactiveOutlineColor, thickness: 1
      )
    }
    for entry in deferredHighlights where entry.isFocused {
      InspectorVisualAuditCodec.drawOutline(
        in: &fb, rect: entry.rect, scale: scale,
        color: InspectorVisualAuditCodec.focusedOutlineColor, thickness: 2
      )
    }

    let pngBytes = PNGCodec.encode(fb)
    return .object([
      "width": .int(Int64(fb.width)),
      "height": .int(Int64(fb.height)),
      "nodeCount": .int(Int64(annotations.count)),
      "pngBase64": .string(Base64Codec.encode(pngBytes)),
      "annotations": .array(annotations),
    ])
  }

  internal func handlePixelDiff(_ args: [String: JSONValue]) async throws -> JSONValue {
    let tolerance = try Self.parseChannelTolerance(args)
    let includeDiffPng = try InspectorAdapterCodec.optionalBool(
      args, key: "includeDiffPng", default: true
    )
    let flush = try InspectorAdapterCodec.optionalBool(args, key: "flush", default: true)
    let baselineBytes = try InspectorVisualAuditCodec.loadBaselinePNGBytes(from: args)
    let baseline: RGBA8Framebuffer
    do {
      baseline = try PNGCodec.decode(baselineBytes)
    } catch {
      throw JSONRPCError.makeInvalidParams("Failed to decode baseline PNG: \(error)")
    }

    try await ensureRenderedFrameIfNeeded(flush: flush)
    let current = await host.pipeline.framebuffer()
    guard current.width == baseline.width && current.height == baseline.height else {
      throw JSONRPCError.makeInvalidParams(
        "Baseline dimensions (\(baseline.width)x\(baseline.height)) do not match live framebuffer "
          + "(\(current.width)x\(current.height))"
      )
    }

    let diff = PixelDiff.compare(baseline, current, channelTolerance: tolerance)
    let psnrValue: JSONValue =
      diff.psnr.isFinite
      ? .double((diff.psnr * 1_000.0).rounded() / 1_000.0)
      : .null
    var payload: [String: JSONValue] = [
      "matched": .bool(diff.mismatchedPixels == 0),
      "maxChannelDelta": .int(Int64(diff.maxChannelDelta)),
      "changedPixels": .int(Int64(diff.mismatchedPixels)),
      "totalPixels": .int(Int64(diff.totalPixels)),
      "psnr": psnrValue,
      "width": .int(Int64(current.width)),
      "height": .int(Int64(current.height)),
    ]
    if includeDiffPng {
      let visualDiff = InspectorVisualAuditCodec.renderVisualDiff(
        baseline: baseline,
        current: current,
        tolerance: tolerance
      )
      payload["diffPngBase64"] = .string(Base64Codec.encode(PNGCodec.encode(visualDiff)))
    }
    return .object(payload)
  }

  internal func handleCaptureStrip(_ args: [String: JSONValue]) async throws -> JSONValue {
    let frameCount = try Self.parseStripFrameCount(args)
    let stepSeconds = try Self.parseStripStepSeconds(args)
    try await ensureRenderedFrameIfNeeded(flush: true)

    let firstFrame = await host.pipeline.framebuffer()
    _ = try InspectorVisualAuditCodec.validateStripDimensions(
      frameWidth: firstFrame.width,
      frameHeight: firstFrame.height,
      frameCount: frameCount
    )

    var frames: [RGBA8Framebuffer] = []
    frames.reserveCapacity(frameCount)
    frames.append(firstFrame)

    if frameCount > 1 {
      for _ in 1..<frameCount {
        if stepSeconds > 0.0 {
          host.clock.advance(by: .seconds(stepSeconds))
        }
        let now = host.clock.now.seconds
        let stats: FrameStats
        if host.needsCommit {
          stats = try await host.commitAndRender(at: now, recordTrace: false)
        } else {
          stats = try await host.renderFrame(at: now, recordTrace: false)
        }
        recordFrameStats(stats)
        frames.append(await host.pipeline.framebuffer())
      }
    }

    let strip = try InspectorVisualAuditCodec.tileHorizontalStrip(frames)
    let pngBytes = PNGCodec.encode(strip)
    return .object([
      "frameCount": .int(Int64(frames.count)),
      "stepSeconds": .double(stepSeconds),
      "width": .int(Int64(strip.width)),
      "height": .int(Int64(strip.height)),
      "pngBase64": .string(Base64Codec.encode(pngBytes)),
    ])
  }

  private func ensureRenderedFrameIfNeeded(flush: Bool) async throws {
    let renderedFrames = await host.pipeline.renderedFrameCount
    if flush && (host.needsCommit || renderedFrames == 0) {
      let stats = try await host.commitAndRender(recordTrace: false)
      recordFrameStats(stats)
    }
  }

  private static func parseOptionalMinTarget(_ args: [String: JSONValue]) throws -> Float {
    guard let raw = args["minTargetSize"], !raw.isNull else {
      return InspectorVisualAuditCodec.minHitTargetPoints
    }
    guard let val = raw.doubleValue, val.isFinite && val > 0.0 && val <= 1_024.0 else {
      throw JSONRPCError.makeInvalidParams("Parameter 'minTargetSize' must be in (0, 1024]")
    }
    return Float(val)
  }

  private static func parseChannelTolerance(_ args: [String: JSONValue]) throws -> UInt8 {
    guard let raw = args["channelTolerance"], !raw.isNull else { return 0 }
    guard let value = raw.intValue, value >= 0 && value <= 255 else {
      throw JSONRPCError.makeInvalidParams("Parameter 'channelTolerance' must be an int in 0...255")
    }
    return UInt8(value)
  }

  private static func parseStripFrameCount(_ args: [String: JSONValue]) throws -> Int {
    guard let raw = args["frameCount"], !raw.isNull else { return 4 }
    guard let value = raw.intValue else {
      throw JSONRPCError.makeInvalidParams("Parameter 'frameCount' must be an integer")
    }
    return Int(min(max(value, Int64(1)), Int64(12)))
  }

  private static func parseStripStepSeconds(_ args: [String: JSONValue]) throws -> Double {
    guard let raw = args["stepSeconds"], !raw.isNull else { return 0.05 }
    guard let value = raw.doubleValue, value.isFinite && value >= 0.0 && value <= 3_600.0 else {
      throw JSONRPCError.makeInvalidParams(
        "Parameter 'stepSeconds' must be a finite number in 0...3600"
      )
    }
    return value
  }
}
