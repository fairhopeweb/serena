import SerenaCore
import SerenaLayout
import SerenaMotion
public import SerenaRender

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

extension RenderPipeline {
  /// Updates the active pointer location in logical points on `@RenderActor` without requiring an
  /// `@AppActor` commit, driving interactive `LiquidGlass` specular reflection at 120 Hz.
  public func setPointerPosition(_ position: SIMD2<Float>?) {
    if let p = position, p.x.isFinite && p.y.isFinite {
      activePointerPositionPt = p
    } else {
      activePointerPositionPt = nil
    }
  }

  /// Read-only snapshot of the `GPUEffectPayload` array emitted during the most recent frame.
  public var lastEffectPayloads: [GPUEffectPayload] {
    effectPayloadsScratch
  }

  /// Emits `NodeVisual.effectSpec` into `effectPayloadsScratch` and `instanceBuffer` for either
  /// the pre-background pass (`beforeBackground == true`) or post-background overlay pass.
  internal func emitNodeEffectIfNeeded(
    visual: NodeVisual,
    presented: PresentedNode,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    context: EmitContext,
    beforeBackground: Bool
  ) {
    guard let spec = visual.effectSpec,
      spec.drawsBeforeBackground == beforeBackground,
      rectPx.z > 0.0 && rectPx.w > 0.0 && opacity > 0.0
    else {
      return
    }
    if spec.animated {
      hasAnimatedEffects = true
    }

    if spec.kind == .liquidGlass, let containerID = spec.glassContainerID,
      tryPairWithPendingGlass(
        containerID: containerID,
        spec: spec,
        rectPt: rect,
        rectPx: rectPx,
        radiiPx: radiiPx,
        clipPx: clipPx,
        clipFade: clipFade,
        opacity: opacity,
        context: context
      )
    {
      return
    }

    let payload = buildEffectPayload(
      spec: spec,
      presented: presented,
      rect: rect,
      rectPx: rectPx,
      radiiPx: radiiPx,
      clipPx: clipPx,
      opacity: opacity,
      worldTransform: context.transform
    )
    let payloadIndex = effectPayloadsScratch.count
    let instanceIndex = instanceBuffer.count
    effectPayloadsScratch.append(payload)
    instanceBuffer.append(
      GPUInstance.effect(payloadIndex: payloadIndex, payload: payload, fade: clipFade)
    )

    if spec.kind == .liquidGlass, let containerID = spec.glassContainerID {
      let spacingPx = max(spec.glassContainerSpacing, 0.0) * scale
      if spacingPx > 0.0 {
        pendingGlassByContainerScratch[containerID] = PendingGlassPairSlot(
          payloadIndex: payloadIndex,
          instanceIndex: instanceIndex,
          rectPt: rect,
          rectPx: rectPx,
          clipPx: clipPx,
          clipFade: clipFade,
          opacity: opacity,
          layerScopeID: context.layerScopeID,
          isInteractive: spec.isInteractiveGlass,
          spacingPx: spacingPx,
          paired: false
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
    context: EmitContext
  ) -> Bool {
    guard var prev = pendingGlassByContainerScratch[containerID], !prev.paired else {
      return false
    }
    guard prev.layerScopeID == context.layerScopeID,
      prev.clipPx == clipPx && prev.clipFade == clipFade,
      abs(prev.opacity - opacity) < 1e-3
    else {
      return false
    }
    let spacingPx = max(max(prev.spacingPx, spec.glassContainerSpacing * scale), 0.0)
    guard spacingPx > 0.0,
      prev.payloadIndex < effectPayloadsScratch.count,
      prev.instanceIndex < instanceBuffer.count
    else {
      return false
    }
    let dx = max(
      max(prev.rectPx.x - (rectPx.x + rectPx.z), rectPx.x - (prev.rectPx.x + prev.rectPx.z)),
      0.0
    )
    let dy = max(
      max(prev.rectPx.y - (rectPx.y + rectPx.w), rectPx.y - (prev.rectPx.y + prev.rectPx.w)),
      0.0
    )
    let edgeDist = (dx * dx + dy * dy).squareRoot()
    guard edgeDist <= spacingPx * 2.5 else {
      return false
    }
    var merged = effectPayloadsScratch[prev.payloadIndex]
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
    effectPayloadsScratch[prev.payloadIndex] = merged

    var inst = instanceBuffer[prev.instanceIndex]
    inst.rect = merged.drawBounds
    instanceBuffer[prev.instanceIndex] = inst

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
    guard localPtr.x.isFinite && localPtr.y.isFinite else {
      return SIMD2(-1.0, -1.0)
    }
    return SIMD2(
      min(max((localPtr.x - rect.x) / rect.width, 0.0), 1.0),
      min(max((localPtr.y - rect.y) / rect.height, 0.0), 1.0)
    )
  }

  private func buildEffectPayload(
    spec: NodeEffectSpec,
    presented: PresentedNode,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    opacity: Float,
    worldTransform: HitTransform
  ) -> GPUEffectPayload {
    let resolved = resolveEffectParams(
      spec: spec, presented: presented, rect: rect, worldTransform: worldTransform
    )
    var bars0 = SIMD4<Float>.zero
    var bars1 = SIMD4<Float>.zero
    var bars2 = SIMD4<Float>.zero
    var bars3 = SIMD4<Float>.zero
    if let liveBars = spec.liveBars {
      (bars0, bars1, bars2, bars3) = liveBars.snapshotSIMD()
    }
    return GPUEffectPayload(
      rect: rectPx,
      radii: radiiPx,
      clip: clipPx,
      kind: spec.kind,
      phase: spec.kind == .liquidGlass ? .backdrop : spec.phase,
      style: spec.style,
      customShaderID: spec.customShaderID,
      time: Float(lastTimestamp ?? 0.0),
      intensity: resolved.intensity,
      radius: resolved.radiusPx,
      opacity: opacity,
      params: resolved.params,
      color0: spec.color0.simd,
      color1: spec.color1.simd,
      color2: spec.color2.simd,
      color3: spec.color3.simd,
      siblingRect: .zero,
      siblingRadii: .zero,
      bars0: bars0,
      bars1: bars1,
      bars2: bars2,
      bars3: bars3
    )
  }

  private func resolveEffectParams(
    spec: NodeEffectSpec,
    presented: PresentedNode,
    rect: LayoutRect,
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
      case .liquidGlass:
        (spec.param0 > 0.0 ? spec.param0 : 14.0) * scale
      case .meshGradient, .pulse, .shimmer:
        spec.speed
      default:
        spec.param0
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
