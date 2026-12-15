import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaUI
import Testing

@testable import SerenaRuntime

@Suite("Glue contours, caret unions and translucent outlines")
struct PathCSGAndPreferenceOverlaySpikeTests {
  private typealias Point = SIMD2<Float>

  @Test("Collinear scanline bridges, drawnAbove subtraction and overlapping caret bases")
  func scanlineFuzz() {
    var seed: UInt32 = 17
    func sample(_ count: UInt32) -> Float {
      seed = seed &* 1_664_525 &+ 1_013_904_223
      return Float(seed % count)
    }
    for trial in 0..<80 {
      let width = 24 + sample(20)
      let x = sample(6)
      let box = LayoutRect(x: x, y: 4, width: width, height: 12)
      let body = Path(box)
      let base = x + 3 + sample(12)
      var caret = Path()
      caret.addLines([Point(base, 4), Point(base + 3, 0), Point(base + 6, 4)])
      caret.closeSubpath()
      var rows = Path()
      var sections: [LayoutRect] = []
      for i in 0..<10 {
        let row = LayoutRect(x: x, y: 14 + Float(i), width: width - sample(10), height: 1)
        rows.addRect(row)
        if i.isMultiple(of: 3) { rows.addRect(row) }
        sections.append(row)
      }
      let result = body.union(rows).union(caret)
      let cut = LayoutRect(x: x, y: 4, width: width, height: 11)
      let below = result.subtracting(Path(cut))
      let overlap = rows.intersection(body)
      func inside(_ p: Point, _ r: LayoutRect) -> Bool {
        p.x >= r.x && p.x < r.x + r.width && p.y >= r.y && p.y < r.y + r.height
      }
      for _ in 0..<120 {
        let p = Point(sample(50) + 0.37, sample(26) + 0.51)
        let bridge = sections.contains { inside(p, $0) }
        let tip = p.y < 4 && abs(p.x - base - 3) < p.y * 0.75
        let expected = inside(p, box) || tip || bridge
        guard result.contains(p) == expected, below.contains(p) == (expected && !inside(p, cut)),
          overlap.contains(p) == (bridge && inside(p, box))
        else {
          Issue.record("Incorrect Boolean contour in trial \(trial) at \(p)")
          return
        }
      }
    }
  }

  @Test("Rounded drawnAbove subtracts the full top and leaves a one-point lower overlap")
  func drawnAbove() {
    for size in 8...25 {
      let radius = Float(size) / 2
      let bounds = LayoutRect(x: 4, y: 3, width: 66, height: 32)
      let whole = Path(roundedRect: bounds, cornerRadius: radius)
      let top = Path(LayoutRect(x: 4, y: 3, width: 66, height: 16))
      let inner = Path(
        roundedRect: LayoutRect(x: 5, y: 4, width: 64, height: 30), cornerRadius: radius - 1)
      let cutout = inner.union(whole.intersection(top))
      let below = Path(
        roundedRect: LayoutRect(x: 4, y: 39, width: 59, height: 32), cornerRadius: radius)
      var outline = whole
      outline.addPath(below)
      let neck = Path(LayoutRect(x: 14, y: 29, width: 36, height: 16))
      outline.addPath(neck)
      let visible = outline.normalized(using: .winding).subtracting(cutout)
      #expect(!visible.contains(Point(36, 3.5)))
      #expect(!visible.contains(Point(36, 33.5)))
      #expect(visible.contains(Point(36, 34.5)))
      #expect(visible.contains(Point(36, 36.5)))
      #expect(visible.contains(Point(36, 48)))
      #expect(!visible.containsStroked(Point(36, 39), style: .init(lineWidth: 0.5)))
    }
  }

  @Test("Repeated sloped edges coalesce before generating crossing events")
  func repeatedSlopes() {
    let contour = Path { $0.addLines([Point(0, 0), Point(10, 10), Point(20, 0)]) }
    var path = Path()
    for _ in 0..<3_000 { path.addPath(contour) }
    #expect(path.normalized().contains(Point(10, 4)))
    #expect(path.normalized(using: .evenOdd).isEmpty)
  }

