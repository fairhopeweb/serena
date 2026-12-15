internal import SerenaCore
internal import SerenaRender

extension WebGPURenderer {
  var gpuResourceOwnerID: UInt64 { resources.owner.id }

  func gpuInventory() -> GPUResourceInventory {
    var result = GPUResourceInventory(ownerID: gpuResourceOwnerID)
    frameResources(layers: resources.layerTargetCache, scratch: []).record(
      in: &result, inFlight: false)
    result.record(resources.dummyGlyphTexture)
    result.record(resources.dummyImageTexture)
    result.record(resources.dummyOutlineTexture)
    result.record(resources.readbackTarget)
    result.record(resources.readbackBuffer)
    for submission in submissions { submission.record(in: &result, inFlight: true) }
    return result
  }

  /// WebGPU orders writes and reads on one queue. Only the empty-queue signal proves that all
  /// pending references can be released; bound outstanding snapshots even under continuous load.
  func collectSubmissions(wait: Bool) {
    guard !submissions.isEmpty else { return }
    if context.poll(wait: wait || submissions.count >= 3) {
      submissions.removeAll(keepingCapacity: true)
    }
  }

  func trackSubmission(plan: LayerFramePlan, scratch: [OwnedGPUTexture]) {
    let active = plan.layerTargetsToKeep(including: [])
    let layers = resources.layerTargetCache.filter { active.contains($0.key) }
    submissions.append(frameResources(layers: layers, scratch: scratch))
  }

  private func frameResources(layers: [UInt64: OwnedGPUTexture], scratch: [OwnedGPUTexture])
    -> GPUFrameResources<OwnedGPUTexture, OwnedGPUBuffer>
  {
    GPUFrameResources(
      layers: layers, glyphs: resources.glyphTextures, images: resources.imageTextures,
      outline: resources.outlineTexture, main: resources.mainLinearTarget,
      instance: resources.instanceBuffer, uniforms: uniformArena.chunks, scratch: scratch,
      external: resources.externalImages, effectArena: resources.effectBuffer)
  }

  func trimGPUResources(keeping ids: Set<UInt64>, hidden: Bool) {
    collectSubmissions(wait: true)
    pruneLayerTargets(keeping: ids)
    if hidden {
      resources.external.removeAll()
      resources.mainLinearTarget = nil
      resources.readbackTarget = nil
      resources.readbackBuffer = nil
      resources.instanceBuffer = nil
      resources.effectBuffer = nil
      invalidateRetainedState()
    }
  }
}
