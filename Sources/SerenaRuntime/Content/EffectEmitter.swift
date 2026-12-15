import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

internal struct PendingGlassGroup {
  let payloadIndex: Int
  let instanceIndex: Int
  let clipPx: SIMD4<Float>
  let clipFade: SIMD4<UInt32>
  let opacity: Float
  let layerScopeID: UInt64
  var isInteractive: Bool
  let spacingPx: Float
}

/// `@RenderActor` leaf encoder owning `GPUEffectPayload` emission, interactive `LiquidGlass`
/// pointer reflection, and smooth unions of glass siblings.
@RenderActor
internal final class EffectEmitter {
  internal let effects = EffectFrame()
  private var pendingGlassByContainerScratch: [NodeID: PendingGlassGroup] = [:]
  internal var activePointerPositionPt: SIMD2<Float>? = nil
  internal var hasAnimatedEffects: Bool = false

  internal func setPointerPosition(_ position: SIMD2<Float>?) {
    if let p = position, p.x.isFinite && p.y.isFinite {
      activePointerPositionPt = p
    } else {
      activePointerPositionPt = nil
    }
  }

  internal func beginFrame() {
    effects.reset()
    pendingGlassByContainerScratch.removeAll(keepingCapacity: true)
    hasAnimatedEffects = false
  }

  internal func emitIfNeeded(
    visual: NodeVisual,
    presented: PresentedNode,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    scale: Float,
    timestamp: Double,
    context: EmitContext,
    beforeBackground: Bool,
    samplesParentBackdrop: Bool = false,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard let spec = visual.effectSpec,
      spec.drawsBeforeBackground == beforeBackground,
      rectPx.z > 0.0 && rectPx.w > 0.0 && opacity > 0.0
    else {
      return
    }
    if spec.animated { hasAnimatedEffects = true }

    if samplesParentBackdrop, let id = spec.glassContainerID {
      pendingGlassByContainerScratch.removeValue(forKey: id)
    }
    if !samplesParentBackdrop, spec.kind == .liquidGlass, let containerID = spec.glassContainerID,
      mergeGlass(
        containerID: containerID, spec: spec, presented: presented, rectPx: rectPx,
        radiiPx: radiiPx, clipPx: clipPx, clipFade: clipFade, opacity: opacity,
        scale: scale, context: context, instances: &instances
      )
    {
      return
    }

    let payload = buildPayload(
      spec: spec, presented: presented, rect: rect, rectPx: rectPx,
      radiiPx: radiiPx, clipPx: clipPx, opacity: opacity, scale: scale,
      timestamp: timestamp, worldTransform: context.transform
    )
    let payloadIndex = effects.append(
      payload, uniforms: spec.uniforms, auxiliary0: spec.auxiliary0, auxiliary1: spec.auxiliary1)
    if spec.kind == .metaball {
      writeMetaballs(spec, rect: rectPx, scale: scale, at: payloadIndex)
    }
    let instanceIndex = instances.count
    instances.append(
      GPUInstance.effect(
        payloadIndex: payloadIndex, payload: payload,
        samplesParentBackdrop: samplesParentBackdrop, fade: clipFade)
    )

    if !samplesParentBackdrop, spec.kind == .liquidGlass, let containerID = spec.glassContainerID {
      let spacingPx = max(spec.glassContainerSpacing, 0.0) * scale
      if spacingPx > 0.0 {
        pendingGlassByContainerScratch[containerID] = PendingGlassGroup(
          payloadIndex: payloadIndex, instanceIndex: instanceIndex,
          clipPx: clipPx, clipFade: clipFade,
          opacity: opacity, layerScopeID: context.layerScopeID,
          isInteractive: spec.isInteractiveGlass, spacingPx: spacingPx
        )
      }
    }
  }

