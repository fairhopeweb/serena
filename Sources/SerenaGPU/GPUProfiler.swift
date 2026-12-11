internal import SerenaRef
internal import SerenaRender

extension SerenaGPUBackend {
  internal var retainedLayerTargetIDs: Set<UInt64> {
    var ids: Set<UInt64> = []
    for target in layerPlanner.active {
      if let t = target { ids.insert(t.id) }
    }
    for target in layerPlanner.retained {
      ids.insert(target.id)
    }
    return ids
  }

  internal func executeSoftwareReference(
    width: Int,
    height: Int,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload] = [],
    plan: GPUFramePlan,
    planEncodeMs: Double
  ) -> GPUSubmitTimings {
    let submitStart = GPUClock.now()
    if referenceBackend.framebuffer.width != width
      || referenceBackend.framebuffer.height != height
    {
      referenceBackend.framebuffer = RGBA8Framebuffer(width: width, height: height)
    }
    referenceBackend.submit(
      globals: globals, instances: instances, effectPayloads: effectPayloads
    )
    currentFramebuffer = referenceBackend.framebuffer
    hasCurrentFramebuffer = true
    offscreenReadbackPending = false
    let submitMs = GPUClock.elapsedMs(since: submitStart)
    var renderedLayerCount = 0
    for scope in plan.layerPlan.scopes where scope.disposition.isRender {
      renderedLayerCount += 1
    }
    let drawCallCount = instances.isEmpty ? 0 : (1 + renderedLayerCount)
    return GPUSubmitTimings(
      uploadMs: 0.0,
      encodeMs: planEncodeMs,
      submitMs: submitMs,
      readbackMs: 0.0,
      totalGpuMs: planEncodeMs + submitMs,
      commandBufferCount: 0,
      drawCallCount: drawCallCount,
      layerPassCount: renderedLayerCount,
      instanceCount: instances.count,
      wasSkipped: false
    )
  }
}
