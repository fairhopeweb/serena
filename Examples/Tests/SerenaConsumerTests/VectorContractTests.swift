import Serena
import Testing

@Suite("Drawing with the Serena umbrella")
struct VectorContractTests {
  @Test("A clipped gradient and moving hairline share one outline")
  @AppActor
  func callout() async throws {
    let body = Path(LayoutRect(x: 3, y: 8, width: 56, height: 24))
    var caret = Path()
    caret.addLines([SIMD2(26, 8), SIMD2(30, 3), SIMD2(34, 8)])
    caret.closeSubpath()
    let outline = body.union(caret).normalized(using: .winding)
    let pen = StrokeStyle(lineWidth: 0.5, lineJoin: .round, dash: [5, 3])
    #expect(outline.contains(SIMD2(30, 6)))
    #expect(!outline.containsStroked(SIMD2(30, 8), style: pen))
    let loop = LoopSpec(
      property: .lineDashPhase, from: 0, to: 8, duration: 1,
      waveform: .sawtooth, autoreverses: false)
    let view = Canvas { context, size in
      context.withLayer { layer in
        layer.clip(to: outline)
        layer.opacity = 0.75
        layer.fill(
          body,
          with: .linearGradient(
            Gradient(colors: [.red, .white]),
            startPoint: .zero, endPoint: size))
      }
      context.stroke(outline, with: .color(.white), style: pen)
    }
    .frame(width: 64, height: 40)
    .loopEffect(loop)
    let app = await SerenaAppHost.start(
      root: view, width: 64, height: 40, reducedMotion: false, preferNativeWebGPU: false)
    _ = try await app.commitAndRender(at: 0)
    _ = try await app.renderFrame(at: 0.25)
    #expect(!app.needsCommit)
  }
}