  private func mergeGlass(
    containerID: NodeID,
    spec: NodeEffectSpec,
    presented: PresentedNode,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    scale: Float,
    context: EmitContext,
    instances: inout UniqueArray<GPUInstance>
  ) -> Bool {
    guard var prev = pendingGlassByContainerScratch[containerID],
      prev.layerScopeID == context.layerScopeID,
      prev.clipPx == clipPx && prev.clipFade == clipFade,
      abs(prev.opacity - opacity) < 1e-3
    else {
      return false
    }
    let spacingPx = max(max(prev.spacingPx, spec.glassContainerSpacing * scale), 0.0)
    guard spacingPx > 0.0,
      prev.payloadIndex < effects.count,
      prev.instanceIndex < instances.count
    else {
      return false
    }
    let slot = prev.payloadIndex
    var merged = effects[slot]
    // Each union uses a single optical pass. Keep different chrome choices independent.
    guard merged.style == spec.style,
      (merged.color1.w > 0) == (spec.color1.alpha > 0),
      (merged.shadowColor.w > 0) == (presented.shadowColor.alpha > 0)
    else { return false }
    var count = Int(merged.arenaCount)
    guard count <= 21, count % 3 == 0 else { return false }
    var cells = InlineArray<24, SIMD4<Float>>(repeating: .zero)
    if count == 0 {
      cells[0] = merged.rect
      cells[1] = merged.radii
      cells[2] = merged.color0
      count = 3
    } else {
      let start = Int(merged.arenaOffset)
      for i in 0..<count { cells[i] = effects.arena[start + i] }
    }
    cells[count] = rectPx
    cells[count + 1] = radiiPx
    cells[count + 2] = spec.color0.simd
    guard effects.writeUniforms(cells.span.extracting(0..<(count + 3)), at: slot) else {
      return false
    }
    let a = merged.rect
    let x = min(a.x, rectPx.x)
    let y = min(a.y, rectPx.y)
    let width = max(a.x + a.z, rectPx.x + rectPx.z) - x
    let height = max(a.y + a.w, rectPx.y + rectPx.w) - y
    merged.rect = SIMD4(x, y, width, height)
    merged.params.y = min(spacingPx * 2.5, 4096)
    prev.isInteractive = prev.isInteractive || spec.isInteractiveGlass
    if prev.isInteractive {
      let unionPt = LayoutRect(
        x: x / scale, y: y / scale, width: width / scale, height: height / scale)
      let uv = computeLocalPointerUV(in: unionPt, worldTransform: context.transform)
      merged.params.z = uv.x
      merged.params.w = uv.y
    }
    effects.updateGlass(at: slot, with: merged)
    instances[prev.instanceIndex].rect = merged.drawBounds
    pendingGlassByContainerScratch[containerID] = prev
    return true
  }

  private func writeMetaballs(
    _ spec: NodeEffectSpec, rect: SIMD4<Float>, scale: Float, at slot: Int
  ) {
    var cells = InlineArray<24, SIMD4<Float>>(repeating: .zero)
    let count = min(8, spec.metaballs.count / 2)
    for index in 0..<count {
      cells[index * 3] = spec.metaballs[index * 2] * scale + SIMD4(rect.x, rect.y, 0, 0)
      cells[index * 3 + 1] = spec.metaballs[index * 2 + 1] * scale
      cells[index * 3 + 2] = spec.color0.simd
    }
    effects.writeUniforms(cells.span.extracting(0..<(count * 3)), at: slot)
  }

  private func computeLocalPointerUV(
    in rect: LayoutRect,
    worldTransform: HitTransform
  ) -> SIMD2<Float> {
    guard let ptr = activePointerPositionPt, rect.width > 0.0 && rect.height > 0.0 else {
      return SIMD2(-1.0, -1.0)
    }
    let localPtr: SIMD2<Float>
    if worldTransform.isIdentity {
      localPtr = ptr
    } else if let inv = worldTransform.inverse {
      localPtr = inv.apply(to: ptr)
    } else {
      return SIMD2(-1.0, -1.0)
    }
    guard localPtr.x.isFinite && localPtr.y.isFinite else { return SIMD2(-1.0, -1.0) }
    return SIMD2(
      min(max((localPtr.x - rect.x) / rect.width, 0.0), 1.0),
      min(max((localPtr.y - rect.y) / rect.height, 0.0), 1.0)
    )
  }

