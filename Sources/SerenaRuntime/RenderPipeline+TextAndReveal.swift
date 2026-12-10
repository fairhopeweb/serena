import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRender

extension RenderPipeline {
  internal func applyRevealClipIfNeeded(
    presented: PresentedNode,
    rect: LayoutRect,
    context: EmitContext
  ) -> EmitContext {
    guard presented.revealEdge != .none && presented.revealProgress < 0.999 else {
      return context
    }
    let p = Float(min(max(presented.revealProgress, 0.0), 1.0))
    let feather = Float(max(presented.revealFeather, 0.0))
    let revealRect: LayoutRect
    var widthsPx = SIMD4<Float>.zero
    var originsPx = SIMD4<Float>.zero

    switch presented.revealEdge {
    case .none:
      return context
    case .leading:
      let adv = rect.x + (rect.width + feather) * p
      let w = min(max(adv - rect.x, 0.0), rect.width)
      revealRect = LayoutRect(x: rect.x, y: rect.y, width: w, height: rect.height)
      widthsPx = SIMD4(0, 0, feather * scale, 0)
      originsPx = SIMD4(0, 0, adv * scale, 0)
    case .trailing:
      let adv = rect.x + rect.width - (rect.width + feather) * p
      let left = max(rect.x, min(adv, rect.x + rect.width))
      revealRect = LayoutRect(
        x: left, y: rect.y, width: max(rect.x + rect.width - left, 0.0), height: rect.height
      )
      widthsPx = SIMD4(feather * scale, 0, 0, 0)
      originsPx = SIMD4(adv * scale, 0, 0, 0)
    case .top:
      let adv = rect.y + (rect.height + feather) * p
      let h = min(max(adv - rect.y, 0.0), rect.height)
      revealRect = LayoutRect(x: rect.x, y: rect.y, width: rect.width, height: h)
      widthsPx = SIMD4(0, 0, 0, feather * scale)
      originsPx = SIMD4(0, 0, 0, adv * scale)
    case .bottom:
      let adv = rect.y + rect.height - (rect.height + feather) * p
      let top = max(rect.y, min(adv, rect.y + rect.height))
      revealRect = LayoutRect(
        x: rect.x, y: top, width: rect.width, height: max(rect.y + rect.height - top, 0.0)
      )
      widthsPx = SIMD4(0, feather * scale, 0, 0)
      originsPx = SIMD4(0, adv * scale, 0, 0)
    }

    var updated = context
    updated.clipPt = AppSession.intersectRect(context.clipPt, revealRect)
    if feather > 0.0 {
      var mergedWidths = context.clipFade.widthsPx
      var mergedOrigins = context.clipFade.originsPx
      for edge in 0..<4 where widthsPx[edge] > 0.0 {
        mergedWidths[edge] = widthsPx[edge]
        mergedOrigins[edge] = originsPx[edge]
      }
      updated.clipFade = ClipFadeContext(
        widthsPx: mergedWidths,
        originsPx: mergedOrigins,
        radiiPx: context.clipFade.radiiPx
      )
    }
    return updated
  }

  internal func emitNodeText(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float
  ) {
    guard rectPx.z > 0 && rectPx.w > 0 else { return }
    let dx = (rect.x + payload.contentInsetOrigin.x) * scale
    let dy = (rect.y + payload.contentInsetOrigin.y) * scale
    let tintColor: Color? =
      (payload.textContentTransition == .interpolate && presented.foregroundColor.alpha > 0.001)
      ? presented.foregroundColor
      : nil

    if let tt = payload.textTransition, presented.contentTransitionProgress < 0.999 {
      let t = Float(min(max(presented.contentTransitionProgress, 0.0), 1.0))
      if tt.mode == .interpolate {
        emitShiftedTextInstances(
          tt.outgoingInstances, dx: dx, dy: dy, clipPx: clipPx, clipFade: clipFade,
          opacity: opacity * (1.0 - t), tintColor: tintColor
        )
        emitShiftedTextInstances(
          tt.incomingInstances, dx: dx, dy: dy, clipPx: clipPx, clipFade: clipFade,
          opacity: opacity * t, tintColor: tintColor
        )
        return
      }
      emitShiftedTextInstances(
        tt.staticInstances, dx: dx, dy: dy, clipPx: clipPx, clipFade: clipFade,
        opacity: opacity, tintColor: nil
      )
      let rollClip = intersectPixelClip(clipPx, withRectPx: rectPx)
      let rollDist: Float = motionScene.reducedMotion ? 0.0 : (tt.lineHeightPx * 0.85)
      let dir: Float = tt.mode == .numericTextDown ? 1.0 : -1.0
      let outShiftY = dir * rollDist * t
      let inShiftY = -dir * rollDist * (1.0 - t)
      emitShiftedTextInstances(
        tt.outgoingInstances, dx: dx, dy: dy + outShiftY, clipPx: rollClip, clipFade: clipFade,
        opacity: opacity * (1.0 - t), tintColor: nil
      )
      emitShiftedTextInstances(
        tt.incomingInstances, dx: dx, dy: dy + inShiftY, clipPx: rollClip, clipFade: clipFade,
        opacity: opacity * t, tintColor: nil
      )
      return
    }

    let shared = payload.sharedTextInstances
    guard !shared.isEmpty else { return }
    emitShiftedTextInstances(
      shared.instances, dx: dx, dy: dy, clipPx: clipPx, clipFade: clipFade,
      opacity: opacity, tintColor: tintColor
    )
  }