  @Test("A shared point keeps independent contours, nested holes and crossings")
  func normalization() {
    let oval = Path(ellipseIn: LayoutRect(x: 0, y: 0, width: 18, height: 24))
    let unitScale = oval.normalized()
    #expect(oval.normalized(scale: 4).elements.count > unitScale.elements.count)
    #expect(oval.normalized(scale: .nan) == unitScale)
    let box = Path(LayoutRect(x: 0, y: 0, width: 16, height: 16))
    let neighbor = Path(LayoutRect(x: 16, y: 16, width: 4, height: 4))
    let touching = box.union(neighbor)
    #expect(touching.elements.filter { $0 == .closeSubpath }.count == 2)
    #expect(box.subtracting(box).isEmpty)
    #expect(box.intersection(neighbor).isEmpty)
    var double = box
    double.addPath(box)
    #expect(double.normalized(using: .evenOdd).isEmpty)
    #expect(double.normalized(using: .winding).contains(Point(8, 8)))
    var bow = Path()
    bow.addLines([Point(2, 2), Point(14, 14), Point(2, 14), Point(14, 2)])
    let cut = box.subtracting(bow)
    #expect(!cut.contains(Point(8, 4)))
    #expect(cut.contains(Point(4, 8)))
    #expect(cut.normalized().contains(Point(4, 8)))
    #expect(cut.union(bow).subtracting(box).isEmpty)
    let ring = box.subtracting(Path(LayoutRect(x: 2, y: 2, width: 12, height: 12)))
    #expect(ring.contains(Point(1, 1)))
    #expect(!ring.contains(Point(8, 8)))
    #expect(!ring.normalized().contains(Point(8, 8)))
  }

  @Test("Caps, miter limit, bevels, round joins, seam-spanning dashes and trim")
  func strokeGeometry() {
    let corner = Path { $0.addLines([Point(0, 0), Point(10, 0), Point(10, 10)]) }
    let miter = StrokeStyle(lineWidth: 4)
    #expect(corner.containsStroked(Point(11.8, -1.8), style: miter))
    #expect(!corner.containsStroked(Point(11.8, -1.8), style: .init(lineWidth: 4, miterLimit: 1)))
    #expect(corner.containsStroked(Point(11.3, -1.3), style: .init(lineWidth: 4, lineJoin: .round)))
    #expect(
      !corner.containsStroked(Point(11.3, -1.3), style: .init(lineWidth: 4, lineJoin: .bevel)))
    #expect(!corner.containsStroked(Point(-1, 0), style: miter))
    #expect(corner.containsStroked(Point(-1.9, 1.9), style: .init(lineWidth: 4, lineCap: .square)))
    #expect(!corner.containsStroked(Point(-1.9, 1.9), style: .init(lineWidth: 4, lineCap: .round)))
    let closed = Path(LayoutRect(x: 0, y: 0, width: 10, height: 10))
    let seam = StrokeStyle(lineWidth: 2, dash: [6, 4], dashPhase: -7)
    let outline = closed.strokedPath(seam)
    #expect(outline.contains(Point(-0.7, -0.7)))
    #expect(!outline.contains(Point(4, 0)))
    let dotted = StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0, 3])
    #expect(corner.containsStroked(Point(3, 0), style: dotted))
    #expect(!corner.containsStroked(Point(4.5, 0), style: dotted))
    let part = corner.trimmedPath(from: 0.25, to: 0.75)
    #expect(
      part.elements == [.move(to: Point(5, 0)), .line(to: Point(10, 0)), .line(to: Point(10, 5))])
    #expect(corner.trimmedPath(from: .nan, to: 1).isEmpty)
    #expect(!corner.containsStroked(Point(5, 0), style: .init(lineWidth: .infinity)))
  }

  @Test("A trimmed, styled Shape samples a periodic dash offset without re-lowering")
  @AppActor
  func styledShape() async throws {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let scene = Path { $0.addLines([Point(0, 8), Point(64, 8)]) }
      .trim(from: 0.25, to: 0.75)
      .stroke(Color.white, style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
      .frame(width: 64, height: 16)
      .loopEffect(property: .lineDashPhase, from: 0, to: 8, duration: 1, waveform: .sawtooth)
    let host = await SerenaAppHost.start(root: scene, width: 64, height: 16, transparent: true)
    try await host.commitAndRender(at: 0)
    let pipeline = host.pipeline
    let start = await pipeline.framebuffer()
    let commit = await pipeline.lastCommitID
    #expect(start.pixel(x: 2, y: 8).a == 0)
    #expect(start.pixel(x: 18, y: 8).a == 255)
    try await host.renderFrame(at: 0.5)
    let sample = await pipeline.framebuffer()
    #expect(sample.pixel(x: 18, y: 8).a == 0)
    #expect(sample.pixel(x: 22, y: 8).a == 255)
    #expect(await pipeline.lastCommitID == commit)
  }

  @Test("Render-clock dash phases change pixels while the committed tree stays fixed")
  @AppActor
  func loop() async throws {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let scene = Canvas { ctx, _ in
      let path = Path { $0.addLines([Point(0, 8), Point(64, 8)]) }
      ctx.stroke(
        path, with: .color(.white),
        style: StrokeStyle(lineWidth: 4, dash: [4, 4]))
    }.frame(width: 64, height: 16)
      .loopEffect(property: .lineDashPhase, from: 0, to: 8, duration: 1, waveform: .sawtooth)
    for reduced in [false, true] {
      let host = await SerenaAppHost.start(
        root: scene, width: 64, height: 16, reducedMotion: reduced, transparent: true)
      try await host.commitAndRender(at: 0)
      let pipeline = host.pipeline
      let first = await pipeline.framebuffer()
      let commit = await pipeline.lastCommitID
      #expect(first.pixel(x: 2, y: 8).a == 255)
      #expect(first.pixel(x: 6, y: 8).a == 0)
      #expect(await pipeline.hasActiveAnimations == !reduced)
      try await host.renderFrame(at: 0.5)
      let middle = await pipeline.framebuffer()
      #expect((middle == first) == reduced)
      try await host.renderFrame(at: 1)
      #expect(await pipeline.framebuffer() == first)
      #expect(await pipeline.lastCommitID == commit)
    }
  }
}

