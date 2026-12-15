import SerenaRender
import Testing

@Suite("Render effect arena")
struct EffectArenaTests {
  private let rect = SIMD4<Float>(0, 0, 64, 64)

  @Test("Bitwise transfer preserves 256-byte records, all waveform levels and packed integers")
  func layout() throws {
    func requireBitwise<T: BitwiseCopyable>(_: T.Type) {}
    requireBitwise(EffectSite.self)
    requireBitwise(GPUEffectPayload.self)
    #expect(MemoryLayout<GPUEffectPayload>.size == 256)
    #expect(MemoryLayout<GPUEffectPayload>.stride == 256)
    #expect(MemoryLayout<GPUEffectPayload>.offset(of: \.bars3) == 240)

    var values = InlineArray<64, SIMD4<Float>>(repeating: .zero)
    values[63] = SIMD4(Float(bitPattern: 0x7fc0_1234), -0.0, 1.0, 2.0)
    let uniforms = EffectUniforms()
    let published = uniforms.set(values.span)
    let unchanged = uniforms.set(values.span)
    #expect(published && !unchanged)
    let oversize = InlineArray<65, SIMD4<Float>>(repeating: .zero)
    let rejected = EffectUniforms(oversize.span)
    let changed = uniforms.set(oversize.span)
    #expect(rejected == nil && !changed && uniforms.count == 64)

    let bars = GPUEffectPayload(
      rect: rect, kind: .audioBars,
      bars0: SIMD4(0.0, 0.1, 0.2, 0.3), bars1: SIMD4(0.4, 0.5, 0.6, 0.7),
      bars2: SIMD4(0.8, 0.9, 1.0, 0.9), bars3: SIMD4(0.8, 0.7, 0.6, 0.5))
    let frame = EffectFrame()
    frame.append(bars, uniforms: uniforms)
    #expect(frame[0] == bars && frame.arena.isEmpty)
    #expect(frame[0].arenaOffset == 0 && frame[0].arenaCount == 0)
    let custom = GPUEffectPayload(rect: rect, kind: .custom, bars3: bars.bars3)
    frame.append(custom, uniforms: uniforms)
    frame.append(custom, uniforms: uniforms)
    #expect(frame.arena.count == 128)
    #expect(frame.arena[63].x.bitPattern == 0x7fc0_1234)
    #expect(frame.arena[127].y.bitPattern == 0x8000_0000)
    #expect(frame[2].bars3.x.bitPattern == 64 && frame[2].bars3.y.bitPattern == 64)
    let site = EffectSite(payload: frame[2])
    #expect(site.arenaOffset == 64 && site.arenaCount == 64)
    let frozenArena = EffectArenaSnapshot(frame.arena)
    let snapshot = try #require(frozenArena)
    let record = frame[2]
    frame.reset()
    frame.append(custom)
    #expect(frame[0].arenaCount == 0 && frame[0].arenaOffset == 0)
    #expect(frame.arena.count == 0)
    let bits = snapshot.withUniforms(for: record) { $0[63].x.bitPattern }
    #expect(bits == 0x7fc0_1234)
    var malformed = record
    malformed.bars3.x = Float(bitPattern: .max)
    let invalid = snapshot.withUniforms(for: malformed) { $0.count }
    malformed.bars3 = SIMD4(0, Float(bitPattern: 65_537), 0, 0)
    let truncated = snapshot.withUniforms(for: malformed) { $0.count }
    #expect(invalid == 0 && truncated == 0)
  }

  @Test("Growing and shrinking glass slices leave neighboring draws intact across resets")
  func glassGroups() {
    let frame = EffectFrame()
    let glass = GPUEffectPayload(rect: rect, kind: .liquidGlass)
    let other = GPUEffectPayload(rect: rect, kind: .custom)
    let values = InlineArray<64, SIMD4<Float>> { i in SIMD4(repeating: Float(i)) }
    let neighbor = InlineArray<1, SIMD4<Float>>(repeating: SIMD4(repeating: 100))
    for size in [2, 16, 64, 1, 0] {
      frame.reset()
      frame.append(glass)
      frame.append(other)
      let first = frame.writeUniforms(values.span.extracting(0..<size), at: 0)
      let second = frame.writeUniforms(neighbor.span, at: 1)
      #expect(first && second && frame.arena.count == size + 1)
      #expect(frame[0].arenaCount == size && frame[1].arenaOffset == size)
      let grew = frame.writeUniforms(values.span, at: 0)
      frame.updateGlass(at: 0, with: glass)
      #expect(grew && frame[0].arenaCount == 64)
      let start = Int(frame[0].arenaOffset)
      #expect(frame.arena[start + 63].x == 63)
      #expect(frame.arena[size].x == 100)
      let shrank = frame.writeUniforms(values.span.extracting(0..<2), at: 0)
      #expect(shrank && frame[0].arenaCount == 2)
      #expect(frame.arena[size].x == 100)
      let badIndex = frame.writeUniforms(values.span, at: Int.min)
      let oversized = InlineArray<65, SIMD4<Float>>(repeating: .zero)
      let tooMany = frame.writeUniforms(oversized.span, at: 0)
      #expect(!badIndex && !tooMany && frame[0].arenaCount == 2)
    }
  }

  @Test("A mutable effect invalidates every enclosing retained layer")
  func cachedAncestors() {
    let effect = GPUEffectPayload(rect: rect, kind: .custom)
    let nested: [GPUInstance] = [
      .layerBegin(rect: rect, opacity: 0.5, cacheKey: .init(nodeID: 1, signature: 1)),
      .layerBegin(rect: rect, opacity: 0.5, cacheKey: .init(nodeID: 2, signature: 2)),
      .effect(payloadIndex: 0, payload: effect), .layerEnd(), .layerEnd(),
    ]
    var planner = LayerPlanner()
    for _ in 0..<2 {
      let plan = planner.plan(instances: nested.span, viewport: SIMD2(64, 64)) { _, _ in true }
      #expect(plan.scopes.count == 2 && plan.scopes.allSatisfy { !$0.isCached })
    }
  }

  @Test("Registry collisions and math-mode changes cannot share pipelines")
  func registryKeys() throws {
    let registry = EffectRegistry()
    let id = registry.register(name: "test", mslFunction: "body")
    let first = try #require(registry.shader(for: id))
    registry.register(CustomEffectShader(id: .max, name: "reserved"))
    let next = registry.register(name: "next")
    #expect(id != next && next != 0 && registry.shader(for: id) === first)
    registry.register(CustomEffectShader(id: id, name: "test", mslFunction: "body", safeMath: true))
    let second = try #require(registry.shader(for: id))
    #expect(!first.safeMath && second.safeMath && first.pipelineKey != second.pipelineKey)
    registry.unregister(id)
    #expect(registry.shader(for: id) == nil)
  }
}
