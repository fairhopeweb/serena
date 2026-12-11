import SerenaImage
import SerenaRender
import Testing

@Suite("Phase 37 Bounded Monochrome SMIL Animated SVG Icons")
struct Phase37AnimatedSVGTests {
  @Test("SMILIconCompiler enforces strict 32KB, 16-animation, and 32-keyframe safety limits")
  func compilerBoundsAndMalformedSafety() throws {
    // Reject empty input.
    #expect(throws: AnimatedSVGError.emptyInput) {
      _ = try SMILIconCompiler.compile("")
    }

    // Reject > 32,768 bytes.
    let huge = "<svg viewBox=\"0 0 24 24\">" + String(repeating: " ", count: 32_800) + "</svg>"
    do {
      _ = try SMILIconCompiler.compile(huge)
      Issue.record("Expected exceedsByteLimit error for >32KB SVG")
    } catch AnimatedSVGError.exceedsByteLimit(let count) {
      #expect(count > SMILIconCompiler.maxSVGBytes)
    }

    // Reject > 16 animations.
    var manyAnims = "<svg viewBox=\"0 0 24 24\"><g>"
    for _ in 0..<17 {
      manyAnims += "<animate attributeName=\"opacity\" from=\"0\" to=\"1\" dur=\"1s\"/>"
    }
    manyAnims += "</g></svg>"
    #expect(throws: AnimatedSVGError.exceedsAnimationLimit(17)) {
      _ = try SMILIconCompiler.compile(manyAnims)
    }

    // Reject > 32 keyframe values.
    let vals = (0..<33).map { String(Double($0) / 32.0) }.joined(separator: ";")
    let tooManyKeys = """
      <svg viewBox="0 0 24 24"><rect x="2" y="2" width="20" height="20">
        <animate attributeName="opacity" values="\(vals)" dur="1s"/>
      </rect></svg>
      """
    #expect(throws: AnimatedSVGError.exceedsKeyframeLimit(33)) {
      _ = try SMILIconCompiler.compile(tooManyKeys)
    }

    // Malformed durations / unknown attributes are safely skipped without crashing.
    let malformed = """
      <svg viewBox="0 0 24 24"><rect x="2" y="2" width="20" height="20">
        <animate attributeName="opacity" from="0" to="1" dur="-5s"/>
        <animate attributeName="opacity" from="0" to="1" dur="not-a-time"/>
        <animate attributeName="unknown-attr" from="0" to="1" dur="1s"/>
      </rect></svg>
      """
    let safeIcon = try SMILIconCompiler.compile(malformed)
    #expect(safeIcon.animations.isEmpty)
    #expect(safeIcon.frameState(at: 0.0) == .finished)
  }

  @Test("SMIL evaluates translate/scale/rotate/opacity/stroke-dashoffset & linear/discrete/spline")
  func transformAttributeAndCalcModeEvaluation() throws {
    let svg = """
      <svg viewBox="0 0 24 24">
        <g>
          <animateTransform attributeName="transform" type="translate"
            from="0 0" to="10 20" dur="2s" calcMode="linear"/>
          <animateTransform attributeName="transform" type="scale"
            values="1 1;2 2;3 3" dur="3s" calcMode="discrete"/>
          <animateTransform attributeName="transform" type="rotate"
            values="0 12 12;180 12 12" keyTimes="0;1"
            calcMode="spline" keySplines="0.42 0 0.58 1" dur="1s" fill="freeze"/>
          <animate attributeName="opacity" from="0.2" to="1.0" dur="1s" begin="0.5s" fill="freeze"/>
          <animate attributeName="stroke-dashoffset" from="0" to="-40" dur="2s"/>
          <circle cx="12" cy="12" r="8" fill="none" stroke="white" stroke-width="2"
            stroke-dasharray="20 10"/>
        </g>
      </svg>
      """
    let icon = try SMILIconCompiler.compile(svg)
    #expect(icon.animations.count == 5)

    // At t = 1.0: translate is halfway (5, 10); discrete scale is in bucket 1 -> (2, 2);
    // spline rotate finished and frozen at 180; opacity is halfway (0.6); dashoffset is -20.
    let at1 = icon.evaluate(at: 1.0)
    #expect(at1.count == 5)
    #expect(abs(at1[0].values[0] - 5.0) < 1e-4 && abs(at1[0].values[1] - 10.0) < 1e-4)
    #expect(at1[1].values == [2.0, 2.0])
    #expect(abs(at1[2].values[0] - 180.0) < 1e-3)
    #expect(abs(at1[3].values[0] - 0.6) < 1e-4)
    #expect(abs(at1[4].values[0] - (-20.0)) < 1e-4)

    // Spline midpoint at t = 0.25 (ease-in-out should trail linear 45 deg).
    let atQuarter = icon.evaluate(at: 0.25)
    let rotQuarter = atQuarter[2].values[0]
    #expect(rotQuarter > 5.0 && rotQuarter < 45.0)
  }

  @Test("AnimatedIconFrameState accurately reports .waitingUntil, .moving, and .finished")
  func frameStateTransitions() throws {
    let delayedDiscrete = """
      <svg viewBox="0 0 24 24"><rect x="4" y="4" width="16" height="16">
        <animate attributeName="opacity" values="0.2;0.6;1.0"
          dur="3s" begin="1s" calcMode="discrete" repeatCount="1"/>
      </rect></svg>
      """
    let discreteIcon = try SMILIconCompiler.compile(delayedDiscrete)
    #expect(discreteIcon.frameState(at: 0.0) == .waitingUntil(1.0))
    #expect(discreteIcon.frameState(at: 1.1) == .waitingUntil(2.0))
    #expect(discreteIcon.frameState(at: 2.2) == .waitingUntil(3.0))
    #expect(discreteIcon.frameState(at: 3.1) == .waitingUntil(4.0))
    #expect(discreteIcon.frameState(at: 4.5) == .finished)

    let smoothFinite = """
      <svg viewBox="0 0 24 24"><rect x="4" y="4" width="16" height="16">
        <animate attributeName="opacity" from="0" to="1" dur="1s" begin="0.5s" repeatCount="2"/>
      </rect></svg>
      """
    let smoothIcon = try SMILIconCompiler.compile(smoothFinite)
    #expect(smoothIcon.frameState(at: 0.2) == .waitingUntil(0.5))
    #expect(smoothIcon.frameState(at: 0.6) == .moving)
    #expect(smoothIcon.frameState(at: 2.4) == .moving)
    #expect(smoothIcon.frameState(at: 2.6) == .finished)
  }

  @Test("Rasterization produces distinct frames, double-buffered cache skips identical uploads")
  func rasterizationAndTileCacheProbing() throws {
    let spinnerSVG = """
      <svg viewBox="0 0 24 24" width="24" height="24">
        <g fill="none" stroke="white" stroke-width="2.5" stroke-linecap="round">
          <animateTransform attributeName="transform" type="rotate"
            from="0 12 12" to="360 12 12" dur="1s" repeatCount="indefinite"/>
          <circle cx="12" cy="12" r="8" stroke-dasharray="28 24">
            <animate attributeName="stroke-dashoffset" from="0" to="-52" dur="1s"
              repeatCount="indefinite"/>
          </circle>
        </g>
      </svg>
      """
    let icon = try SMILIconCompiler.compile(spinnerSVG)
    let cache = AnimatedIconTileCache(maxEntries: 8)
    let size = (width: 32, height: 32)

    let f0 = try cache.renderFrame(icon: icon, at: 0.0, size: size)
    #expect(f0.changed == true)
    #expect(f0.state == .moving)
    #expect(f0.framebuffer.bytes.contains { $0 > 0 })

    // Re-rendering identical timestamp hits double-buffered skip (changed == false).
    let f0Repeat = try cache.renderFrame(icon: icon, at: 0.0, size: size)
    #expect(f0Repeat.changed == false)
    #expect(cache.skippedUploadCount == 1)

    // Advancing time produces visibly distinct pixels.
    let fQuarter = try cache.renderFrame(icon: icon, at: 0.25, size: size)
    #expect(fQuarter.changed == true)
    #expect(fQuarter.framebuffer.bytes != f0.framebuffer.bytes)

    // Forward pixel-change probing locates the next distinct quantized frame.
    let nextChange = try cache.probeNextPixelChange(
      icon: icon, from: 0.0, step: 0.05, maxSteps: 10, size: size
    )
    #expect(nextChange != nil && (nextChange ?? 0.0) > 0.0)
  }

  @Test("Blocker 2: Adversarial stroke-dasharray/dashoffset DoS inputs terminate safely")
  func dashDoSRegressionGuards() throws {
    let tinyPattern = Array(repeating: "0.00001", count: 20).joined(separator: " ")
    let svgTiny = """
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
        <path d="M 2 12 L 22 12" fill="none" stroke="white" stroke-width="2"
              stroke-dasharray="\(tinyPattern)"/>
      </svg>
      """
    let fbTiny = try SVGRasterizer.rasterize(
      Array(svgTiny.utf8), targetSize: (width: 24, height: 24)
    )
    #expect(fbTiny.width == 24 && fbTiny.height == 24)

    let svgStall = """
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100000 100">
        <path d="M 0 50 L 100000 50" fill="none" stroke="white" stroke-width="4"
              stroke-dasharray="0 0.001"/>
      </svg>
      """
    let fbStall = try SVGRasterizer.rasterize(
      Array(svgStall.utf8), targetSize: (width: 32, height: 32)
    )
    #expect(fbStall.width == 32 && fbStall.height == 32)

    let svgOverflow = """
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
        <path d="M 2 12 L 22 12" fill="none" stroke="white" stroke-width="2"
              stroke-dasharray="3e38 3e38" stroke-dashoffset="-1"/>
      </svg>
      """
    let fbOverflow = try SVGRasterizer.rasterize(
      Array(svgOverflow.utf8), targetSize: (width: 24, height: 24)
    )
    #expect(fbOverflow.width == 24 && fbOverflow.height == 24)
  }

  @Test("AnimatedIconTileCache refreshes LRU order on hit and SMILAnimation sanitizes init")
  func tileCacheLRUAndAnimationSanitization() throws {
    let svgA = """
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">
        <rect x="2" y="2" width="12" height="12" fill="white">
          <animate attributeName="opacity" from="0.2" to="1" dur="1s" repeatCount="indefinite"/>
        </rect>
      </svg>
      """
    let svgB = """
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">
        <circle cx="8" cy="8" r="5" fill="white">
          <animate attributeName="opacity" from="0.3" to="1" dur="1s" repeatCount="indefinite"/>
        </circle>
      </svg>
      """
    let svgC = """
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">
        <line x1="2" y1="8" x2="14" y2="8" stroke="white" stroke-width="2">
          <animate attributeName="opacity" from="0.4" to="1" dur="1s" repeatCount="indefinite"/>
        </line>
      </svg>
      """
    let iconA = try SMILIconCompiler.compile(svgA)
    let iconB = try SMILIconCompiler.compile(svgB)
    let iconC = try SMILIconCompiler.compile(svgC)
    let cache = AnimatedIconTileCache(maxEntries: 2)
    let size = (width: 16, height: 16)

    _ = try cache.renderFrame(icon: iconA, at: 0.2, size: size)
    _ = try cache.renderFrame(icon: iconB, at: 0.2, size: size)
    // Touch A so B becomes least-recently-used.
    let hitA = try cache.renderFrame(icon: iconA, at: 0.2, size: size)
    #expect(hitA.changed == false)
    // Inserting C should evict B while retaining A.
    _ = try cache.renderFrame(icon: iconC, at: 0.2, size: size)
    let stillCachedA = try cache.renderFrame(icon: iconA, at: 0.2, size: size)
    #expect(stillCachedA.changed == false)

    let badAnim = SMILAnimation(
      targetTagIndex: 0, target: .attribute(.opacity), begin: -5.0, duration: 0.0,
      repeatCount: .indefinite, calcMode: .linear, fill: .freeze,
      values: [[0.2], [0.8]], keyTimes: [0.0], keySplines: []
    )
    #expect(badAnim.duration > 1e-4 && badAnim.begin == 0.0 && badAnim.keyTimes.count == 2)
  }
}
