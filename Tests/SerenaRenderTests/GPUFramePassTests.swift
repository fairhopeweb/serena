import SerenaCore
import SerenaRender
import Testing

@Suite("Shared GPU pass scheduling")
struct GPUFramePassTests {
  private let rect = SIMD4<Float>(0, 0, 16, 16)

  @Test("Backdrop splits clear once; inline effects and nested composites stay in draw passes")
  func backdropSplits() throws {
    let draw = GPUEffectPayload(rect: rect, kind: .glow)
    let glass = GPUEffectPayload(rect: rect, kind: .liquidGlass, phase: .backdrop)
    let instances: [GPUInstance] = [
      .backdropBlur(rect: rect, sigma: 2), .effect(payloadIndex: 1, payload: glass),
      .effect(payloadIndex: 0, payload: draw), .layerBegin(),
      .backdropBlur(rect: rect, sigma: 2), .layerEnd(), .effect(payloadIndex: 2, payload: glass),
    ]
    let plan = LayerFramePlan(scopes: [scope(index: 17, begin: 3, end: 5, depth: 0)])
    var composites: [GPUInstance] = []
    let layers = try GPUPreparedLayers<Int>(
      instances: instances.span, composites: &composites, layerPlan: plan, maxDim: 64
    ) { _, _, _ in (0, true) }
    var steps: [String] = []
    try layers.encodeTarget(
      range: 0..<7, clear: true, instances: instances, effects: [draw, glass]
    ) { step in
      switch step {
      case .layer: steps.append("dependent layer")
      case .draw(let range, let clear): steps.append("draw \(range) \(clear)")
      case .blur(let index): steps.append("blur \(index)")
      case .effect(let index, _): steps.append("effect \(index)")
      }
    }
    #expect(steps == ["draw 0..<0 true", "blur 0", "effect 1", "draw 2..<7 false"])
    #expect(layers.compositeIndices[17] == 7)
  }

  @Test("Only resident cache hits skip rendering; children run before parents")
  func layerOrder() throws {
    let instances: [GPUInstance] = [
      .layerBegin(), .layerBegin(), .layerEnd(), .layerBegin(), .layerEnd(), .layerEnd(),
    ]
    let plan = LayerFramePlan(scopes: [
      scope(index: 3, begin: 0, end: 5, depth: 0),
      scope(index: 5, begin: 1, end: 2, depth: 1),
      scope(index: 7, begin: 3, end: 4, depth: 1),
      scope(index: 9, begin: 8, end: 10, depth: 1),
    ])
    var composites: [GPUInstance] = []
    let layers = try GPUPreparedLayers<UInt64>(
      instances: instances.span, composites: &composites, layerPlan: plan, maxDim: 64
    ) { id, _, _ in (id, id == 7) }
    var order: [UInt64] = []
    try layers.renderIsolated(
      isRendered: { _, _ in true }, encode: { _, id, _, _, _ in order.append(id) }
    )
    #expect(order == [7, 3])
    #expect(composites.count == 3)
    order.removeAll()
    try layers.renderIsolated(
      isRendered: { _, _ in false }, encode: { _, id, _, _, _ in order.append(id) }
    )
    #expect(order == [5, 7, 3])
  }