  private func emitShiftedTextInstances(
    _ templates: [GPUInstance],
    dx: Float,
    dy: Float,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    tintColor: Color?
  ) {
    guard !templates.isEmpty && opacity > 0.001 else { return }
    let glyphKind = PrimitiveKind.glyph.shaderValue
    let tintSIMD = tintColor?.scaledOpacity(by: opacity).simd

    for template in templates {
      var inst = template
      inst.rect.x += dx
      inst.rect.y += dy
      if inst.params.y == glyphKind && inst.radii.w > 0 {
        inst.radii.x += dx
        inst.radii.y += dy
      }
      if let tintSIMD, inst.params.y == glyphKind {
        inst.fill = tintSIMD
      } else if opacity < 1.0 {
        inst.fill *= opacity
      }
      inst.clip = clipPx
      inst.fade = clipFade
      instanceBuffer.append(inst)
    }
  }

  private func intersectPixelClip(
    _ clipPx: SIMD4<Float>,
    withRectPx rectPx: SIMD4<Float>
  ) -> SIMD4<Float> {
    let rx0 = rectPx.x
    let ry0 = rectPx.y
    let rx1 = rectPx.x + rectPx.z
    let ry1 = rectPx.y + rectPx.w
    if clipPx == GPUInstance.noClip {
      return SIMD4(rx0, ry0, rx1, ry1)
    }
    let x0 = max(clipPx.x, rx0)
    let y0 = max(clipPx.y, ry0)
    let x1 = max(x0, min(clipPx.z, rx1))
    let y1 = max(y0, min(clipPx.w, ry1))
    return SIMD4(x0, y0, x1, y1)
  }
}

extension RenderPipeline {
  internal func reconcileLoopAttachments(
    _ attachments: [(nodeID: MotionNodeID, specs: [LoopSpec])],
    isIncremental: Bool,
    updatedNodeIDs: [NodeID],
    removedNodeIDs: [NodeID],
    at timestamp: Double
  ) {
    if attachments.isEmpty && activeLoopNodeIDs.isEmpty {
      return
    }
    var seen: Set<MotionNodeID> = []
    seen.reserveCapacity(attachments.count)
    for item in attachments {
      seen.insert(item.nodeID)
      motionScene.setLoops(item.specs, for: item.nodeID, at: timestamp)
      activeLoopNodeIDs.insert(item.nodeID)
    }
    if !isIncremental {
      let stale = activeLoopNodeIDs.filter { !seen.contains($0) }
      for id in stale {
        motionScene.setLoops([], for: id, at: timestamp)
        activeLoopNodeIDs.remove(id)
      }
    } else if !activeLoopNodeIDs.isEmpty {
      for id in updatedNodeIDs {
        let mid = id.motionID
        if activeLoopNodeIDs.contains(mid) && !seen.contains(mid) {
          motionScene.setLoops([], for: mid, at: timestamp)
          activeLoopNodeIDs.remove(mid)
        }
      }
      for id in removedNodeIDs {
        let mid = id.motionID
        if activeLoopNodeIDs.contains(mid) && !seen.contains(mid) {
          motionScene.setLoops([], for: mid, at: timestamp)
          activeLoopNodeIDs.remove(mid)
        }
      }
    }
  }

  internal static func resolvedOwnOffset(
    visual: NodeVisual,
    presented: PresentedNode
  ) -> SIMD2<Float> {
    let ax = presented.offset.x.isFinite ? Float(presented.offset.x) : 0.0
    let ay = presented.offset.y.isFinite ? Float(presented.offset.y) : 0.0
    let live = visual.liveOffset?.value ?? .zero
    let lx = live.x.isFinite ? live.x : 0.0
    let ly = live.y.isFinite ? live.y : 0.0
    let ox = ax + lx
    let oy = ay + ly
    return SIMD2(ox.isFinite ? ox : 0.0, oy.isFinite ? oy : 0.0)
  }