  private func buildPayload(
    spec: NodeEffectSpec,
    presented: PresentedNode,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    opacity: Float,
    scale: Float,
    timestamp: Double,
    worldTransform: HitTransform
  ) -> GPUEffectPayload {
    let resolved = resolveParams(
      spec: spec, presented: presented, rect: rect, scale: scale, worldTransform: worldTransform
    )
    var bars0 = SIMD4<Float>.zero
    var bars1 = SIMD4<Float>.zero
    var bars2 = SIMD4<Float>.zero
    var bars3 = SIMD4<Float>.zero
    if let liveBars = spec.liveBars {
      (bars0, bars1, bars2, bars3) = liveBars.snapshotSIMD()
    }
    return GPUEffectPayload(
      rect: rectPx, radii: radiiPx, clip: clipPx,
      kind: spec.kind,
      phase: spec.kind == .liquidGlass ? .backdrop : spec.phase,
      style: spec.style,
      customShaderID: spec.customShaderID,
      time: min(max(Float(timestamp), -.greatestFiniteMagnitude), .greatestFiniteMagnitude),
      intensity: resolved.intensity,
      radius: resolved.radiusPx,
      opacity: opacity,
      params: resolved.params,
      color0: spec.color0.simd, color1: spec.color1.simd,
      color2: spec.color2.simd, color3: spec.color3.simd,
      shadowColor: spec.kind == .liquidGlass ? presented.shadowColor.simd : .zero,
      shadowParams: spec.kind == .liquidGlass
        ? SIMD4(
          Float(presented.shadowOffset.x) * scale, Float(presented.shadowOffset.y) * scale,
          min(max(Float(presented.shadowSigma) * scale, 0), 256), 0
        ) : .zero,
      bars0: bars0, bars1: bars1, bars2: bars2, bars3: bars3
    )
  }

  private func resolveParams(
    spec: NodeEffectSpec,
    presented: PresentedNode,
    rect: LayoutRect,
    scale: Float,
    worldTransform: HitTransform
  ) -> (intensity: Float, radiusPx: Float, params: SIMD4<Float>) {
    var intensity = spec.intensity
    var radiusPx: Float
    if spec.kind == .liquidGlass {
      let animBlur = Float(max(presented.backdropBlur, 0.0))
      radiusPx = (animBlur > 0.05 ? animBlur : spec.radius) * scale
    } else if spec.kind == .shimmer {
      radiusPx = spec.radius
    } else {
      radiusPx = spec.radius * scale
    }
    var p0: Float =
      switch spec.kind {
      case .liquidGlass: (spec.param0 > 0.0 ? spec.param0 : 14.0) * scale
      case .meshGradient, .pulse, .shimmer: spec.speed
      default: spec.param0
      }
    var p1 = spec.kind == .metaball ? min(spec.param1 * scale, 4096) : spec.param1
    var ptrU: Float = -1.0
    var ptrV: Float = -1.0
    if spec.kind == .liquidGlass && spec.isInteractiveGlass {
      let uv = computeLocalPointerUV(in: rect, worldTransform: worldTransform)
      ptrU = uv.x
      ptrV = uv.y
    }
    if let liveU = spec.liveUniforms?.value {
      p0 = liveU.x
      p1 = liveU.y
      if spec.kind == .custom {
        ptrU = liveU.z
        ptrV = liveU.w
      } else {
        if liveU.z > 0.0 { intensity = liveU.z }
        if liveU.w > 0.0 {
          radiusPx = (spec.kind == .shimmer) ? liveU.w : (liveU.w * scale)
        }
      }
    }
    return (intensity, radiusPx, SIMD4(p0, p1, ptrU, ptrV))
  }
}