extension PathCSGAndPreferenceOverlaySpikeTests {
  @Test("0.5 pt joins, dashing, trim and affine gradient masks on each available backend")
  @RenderActor
  func pixels() throws {
    let width = 128
    let height = 80
    let globals = GlobalsUniform(viewport: SIMD2(128, 80))
    let ctx = drawing()
    var instances = UniqueArray<GPUInstance>()
    CanvasEmitter.emitPrimitives(
      ctx.primitives, textInstances: [:], resolvedImages: [:],
      rect: LayoutRect(x: 0, y: 0, width: 128, height: 80), scale: 1,
      clipPx: GPUInstance.noClip, clipFade: .zero, opacity: 1, into: &instances)
    var reference = SerenaRefBackend(width: width, height: height, clearColor: .zero)
    reference.submit(globals: globals, instances: instances.span)
    let frame = reference.framebuffer
    for x in 3..<125 {
      #expect(abs(Int(frame.pixel(x: x, y: 4).a) - 64) <= 1)
    }
    let joined = (47..<72).flatMap { y in (96..<124).map { x in frame.pixel(x: x, y: y).a } }
    #expect(joined.contains { $0 > 32 })
    #expect(joined.allSatisfy { $0 <= 128 })
    #expect(frame.pixel(x: 5, y: 20).a == 0)
    #expect(frame.pixel(x: 12, y: 20).r > frame.pixel(x: 31, y: 20).r)
    #expect(frame.pixel(x: 54, y: 20).r > frame.pixel(x: 66, y: 20).r)
    #expect(frame.pixel(x: 98, y: 14) != frame.pixel(x: 98, y: 26))
    #expect(abs(Int(frame.pixel(x: 25, y: 53).a) - 128) <= 1)
    #expect(frame.pixel(x: 82, y: 70).a > 0)
    #expect(frame.pixel(x: 82, y: 48).a == 0)
    var hardware = 0
    for preference in [GPUBackendPreference.metal, .wgpu] {
      let backend = try SerenaGPUBackend(
        width: width, height: height, executionMode: .automatic, backendPreference: preference)
      defer { backend.closeGPUResources() }
      guard backend.isUsingHardwareGPU else { continue }
      hardware += 1
      try backend.submit(globals: globals, instances: instances.span)
      let rendered = try backend.captureFramebuffer()
      let diff = PixelDiff.compare(frame, rendered, channelTolerance: 2)
      #expect(diff.maxChannelDelta <= 2, "\(preference) mismatched \(diff.mismatchedPixels) pixels")
    }
    if GPUTestEnvironment.requiresGPU {
      #expect(hardware > 0)
      #if os(macOS) && SerenaMetal
        if WebGPUDynamicLoader.isBundledStaticAvailable { #expect(hardware == 2) }
      #endif
    }
  }

  private func drawing() -> GraphicsContext {
    var ctx = GraphicsContext()
    let hairline = Path { path in
      path.addLines((0...31).map { Point(2 + 4 * Float($0), 4.5) })
    }
    let gray = Color.black.scaledOpacity(by: 0.5)
    ctx.stroke(hairline, with: .color(gray), style: StrokeStyle(lineWidth: 0.5, lineJoin: .round))
    let joins = Path {
      $0.addLines([Point(98, 66), Point(105, 51), Point(112, 66), Point(119, 51)])
    }
    ctx.stroke(joins, with: .color(gray), style: StrokeStyle(lineWidth: 0.5, lineJoin: .round))
    let ramp = Gradient(colors: [.white, .red, .black])
    let rect = Path(LayoutRect(x: 0, y: 0, width: 16, height: 24))
    ctx.withLayer { layer in
      layer.clip(to: Path(LayoutRect(x: 8, y: 8, width: 28, height: 24)))
      layer.translateBy(x: 4, y: 8)
      layer.scaleBy(x: 2, y: 1)
      layer.fill(rect, with: .linearGradient(ramp, startPoint: .zero, endPoint: Point(16, 0)))
    }
    ctx.withLayer { layer in
      layer.concatenate(.init(a: 2, c: 0.1, tx: 37, ty: 8))
      layer.fill(
        rect, with: .radialGradient(ramp, center: Point(8, 12), startRadius: 0, endRadius: 7))
    }
    ctx.withLayer { layer in
      layer.translateBy(x: 110, y: 12)
      layer.rotate(by: .degrees(90))
      layer.fill(rect, with: .conicGradient(ramp, center: Point(8, 12)))
    }
    ctx.opacity = 0.5
    ctx.withLayer { layer in
      layer.fillRect(Point(8, 44), size: Point(24, 16), color: .white)
      layer.fillRect(Point(16, 44), size: Point(24, 16), color: .white)
    }
    ctx.opacity = 1
    let arc = Circle().trim(from: 0, to: 0.5)
      .path(in: LayoutRect(x: 70, y: 47, width: 24, height: 24))
    ctx.stroke(arc, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round))
    let dashed = Path { $0.addLines([Point(8, 38), Point(120, 38)]) }
    ctx.stroke(dashed, with: .color(.white), style: StrokeStyle(lineWidth: 1, dash: [4, 3, 2]))
    return ctx
  }
}