  internal func emitBackdropBlurIfNeeded(
    presented: PresentedNode,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float
  ) {
    let sigma = Float(max(presented.backdropBlur, 0.0))
    guard sigma > 0.05 && rectPx.z > 0 && rectPx.w > 0 else { return }
    instanceBuffer.append(
      GPUInstance.backdropBlur(
        rect: rectPx,
        radii: radiiPx,
        sigma: sigma * scale,
        opacity: opacity,
        clip: clipPx,
        fade: clipFade
      )
    )
  }

  internal func resolvePresented(
    for payload: PresentedNodePayload,
    inExitingSubtree: Bool
  ) -> (PresentedNode, Bool)? {
    if let live = motionScene.presentedNode(id: payload.nodeID.motionID) {
      if !exitingNodeIDs.isEmpty || !scrollStates.isEmpty {
        lastPresentedByID[payload.nodeID] = live
      }
      return (live, true)
    }
    guard inExitingSubtree else { return nil }
    if var cached = lastPresentedByID[payload.nodeID] {
      cached.phase = .exiting
      return (cached, false)
    }
    let visual = payload.visual
    let radii = visual.cornerRadii
    let fallback = PresentedNode(
      id: payload.nodeID.motionID,
      rect: payload.layoutRect,
      opacity: Double(visual.opacity),
      scale: SIMD2(Double(visual.scale.x), Double(visual.scale.y)),
      rotation: Double(visual.rotationRadians),
      offset: SIMD2(Double(visual.offset.x), Double(visual.offset.y)),
      cornerRadii: SIMD4(Double(radii.x), Double(radii.y), Double(radii.z), Double(radii.w)),
      blur: Double(visual.layerBlurSigma),
      backdropBlur: Double(visual.backdropBlurSigma),
      fill: visual.background,
      borderColor: visual.borderColor,
      borderWidth: Double(visual.borderWidth),
      shadowColor: visual.shadowColor,
      shadowSigma: Double(visual.shadowSigma),
      shadowOffset: SIMD2(Double(visual.shadowOffset.x), Double(visual.shadowOffset.y)),
      phase: .exiting
    )
    return (fallback, false)
  }

  internal func enqueueDeferredScreenTravel(
    nodeID: NodeID,
    context: EmitContext,
    state: inout EncodeState
  ) {
    var visualTransforms: [DeferredAncestorTransform] = []
    if !context.transform.isIdentity {
      for frame in emitStackScratch where frame.transformInfo.hasTransform {
        visualTransforms.append(
          DeferredAncestorTransform(
            rect: frame.rect,
            scale: frame.transformInfo.scale,
            scalePivotPt: frame.transformInfo.scalePivotPt,
            rotation: frame.transformInfo.rotation,
            rotationPivotPt: frame.transformInfo.rotationPivotPt
          )
        )
      }
    }
    state.deferredScreenTravel.append(
      DeferredScreenTravelEntry(
        nodeID: nodeID,
        inheritedOffset: context.inheritedOffset,
        ancestorExitDelta: context.ancestorExitDelta,
        inheritedOpacity: context.inheritedOpacity,
        inEnteringSubtree: context.inEnteringSubtree,
        inExitingSubtree: context.inExitingSubtree,
        allowsHitTesting: context.allowsHitTesting,
        transform: context.transform,
        ancestorVisualTransforms: visualTransforms
      )
    )
  }

  internal func emitDeferredScreenTravelNodes(rootClip: LayoutRect, state: inout EncodeState) {
    let pendingTravel = state.deferredScreenTravel
    state.deferredScreenTravel.removeAll(keepingCapacity: true)
    for entry in pendingTravel {
      for layer in entry.ancestorVisualTransforms {
        instanceBuffer.append(
          GPUInstance.layerBegin(
            rect: scaledRect(layer.rect),
            opacity: 1.0,
            blurSigma: 0.0,
            isAdditive: false,
            rotation: layer.rotation,
            pivot: layer.rotationPivotPt * scale,
            scale: layer.scale,
            scalePivot: layer.scalePivotPt * scale,
            clip: GPUInstance.noClip,
            fade: .zero
          )
        )
      }
      let travelCtx = EmitContext(
        inheritedOffset: entry.inheritedOffset,
        ancestorExitDelta: entry.ancestorExitDelta,
        clipPt: rootClip,
        clipFade: .none,
        inheritedOpacity: entry.inheritedOpacity,
        inEnteringSubtree: entry.inEnteringSubtree,
        inExitingSubtree: entry.inExitingSubtree,
        allowsHitTesting: entry.allowsHitTesting,
        isVisuallyHidden: false,
        transform: entry.transform,
        ancestorClips: [],
        isDeferredScreenTravel: true
      )
      emitNodeSubtree(nodeID: entry.nodeID, context: travelCtx, depth: 0, state: &state)
      for _ in entry.ancestorVisualTransforms {
        instanceBuffer.append(GPUInstance.layerEnd())
      }
    }
  }
}
