import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

internal struct PendingGlassPairSlot {
  let payloadIndex: Int
  let instanceIndex: Int
  let rectPt: LayoutRect
  let rectPx: SIMD4<Float>
  let clipPx: SIMD4<Float>
  let clipFade: SIMD4<UInt32>
  let opacity: Float
  let layerScopeID: UInt64
  let isInteractive: Bool
  let spacingPx: Float
  var paired: Bool
}

/// `@RenderActor` leaf encoder owning `GPUEffectPayload` emission, interactive `LiquidGlass`
/// pointer reflection, and sibling glass union pairing.
@RenderActor
internal final class EffectEmitter {
  internal let effects = EffectFrame()
  private var pendingGlassByContainerScratch: [NodeID: PendingGlassPairSlot] = [:]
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
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard let spec = visual.effectSpec,
      spec.drawsBeforeBackground == beforeBackground,
      rectPx.z > 0.0 && rectPx.w > 0.0 && opacity > 0.0
    else {
      return
    }
    if spec.animated { hasAnimatedEffects = true }

    if spec.kind == .liquidGlass, let containerID = spec.glassContainerID,
      tryPairWithPendingGlass(
        containerID: containerID, spec: spec, rectPt: rect, rectPx: rectPx,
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
    let instanceIndex = instances.count
    instances.append(
      GPUInstance.effect(payloadIndex: payloadIndex, payload: payload, fade: clipFade)
    )

    if spec.kind == .liquidGlass, let containerID = spec.glassContainerID {
      let spacingPx = max(spec.glassContainerSpacing, 0.0) * scale
      if spacingPx > 0.0 {
        pendingGlassByContainerScratch[containerID] = PendingGlassPairSlot(
          payloadIndex: payloadIndex, instanceIndex: instanceIndex,
          rectPt: rect, rectPx: rectPx, clipPx: clipPx, clipFade: clipFade,
          opacity: opacity, layerScopeID: context.layerScopeID,
          isInteractive: spec.isInteractiveGlass, spacingPx: spacingPx, paired: false
        )
      }
    }
  }

  private func tryPairWithPendingGlass(
    containerID: NodeID,
    spec: NodeEffectSpec,
    rectPt: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    scale: Float,
    context: EmitContext,
    instances: inout UniqueArray<GPUInstance>
  ) -> Bool {
    guard var prev = pendingGlassByContainerScratch[containerID], !prev.paired,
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
    let dx = max(
      max(prev.rectPx.x - (rectPx.x + rectPx.z), rectPx.x - (prev.rectPx.x + prev.rectPx.z)), 0.0
    )
    let dy = max(
      max(prev.rectPx.y - (rectPx.y + rectPx.w), rectPx.y - (prev.rectPx.y + prev.rectPx.w)), 0.0
    )
    guard (dx * dx + dy * dy).squareRoot() <= spacingPx * 2.5 else { return false }

    var merged = effects[prev.payloadIndex]
    merged.siblingRect = rectPx
    merged.siblingRadii = radiiPx
    merged.params.y = spacingPx * 2.5
    if spec.color0.alpha > 0.0 {
      merged.color2 = spec.color0.scaledOpacity(by: opacity).simd
    }
    if prev.isInteractive || spec.isInteractiveGlass {
      let ux0 = min(prev.rectPt.x, rectPt.x)
      let uy0 = min(prev.rectPt.y, rectPt.y)
      let ux1 = max(prev.rectPt.x + prev.rectPt.width, rectPt.x + rectPt.width)
      let uy1 = max(prev.rectPt.y + prev.rectPt.height, rectPt.y + rectPt.height)
      let unionPt = LayoutRect(x: ux0, y: uy0, width: ux1 - ux0, height: uy1 - uy0)
      let uv = computeLocalPointerUV(in: unionPt, worldTransform: context.transform)
      merged.params.z = uv.x
      merged.params.w = uv.y
    }
    effects.updateGlass(at: prev.payloadIndex, with: merged)

    var inst = instances[prev.instanceIndex]
    inst.rect = merged.drawBounds
    instances[prev.instanceIndex] = inst

    prev.paired = true
    pendingGlassByContainerScratch[containerID] = prev
    return true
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
      siblingRect: .zero, siblingRadii: .zero,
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
    var p1 = spec.param1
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
