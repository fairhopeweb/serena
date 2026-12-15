import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaPerf
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaRuntime
@testable import SerenaUI

@Suite("Vector geometry, shader parity and steady-state rendering")
struct VectorRenderingRegressionTests {
  private typealias Point = SIMD2<Float>

  @Test("Dashed round outlines survive normalization, hit testing and filling")
  func strokedRoundTrip() {
    let circle = Path(ellipseIn: LayoutRect(x: 0, y: 0, width: 100, height: 100))
    let style = StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round, dash: [4, 4])
    let outline = circle.strokedPath(style, scale: 2)
    #expect(circle.containsStroked(Point(100, 50), style: style, scale: 2))
    for path in [outline, outline.normalized(scale: 2)] {
      #expect(path.contains(Point(100, 50)))
      #expect(!path.contains(Point(50, 50)))
      let contours = PathTessellator.flatten(path.elements, forFill: true, scale: 2)
      #expect(!contours.isEmpty)
      #expect(contours.allSatisfy { $0.points.count <= PathTessellator.maxPointsPerSubpath })
      var ctx = GraphicsContext()
      ctx.displayScale = 2
      ctx.fill(path, with: .color(.white))
      #expect(!ctx.primitives.isEmpty)
    }
  }

  @Test("Trims preserve curves through layout and device-scale flattening")
  func preciseTrim() throws {
    let path = Path {
      $0.move(to: .zero)
      $0.addQuadCurve(to: Point(16, 0), control: Point(8, 8))
    }
    let half = path.trim(from: 0, to: 0.5).path(in: .zero)
    #expect(half.elements == [.move(to: .zero), .quadCurve(to: Point(8, 4), control: Point(4, 4))])
    let contours = PathTessellator.flatten(half.elements, forFill: true, scale: 4)
    let points = try #require(contours.first?.points)
    for (p, q) in zip(points, points.dropFirst()) {
      let mid = (p + q) * 0.5
      let error = abs(mid.x - mid.x * mid.x / 16 - mid.y)
      #expect(error * 4 <= 0.08)
    }
    let cubic = Path {
      $0.move(to: .zero)
      $0.addCurve(to: Point(16, 0), control1: Point(0, 8), control2: Point(16, 8))
    }.trimmedPath(from: 0.5, to: 1)
    #expect(
      cubic.elements == [
        .move(to: Point(8, 6)),
        .curve(to: Point(16, 0), control1: Point(12, 6), control2: Point(16, 4)),
      ])
  }

  @Test("Continuous capsule and rounded rectangle contours track analytic corner coverage")
  func continuousCorners() {
    for width: Float in [100, 180] {
      let bounds = LayoutRect(x: 0, y: 0, width: width, height: 100)
      let capsule = Capsule(style: .continuous).path(in: bounds)
      #expect(!capsule.contains(Point(14, 14)))
      let half = Point(width * 0.5, 50)
      for radius: Float in [16, 40, 50] {
        let path = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: bounds)
        if radius == 50 { #expect(path == capsule) }
        let lines = PathTessellator.flatten(path.elements, forFill: true, scale: 2)
        for y in 0..<50 {
          for x in 0..<Int(half.x) {
            let p = Point(Float(x) + 0.5, Float(y) + 0.5)
            let distance = UberSDF.sdRounded(
              point: p - half, half: half, radii: SIMD4(repeating: -radius))
            if abs(distance) > 0.1 && Path.contains(p, in: lines) != (distance < 0) {
              Issue.record(
                "Continuous corner mismatch at \(p), radius \(radius), distance \(distance)")
              return
            }
          }
        }
      }
    }
  }

  @Test("Changing dash phase reuses the same immutable mesh bank and instance capacity")
  @RenderActor
  func dashAllocation() {
    let line = Path { $0.addLines([Point(0, 8), Point(64, 8)]) }
    var context = GraphicsContext()
    context.animatesDashes = true
    context.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
    let snapshot = context
    guard case .drawing(let a) = context.primitives.first, case .dash(let bank) = a.command,
      case .drawing(let b) = snapshot.primitives.first, case .dash(let shared) = b.command
    else {
      Issue.record("Expected one animated stroke")
      return
    }
    #expect(bank === shared)
    #expect(bank.frameCount == 64)
    #expect(bank.triangleCount <= 65_536)
    var instances = UniqueArray<GPUInstance>(capacity: 64)
    let bounds = LayoutRect(x: 0, y: 0, width: 64, height: 16)
    var phase = 0.0
    var changes = 0
    var previous: SIMD4<Float> = .zero
    let delta = AllocationGate.measure(warmup: 4, iterations: 120) {
      instances.removeAll()
      CanvasEmitter.emitPrimitives(
        snapshot.primitives, textInstances: [:], resolvedImages: [:], rect: bounds, scale: 1,
        clipPx: GPUInstance.noClip, clipFade: .zero, opacity: 1, dashPhase: phase, into: &instances)
      phase += 0.125
      if !instances.isEmpty, instances[0].rect != previous {
        previous = instances[0].rect
        changes += 1
      }
    }
    #expect(changes > 100)
    if delta.hasCumulativeCounter {
      #expect(delta.cumulativeAllocations == 0)
      #expect(delta.cumulativeAllocatedBytes == 0)
    }
  }

  @Test("Interrupted phase refinement keeps the previous complete loop and tight bounds")
  func dashBudget() {
    let path = Path { $0.addLines([Point(0, 8), Point(64, 8)]) }
    let lines = PathTessellator.flatten(path.elements)
    let budget = PathFill.DashBudget()
    // Three phases fit, exhausting the allowance part way through the four-phase level.
    budget.steps = 52
    let mesh = CanvasDrawing.Dash(color: .white, cycle: 8, scale: 1, pointCount: 2) { delta in
      let style = StrokeStyle(lineWidth: 2, dash: [4, 4], dashPhase: Float(delta))
      let contours = PathStroke.outline(lines, style: style, scale: 1, budget: budget)
      guard !budget.failed else { return nil }
      return PathFill.triangles(contours, style: .winding, color: .white, budget: budget)
    }
    #expect(budget.failed)
    #expect(mesh.frameCount == 2)
    #expect(mesh.triangleCount == 32)
    #expect(mesh.edges == SIMD4(0, 7, 64, 9))
    var stationary = GraphicsContext()
    stationary.stroke(path, with: .color(.white), style: .init(lineWidth: 2, dash: [4, 4]))
    #expect(stationary.primitives.count == 16)
    for primitive in stationary.primitives {
      if case .drawing = primitive { Issue.record("A static dash retained a phase table") }
    }
  }

  @Test("Transformed draws fold opacity and allocate only content-sized masks and ramps")
  @RenderActor
  func smallTargetBudget() {
    let bounds = LayoutRect(x: 0, y: 0, width: 1920, height: 1080)
    var ctx = GraphicsContext()
    ctx.opacity = 0.5
    ctx.scaleBy(x: 2, y: 2)
    for i in 0..<100 {
      ctx.fillRect(Point(Float(i) * 8, 8), size: Point(4, 4), color: .white)
    }
    var instances = UniqueArray<GPUInstance>()
    CanvasEmitter.emitPrimitives(
      ctx.primitives, textInstances: [:], resolvedImages: [:], rect: bounds, scale: 1,
      clipPx: GPUInstance.noClip, clipFade: .zero, opacity: 1, into: &instances)
    #expect(instances.count == 100)
    #expect(instances[0].rect == SIMD4(0, 16, 8, 8))
    #expect(instances[0].fill.w == 0.5)
    var planner = LayerPlanner()
    _ = planner.plan(instances: instances.span, viewport: Point(1920, 1080))
    #expect(planner.active.isEmpty)
    ctx.primitives.removeAll()
    ctx.clip(to: Path(bounds))
    let ramp = Gradient(colors: [.red, .blue])
    for i in 0..<100 {
      let box = LayoutRect(x: 8 * Float(i), y: 20, width: 4, height: 4)
      ctx.fill(Path(box), with: .linearGradient(ramp, startPoint: .zero, endPoint: Point(800, 0)))
    }
    instances.removeAll()
    CanvasEmitter.emitPrimitives(
      ctx.primitives, textInstances: [:], resolvedImages: [:], rect: bounds, scale: 1,
      clipPx: GPUInstance.noClip, clipFade: .zero, opacity: 1, into: &instances)
    _ = planner.plan(instances: instances.span, viewport: Point(1920, 1080))
    let bytes = planner.active.compactMap { $0?.bytes }.reduce(0, +)
    #expect(bytes > 0)
    #expect(bytes <= 300 * 64 * 64 * 8)
  }
}

