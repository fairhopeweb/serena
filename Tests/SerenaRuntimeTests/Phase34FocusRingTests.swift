import SerenaCore
import SerenaLayout
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaRuntime

@Suite("Phase 34 — Global Outset Focus Ring Rendering & GPU/Ref Parity")
struct Phase34FocusRingTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("GPUInstance ABI stays 128 bytes and NodeVisual sanitizes focusRing fields")
  func abiAndNodeVisualSanitization() {
    #expect(MemoryLayout<GPUInstance>.size == 128)

    var visual = NodeVisual(
      focusRingColor: Color(red: 0.2, green: 0.5, blue: 1.0, alpha: 0.9),
      focusRingWidth: -3.0,
      focusRingOutset: .nan
    )
    #expect(visual.focusRingWidth == 0)
    #expect(visual.focusRingOutset == 0)

    visual.focusRingWidth = .infinity
    visual.focusRingOutset = -2.0
    #expect(visual.focusRingWidth == 0)
    #expect(visual.focusRingOutset == 0)

    visual.focusRingWidth = 2.5
    visual.focusRingOutset = 2.0
    var copy = visual
    #expect(visual == copy)
    copy.focusRingOutset = 3.0
    #expect(visual != copy)
    copy.focusRingOutset = 2.0
    copy.focusRingWidth = 1.5
    #expect(visual != copy)
    copy.focusRingWidth = 2.5
    copy.focusRingColor = .clear
    #expect(visual != copy)
  }

  @Test("Outset focus halo renders outside node bounds on GPU & SerenaRef (delta <= 1)")
  func outsetFocusHaloGPUAndRefParity() async throws {
    let focusColor = Color(red: 0.02, green: 0.55, blue: 1.0, alpha: 1.0)
    let cardFill = Color(red: 0.92, green: 0.92, blue: 0.92, alpha: 1.0)
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(260), height: .points(140)),
      visual: NodeVisual(background: .black),
      children: [
        // Standard rounded node with outset focus ring & self clipToBounds.
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 30, left: 30),
            width: .points(80),
            height: .points(40)
          ),
          visual: NodeVisual(
            background: cardFill,
            cornerRadii: SIMD4(repeating: 6),
            clipToBounds: true,
            focusRingColor: focusColor,
            focusRingWidth: 2.5,
            focusRingOutset: 2.5
          ),
          children: [
            NodeDescriptor(
              id: 3,
              style: CompactStyle(width: .points(80), height: .points(40)),
              visual: NodeVisual(background: cardFill)
            )
          ]
        ),
        // Squircle node (negative corner radii) verifying squircle sign preservation.
        NodeDescriptor(
          id: 4,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 30, left: 150),
            width: .points(80),
            height: .points(40)
          ),
          visual: NodeVisual(
            background: cardFill,
            cornerRadii: SIMD4(repeating: -10),
            focusRingColor: focusColor,
            focusRingWidth: 2.5,
            focusRingOutset: 2.5
          )
        ),
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root, width: 260, height: 140, clearColor: .black
    )
    let diff = PixelDiff.compare(gpuFB, refFB, channelTolerance: 1)
    #expect(diff.maxChannelDelta <= 1)

    // Pixel 1.5 px OUTSIDE the left edge of node 2 (x = 28, y = 50): bright blue focus halo!
    let haloLeft = gpuFB.pixel(x: 28, y: 50)
    #expect(haloLeft.b > 200 && haloLeft.r < 80)

    // Pixel 1.5 px ABOVE top edge of node 2 (x = 70, y = 28): bright blue focus halo!
    let haloTop = gpuFB.pixel(x: 70, y: 28)
    #expect(haloTop.b > 200 && haloTop.r < 80)

    // Far outside halo (x = 20, y = 50): untouched black background.
    let farOutside = gpuFB.pixel(x: 20, y: 50)
    #expect(farOutside.r == 0 && farOutside.g == 0 && farOutside.b == 0)

    // Center of node 2 (x = 70, y = 50): bright card fill (focus ring does not fill interior).
    let interior = gpuFB.pixel(x: 70, y: 50)
    #expect(interior.r > 200 && interior.g > 200 && interior.b > 200)

    // Squircle node 4 top halo (x = 190, y = 28): crisp blue halo matching SerenaRef.
    let squircleHalo = gpuFB.pixel(x: 190, y: 28)
    #expect(squircleHalo.b > 200 && squircleHalo.r < 80)
  }

  @Test("Outset focus halo clips cleanly to ancestor clip bounds on GPU & SerenaRef")
  func outsetFocusHaloRespectsAncestorClip() async throws {
    let focusColor = Color(red: 0.02, green: 0.6, blue: 1.0, alpha: 1.0)
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(160), height: .points(100)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 20, left: 20),
            width: .points(80),
            height: .points(60)
          ),
          visual: NodeVisual(
            background: Color(red: 0.15, green: 0.15, blue: 0.15, alpha: 1.0), clipToBounds: true),
          children: [
            // Flush against left/top edge of clipped ancestor:
            // halo outside ancestor must be clipped.
            NodeDescriptor(
              id: 3,
              style: CompactStyle(
                position: .absolute,
                insets: PositionInsets(top: 0, left: 0),
                width: .points(50),
                height: .points(30)
              ),
              visual: NodeVisual(
                background: .white,
                focusRingColor: focusColor,
                focusRingWidth: 3.0,
                focusRingOutset: 3.0
              )
            )
          ]
        )
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root, width: 160, height: 100, clearColor: .black
    )
    let diff = PixelDiff.compare(gpuFB, refFB, channelTolerance: 1)
    #expect(diff.maxChannelDelta <= 1)

    // Outside ancestor clip on the left (x = 18, y = 35): strictly clipped to black.
    let clippedOutside = gpuFB.pixel(x: 18, y: 35)
    #expect(clippedOutside.r == 0 && clippedOutside.g == 0 && clippedOutside.b == 0)

    // Inside ancestor clip on the right of child (x = 71, y = 35): visible blue halo!
    let visibleInside = gpuFB.pixel(x: 71, y: 35)
    #expect(visibleInside.b > 200 && visibleInside.r < 80)
  }

  @Test("Blocker 2: Transformed maskChildIDs node closes isDstIn mask before outset focus halo")
  func transformedMaskedNodeFocusRingParity() async throws {
    let focusColor = Color(red: 0.02, green: 0.65, blue: 1.0, alpha: 1.0)
    let fillColor = Color(red: 0.95, green: 0.2, blue: 0.2, alpha: 1.0)
    // Center mask child covers inner 40x24 of the 80x48 node;
    // node is scaled 1.5x (120x72 around center).
    let maskChild = NodeDescriptor(
      id: 10,
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: 12, left: 20),
        width: .points(40),
        height: .points(24)
      ),
      visual: NodeVisual(background: .white)
    )
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(220), height: .points(160)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 56, left: 70),
            width: .points(80),
            height: .points(48)
          ),
          visual: NodeVisual(
            background: fillColor,
            scale: SIMD2(1.5, 1.5),
            scaleAnchor: SIMD2(0.5, 0.5),
            focusRingColor: focusColor,
            focusRingWidth: 3.0,
            focusRingOutset: 3.0
          ),
          maskDescriptor: [maskChild]
        )
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root, width: 220, height: 160, clearColor: .black
    )
    let diff = PixelDiff.compare(gpuFB, refFB, channelTolerance: 1)
    #expect(diff.maxChannelDelta <= 1)

    // Center (110, 80) is inside the mask -> red fill intact!
    let centerPx = gpuFB.pixel(x: 110, y: 80)
    #expect(centerPx.r > 200 && centerPx.b < 140)

    // Inside scaled node but OUTSIDE the 40x24 inner mask (e.g. x=60, y=80) -> masked to black!
    let maskedOutPx = gpuFB.pixel(x: 60, y: 80)
    #expect(maskedOutPx.r < 10 && maskedOutPx.g < 10 && maskedOutPx.b < 10)

    // Outside scaled node [50..170, 44..116] on the outset halo (x=47, y=80) -> crisp blue halo!
    let haloPx = gpuFB.pixel(x: 47, y: 80)
    #expect(haloPx.b > 200 && haloPx.r < 80)
  }

  @Test("Blocker 2: Non-transformed masked node focus ring scales with liveOpacity on GPU & Ref")
  func maskedNodeFocusRingLiveOpacityScaling() async throws {
    let focusColor = Color(red: 0.02, green: 0.65, blue: 1.0, alpha: 1.0)
    let liveAlpha = Live<Float>(0.35)
    let maskChild = NodeDescriptor(
      id: 20,
      style: CompactStyle(width: .points(60), height: .points(40)),
      visual: NodeVisual(background: .white, cornerRadii: SIMD4(repeating: 6))
    )
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(140), height: .points(100)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 30, left: 40),
            width: .points(60),
            height: .points(40)
          ),
          visual: NodeVisual(
            background: .white,
            liveOpacity: liveAlpha,
            focusRingColor: focusColor,
            focusRingWidth: 3.0,
            focusRingOutset: 3.0
          ),
          maskDescriptor: [maskChild]
        )
      ]
    )

    let (gpuFB, refFB) = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root, width: 140, height: 100, clearColor: .black
    )
    let diff = PixelDiff.compare(gpuFB, refFB, channelTolerance: 1)
    #expect(diff.maxChannelDelta <= 1)

    // Outset halo at (38, 50) must be dimmed by liveOpacity=0.35 (neither 0 nor full 255).
    let dimmedHalo = gpuFB.pixel(x: 38, y: 50)
    #expect(dimmedHalo.b > 60 && dimmedHalo.b < 200)
  }
}
