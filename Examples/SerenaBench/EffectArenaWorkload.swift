internal import SerenaRender

/// Publish and sample the same 336-byte live binding at two sites. Exercise the backend's
/// pass split, texture discovery, shader lookup, and per-draw offset decoding every frame.
internal struct EffectArenaWorkload {
  private let frame = EffectFrame()
  private let uniforms = EffectUniforms()
  private let registry = EffectRegistry()
  private let auxiliaryID: ExternalTextureID
  private let draw: GPUEffectPayload
  private let backdrop: GPUEffectPayload
  private let instances: [GPUInstance]
  private let layers: GPUPreparedLayers<Int>
  private var values = InlineArray<21, SIMD4<Float>>(repeating: .zero)

  init(auxiliaryID: ExternalTextureID) {
    self.auxiliaryID = auxiliaryID
    draw = GPUEffectPayload(
      rect: SIMD4(0, 0, 64, 64), kind: .custom,
      customShaderID: registry.register(name: "orb", safeMath: true))
    backdrop = GPUEffectPayload(
      rect: SIMD4(64, 0, 64, 64), kind: .custom, phase: .backdrop,
      customShaderID: registry.register(name: "backdrop", phase: .backdrop))
    let records: [GPUInstance] = [
      .effect(payloadIndex: 0, payload: draw),
      .effect(payloadIndex: 1, payload: backdrop),
    ]
    self.instances = records
    var composites: [GPUInstance] = []
    do {
      layers = try GPUPreparedLayers(
        instances: records.span, composites: &composites, layerPlan: .empty, maxDim: 128
      ) { _, _, _ in (0, true) }
    } catch {
      preconditionFailure("Unable to plan effect workload")
    }
  }

  mutating func encode(time: Float) -> UInt64 {
    values[20] = SIMD4(time, 1, 2, 3)
    precondition(uniforms.set(values.span))
    frame.reset()
    frame.append(draw, uniforms: uniforms, auxiliary0: auxiliaryID)
    frame.append(backdrop, uniforms: uniforms, auxiliary1: auxiliaryID)
    var bindings = 0
    var checksum: UInt64 = 0
    do {
      try frame.visitTextures(in: instances.span) { id in
        precondition(id == auxiliaryID)
        bindings += 1
      }
      try layers.encodeTarget(
        range: instances.indices, clear: true, instances: instances, effects: frame
      ) { step throws(SerenaGPUError) in
        switch step {
        case .draw(let range, _):
          try layers.encodeActivePass(range: range, instances: instances, effects: frame) { op in
            guard case .effect(_, let slot) = op else { preconditionFailure() }
            checksum &+= sample(frame[slot], slot: slot)
          }
        case .effect(let index, let payload):
          checksum &+= sample(payload, slot: index)
        case .blur, .layer:
          preconditionFailure("Unexpected blur or isolated layer")
        }
      }
    } catch {
      preconditionFailure("Effect encoding failed")
    }
    precondition(bindings == 2 && frame.arena.count == 42 && checksum != 0)
    return checksum
  }

  private func sample(_ payload: GPUEffectPayload, slot: Int) -> UInt64 {
    let offset = Int(payload.arenaOffset)
    precondition(offset == slot * 21 && payload.arenaCount == 21)
    guard let shader = registry.shader(for: payload.customShaderID) else {
      preconditionFailure("Missing benchmark shader")
    }
    precondition(shader.phase == payload.phase && shader.safeMath == (slot == 0))
    return UInt64(frame.arena[offset + 20].x.bitPattern) &+ shader.pipelineKey
  }
}