  @Test("Active draws split only on page conflicts, composites, effects and structural markers")
  func activeDraws() throws {
    let draw = GPUEffectPayload(rect: rect, kind: .glow)
    let glass = GPUEffectPayload(rect: rect, kind: .liquidGlass, phase: .backdrop)
    func glyph(_ page: Float, outline: Float = 0) -> GPUInstance {
      GPUInstance(
        rect: rect, radii: SIMD4(0, 0, 0, outline),
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, page, 1)
      )
    }
    let instances: [GPUInstance] = [
      glyph(1), .image(rect: rect, uv: rect, pageIndex: 4), glyph(2, outline: 1),
      glyph(2), .image(rect: rect, uv: rect, pageIndex: 5),
      .image(rect: rect, uv: rect, pageIndex: 6),
      .layerBegin(), glyph(8), .layerEnd(), .layerBegin(), .layerEnd(),
      .effect(payloadIndex: 0, payload: draw), .effect(payloadIndex: 1, payload: glass),
      .backdropBlur(rect: rect, sigma: 1), glyph(.nan),
    ]
    var composites: [GPUInstance] = []
    let layers = try GPUPreparedLayers<Int>(
      instances: instances.span, composites: &composites,
      layerPlan: LayerFramePlan(scopes: [scope(index: 5, begin: 6, end: 8, depth: 0)]),
      maxDim: 64
    ) { _, _, _ in (44, true) }
    var draws: [String] = []
    try layers.encodeActivePass(range: 0..<15, instances: instances, effects: [draw, glass]) {
      step in
      switch step {
      case .external: Issue.record("Unexpected external image")
      case .primitives(let range, let glyph, let image):
        draws.append("\(range):\(glyph),\(image)")
      case .composite(let index, let texture, _): draws.append("layer \(index):\(texture)")
      case .effect(let index, let slot): draws.append("effect \(index):\(slot)")
      }
    }
    #expect(
      draws == [
        "0..<3:1,4", "3..<5:2,5", "5..<6:0,6", "layer 15:44", "effect 11:0", "14..<15:-1,0",
      ])
  }

  @Test("A missing parent texture rebuilds children before they can be marked skipped")
  func missingParentResidency() {
    var planner = LayerPlanner()
    let key = LayerCacheKey(nodeID: 77, signature: 1)
    let instances: [GPUInstance] = [
      .layerBegin(rect: rect, cacheKey: key), .layerBegin(rect: rect, opacity: 0.5),
      GPUInstance(rect: rect, fill: SIMD4(1, 0, 0, 1)), .layerEnd(), .layerEnd(),
    ]
    let viewport = SIMD2<Float>(200, 140)
    let first = planner.plan(instances: instances.span, viewport: viewport)
    let cached = planner.plan(instances: instances.span, viewport: viewport) { _, _ in true }
    #expect(cached.scopes[0].isCached)
    #expect(cached.scopes[1].disposition == .skip)
    let invalid = planner.plan(instances: instances.span, viewport: viewport) { _, _ in false }
    #expect(invalid.scopes[0].disposition.isRender)
    #expect(invalid.scopes[1].disposition.isRender)
    #expect(invalid.scopes[0].disposition.targetID == first.scopes[0].disposition.targetID)
  }

  @Test(
    "A fractional translation rebuilds nested layers when pixel coverage grows",
    arguments: [48, 64])
  func fractionalCacheExtent(width: Int) {
    var planner = LayerPlanner()
    let key = LayerCacheKey(nodeID: 87, signature: 1)
    for x: Float in [0, 0.5, 1.5] {
      let instances: [GPUInstance] = [
        .layerBegin(rect: SIMD4(x, 0, Float(width), 64), cacheKey: key),
        .layerBegin(rect: SIMD4(x + 8, 8, 24, 24), opacity: 0.75),
        .roundedRect(rect: SIMD4(x + 10, 10, 20, 20), fill: .white), .layerEnd(), .layerEnd(),
      ]
      let plan = planner.plan(instances: instances.span, viewport: SIMD2(100, 80)) { _, size in
        #expect(size == SIMD2(width + 1, 64))
        return true
      }
      #expect(plan.scopes[0].isCached == (x == 1.5))
      #expect(plan.scopes[1].disposition.isRender == (x != 1.5))
    }
  }

  @Test("Dual-filter blur blends exactly once while walking back up the pyramid")
  func dualFilter() throws {
    var levels: [Int] = []
    var weights: [Float] = []
    let result = try GPUFramePasses.dualFilter(source: 128, sigma: 7) { src, fine, level, weight in
      levels.append(level)
      weights.append(weight)
      return fine ?? src / 2
    }
    #expect(result == 64)
    #expect(levels == [0, 1, 2, 1, 0])
    #expect(weights.count == 5 && weights[3] > 0 && weights[3] < 1 && weights[4] == 1)
  }

  @Test("Damage clamps scissors and clears exposed pixels even without matching draws")
  func clippedDamage() throws {
    let rects = [PixelRect(x0: -1, y0: 2, x1: 10, y1: 30), PixelRect(x0: 40, y0: 0, x1: 60, y1: 1)]
    var clips: [PixelRect] = []
    try GPUFramePasses.renderDamage(
      instances: Span<GPUInstance>(), rects: rects, width: 16, height: 16
    ) {
      clip, ranges in
      clips.append(clip)
      #expect(ranges.isEmpty)
    }
    #expect(clips == [PixelRect(x0: 0, y0: 2, x1: 10, y1: 16)])
  }

  private func scope(index: Int, begin: Int, end: Int, depth: Int) -> PlannedLayerScope {
    let disposition: LayerDisposition =
      depth == 0
      ? .render(rect: rect, targetID: UInt64(index), cache: nil)
      : .cached(rect: rect, targetID: UInt64(index), cache: nil)
    return PlannedLayerScope(
      index: index, beginIndex: begin, endIndex: end, parentIndex: nil, depth: depth,
      disposition: disposition, blurSigma: 0, blendMode: .normal, isTurned: false
    )
  }
}