extension PathCSGAndPreferenceOverlaySpikeTests {
  private enum Bounds: PreferenceKey {
    static let defaultValue: LayoutRect = .zero
    static func reduce(value: inout LayoutRect, nextValue: () -> LayoutRect) {
      value = nextValue()
    }
  }

  @Test("Cached geometry feeds the first background frame including named-space offsets")
  @AppActor
  func preferenceBackground() async throws {
    let content = VStack(alignment: .leading, spacing: 0) {
      Box().frame(width: 5, height: 9)
      ObservedSubtree(id: "layer") {
        GeometryReader { proxy in
          Box().preference(key: Bounds.self, value: proxy.frame(in: .named("local")))
        }
        .frame(width: 52, height: 18).id("source")
        .backgroundPreferenceValue(Bounds.self) { rect in
          Box().frame(width: rect.width, height: rect.y).id("measured")
        }
      }
    }
    .coordinateSpace(name: "local")
    let root = VStack(alignment: .leading, spacing: 0) {
      Box().frame(width: 10, height: 10)
      content
    }
    let host = await SerenaAppHost.start(root: root, width: 150, height: 100)
    _ = await host.commit(at: 0)
    let initial = try #require(host.layoutRect(forKey: "measured"))
    #expect(host.layoutRect(forKey: "source")?.y == 19)
    #expect(initial.size == SIMD2(52, 9))
    #expect(!host.needsCommit)
    _ = await host.commit(at: 1)
    #expect(host.evaluationCount(forSubtree: "layer") == 1)
    #expect(host.layoutRect(forKey: "measured") == initial)
  }
}