extension VectorRenderingRegressionTests {
  @RenderActor
  private func verify(_ ctx: GraphicsContext, size: Int = 16) throws -> RGBA8Framebuffer {
    let globals = GlobalsUniform(viewport: Point(repeating: Float(size)))
    var instances = UniqueArray<GPUInstance>()
    CanvasEmitter.emitPrimitives(
      ctx.primitives, textInstances: [:], resolvedImages: [:],
      rect: LayoutRect(x: 0, y: 0, width: Float(size), height: Float(size)), scale: 1,
      clipPx: GPUInstance.noClip, clipFade: .zero, opacity: 1, into: &instances)
    for i in instances.indices {
      let item = instances[i]
      for vector in [item.rect, item.radii, item.fill, item.border, item.params, item.uv] {
        #expect(vector.x.isFinite && vector.y.isFinite && vector.z.isFinite && vector.w.isFinite)
      }
    }
    var ref = SerenaRefBackend(width: size, height: size, clearColor: .zero)
    ref.submit(globals: globals, instances: instances.span)
    let frame = ref.framebuffer
    var hardware = 0
    for preference in [GPUBackendPreference.metal, .wgpu] {
      let backend = try SerenaGPUBackend(
        width: size, height: size, executionMode: .automatic, backendPreference: preference)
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
    return frame
  }

  @Test("Full-bleed linear, radial and conic ramps reach the outer pixels on every backend")
  @RenderActor
  func fullBleed() throws {
    let colors = Gradient(colors: [.red, .blue])
    let paints: [GraphicsContext.Shading] = [
      .linearGradient(colors, startPoint: .zero, endPoint: Point(16, 0)),
      .radialGradient(colors, center: Point(8, 8), startRadius: 0, endRadius: 12),
      .conicGradient(colors, center: Point(8, 8)),
    ]
    for paint in paints {
      var ctx = GraphicsContext()
      ctx.fill(Path(LayoutRect(x: 0, y: 0, width: 16, height: 16)), with: paint)
      let frame = try verify(ctx)
      for edge in [0, 15] {
        #expect(frame.pixel(x: edge, y: 8).a == 255)
        #expect(frame.pixel(x: 8, y: edge).a == 255)
      }
    }
  }

  @Test("Nonfinite ramp centers, stop channels and transformed overflow cannot poison shader lanes")
  @RenderActor
  func invalidRamp() throws {
    let box = Path(LayoutRect(x: 0, y: 0, width: 16, height: 16))
    let bad = Color(red: .nan, green: .infinity, blue: -.infinity)
    var ctx = GraphicsContext()
    ctx.fill(
      box,
      with: .radialGradient(
        Gradient(colors: [bad, .white]), center: Point(.infinity, .nan), startRadius: 0,
        endRadius: 8))
    var clean = GraphicsContext()
    clean.fill(
      box,
      with: .radialGradient(
        Gradient(colors: [.black, .white]), center: .zero, startRadius: 0, endRadius: 8))
    let rendered = try verify(ctx)
    let expected = try verify(clean)
    #expect(rendered == expected)
    ctx.primitives.removeAll()
    ctx.translateBy(x: 2, y: 2)
    ctx.scaleBy(x: 1.5, y: 1)
    ctx.fill(
      box,
      with: .radialGradient(
        Gradient(colors: [.white, .blue]), center: Point(.greatestFiniteMagnitude, 0),
        startRadius: 0, endRadius: 8))
    let overflow = try verify(ctx)
    #expect(overflow.pixel(x: 8, y: 8).a == 0)
  }

  @Test("Inserting a collinear vertex cannot darken a translucent diagonal hairline")
  @RenderActor
  func diagonalHairlines() throws {
    for cap in [StrokeStyle.LineCap.butt, .round] {
      var frames: [RGBA8Framebuffer] = []
      for midpoint in [false, true] {
        let diagonal = Path { path in
          path.move(to: Point(1.25, 1.25))
          if midpoint { path.addLine(to: Point(9.25, 9.25)) }
          path.addLine(to: Point(17.25, 17.25))
        }
        var ctx = GraphicsContext()
        ctx.opacity = 0.5
        ctx.stroke(
          diagonal, with: .color(.black),
          style: StrokeStyle(
            lineWidth: 0.5, lineCap: cap, lineJoin: .round))
        let frame = try verify(ctx, size: 20)
        for i in 6...12 {
          #expect(abs(Int(frame.pixel(x: i, y: i).a) - 64) <= 1)
        }
        frames.append(frame)
      }
      #expect(frames[0] == frames[1])
    }
  }
}
