import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

private func findNode(_ root: NodeDescriptor, key: String) -> NodeDescriptor? {
  if root.key == key { return root }
  for child in root.children {
    if let match = findNode(child, key: key) { return match }
  }
  return nil
}

@AppActor
private func tapAt(
  _ host: SerenaAppHost<some View>,
  point: SIMD2<Float>,
  at timestamp: Double
) async throws {
  try await host.dispatch(
    .pointer(PointerEvent(position: point, button: .primary, phase: .down, timestamp: timestamp)),
    at: timestamp
  )
  try await host.dispatch(
    .pointer(
      PointerEvent(position: point, button: .primary, phase: .up, timestamp: timestamp + 0.01)
    ),
    at: timestamp + 0.01
  )
}

@Suite("Phase 22 Wave 22B: Modifiers, Gestures, Accessibility, Typography, & Image")
struct Phase22SwiftUIParityModifiersTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test(".frame(maxWidth: .infinity, alignment:), zero-arg .padding(), & Edge.Set padding")
  @AppActor
  func frameInfinityAlignmentAndPaddingOverloads() async throws {
    let root = VStack(alignment: .center, spacing: 6) {
      Text("Lead")
        .id("lead-text")
        .frame(maxWidth: .infinity, alignment: .leading)
        .id("lead-frame")
      Text("Trail")
        .id("trail-text")
        .frame(maxWidth: .infinity, alignment: .trailing)
        .id("trail-frame")
      Box()
        .frame(width: 20, height: 10)
        .padding()
        .id("default-pad-box")
      Box()
        .frame(width: 20, height: 10)
        .padding(.horizontal, 14)
        .id("horiz-pad-box")
    }
    .frame(width: 300)

    let host = await SerenaAppHost.start(root: root, width: 320, height: 240, theme: .light)
    _ = await host.commit(at: 0.0)

    let leadFrame = try #require(host.layoutRect(forKey: "lead-frame"))
    let leadText = try #require(host.layoutRect(forKey: "lead-text"))
    let trailFrame = try #require(host.layoutRect(forKey: "trail-frame"))
    let trailText = try #require(host.layoutRect(forKey: "trail-text"))
    #expect(abs(leadFrame.width - 300) < 0.5)
    #expect(abs(leadText.x - leadFrame.x) < 0.5)
    #expect(abs(trailFrame.width - 300) < 0.5)
    #expect(abs((trailText.x + trailText.width) - (trailFrame.x + 300)) < 0.5)

    // Default padding uses theme.spacing.md (12pt on each side -> +24).
    let defaultPad = try #require(host.layoutRect(forKey: "default-pad-box"))
    #expect(abs(defaultPad.width - (20 + Theme.light.spacing.md * 2)) < 0.5)
    #expect(abs(defaultPad.height - (10 + Theme.light.spacing.md * 2)) < 0.5)

    let horizPad = try #require(host.layoutRect(forKey: "horiz-pad-box"))
    #expect(abs(horizPad.width - 48) < 0.5 && abs(horizPad.height - 10) < 0.5)
  }

  @Test(".offset, .allowsHitTesting(false), .contentShape, .hidden(), & .onTapGesture(count: 2)")
  @AppActor
  func offsetHitTestingContentShapeHiddenAndMultiTap() async throws {
    var behindTaps = 0
    var frontTaps = 0
    var transparentTaps = 0
    var hiddenTaps = 0

    let root = VStack(alignment: .leading, spacing: 8) {
      ZStack(alignment: .topLeading) {
        Box()
          .frame(width: 80, height: 30)
          .background(.blue)
          .onTapGesture { behindTaps += 1 }
          .id("behind-target")
        Box()
          .frame(width: 80, height: 30)
          .background(.red)
          .onTapGesture { frontTaps += 1 }
          .allowsHitTesting(false)
          .id("passthrough-front")
      }
      .frame(width: 80, height: 30)

      Box()
        .frame(width: 80, height: 30)
        .contentShape(Rectangle())
        .onTapGesture { transparentTaps += 1 }
        .id("transparent-shape-target")

      HStack(alignment: .top, spacing: 8) {
        Box()
          .frame(width: 60, height: 30)
          .background(.green)
          .onTapGesture { hiddenTaps += 1 }
          .hidden()
          .id("hidden-box")
        Box()
          .frame(width: 60, height: 30)
          .background(.yellow)
          .offset(x: 15, y: 10)
          .id("double-tap-box")
      }
    }
    .padding(10)

    let host = await SerenaAppHost.start(root: root, width: 300, height: 200)
    _ = try await host.commitAndRender(at: 0.0)
    let desc = host.lowerDescriptor()

    // .allowsHitTesting(false) lets taps pass through to underlying sibling.
    let behindRect = try #require(host.layoutRect(forKey: "behind-target"))
    try await tapAt(
      host,
      point: SIMD2(behindRect.x + 20, behindRect.y + 15),
      at: 0.1
    )
    #expect(behindTaps == 1 && frontTaps == 0)

    // .contentShape(Rectangle()) sets contentShapeRect and makes clear box tappable.
    #expect(findNode(desc, key: "transparent-shape-target")?.visual.contentShapeRect == true)
    let shapeRect = try #require(host.layoutRect(forKey: "transparent-shape-target"))
    try await tapAt(host, point: SIMD2(shapeRect.x + 20, shapeRect.y + 15), at: 0.2)
    #expect(transparentTaps == 1)

    // .hidden() preserves 60x30 layout space, sets isVisuallyHidden + a11y .hidden, skips hits.
    let hiddenRect = try #require(host.layoutRect(forKey: "hidden-box"))
    let doubleRect = try #require(host.layoutRect(forKey: "double-tap-box"))
    #expect(abs(hiddenRect.width - 60) < 0.5 && abs(hiddenRect.height - 30) < 0.5)
    #expect(abs(doubleRect.x - (hiddenRect.x + 68)) < 0.5)
    #expect(findNode(desc, key: "hidden-box")?.visual.isVisuallyHidden == true)
    #expect(host.semanticTree.node(forKey: "hidden-box")?.states.contains(.hidden) == true)
    try await tapAt(host, point: SIMD2(hiddenRect.x + 20, hiddenRect.y + 15), at: 0.3)
    #expect(hiddenTaps == 0)
    #expect(findNode(desc, key: "double-tap-box")?.visual.offset == SIMD2(15, 10))
  }

  @Test(".offset shifts hit-testing and .onTapGesture(count: 2) requires <= 400ms consecutive taps")
  @AppActor
  func offsetHitTestingAndMultiTapTiming() async throws {
    var doubleTaps = 0
    let root = Box()
      .frame(width: 60, height: 30)
      .background(.yellow)
      .offset(x: 15, y: 10)
      .onTapGesture(count: 2) { doubleTaps += 1 }
      .id("double-tap-box")
      .padding(10)

    let host = await SerenaAppHost.start(root: root, width: 200, height: 120)
    _ = try await host.commitAndRender(at: 0.0)
    let doubleRect = try #require(host.layoutRect(forKey: "double-tap-box"))
    let offsetHit = SIMD2(doubleRect.x + 15 + 20, doubleRect.y + 10 + 15)
    try await tapAt(host, point: offsetHit, at: 1.0)
    #expect(doubleTaps == 0)
    // Gap > 400ms resets sequence.
    try await tapAt(host, point: offsetHit, at: 1.6)
    #expect(doubleTaps == 0)
    // Second tap within 200ms fires double-tap!
    try await tapAt(host, point: offsetHit, at: 1.8)
    #expect(doubleTaps == 1)
    // Third tap starts a fresh sequence (does not re-fire immediately).
    try await tapAt(host, point: offsetHit, at: 1.9)
    #expect(doubleTaps == 1)
  }

  @Test("Namespaced .accessibility* modifiers, generic .id<Hashable>, & inherited text styling")
  @AppActor
  func accessibilityModifiersHashableIDAndInheritedTypography() async throws {
    let root = VStack(alignment: .leading, spacing: 6) {
      Box()
        .frame(width: 40, height: 20)
        .accessibilityLabel("Play Track")
        .accessibilityValue("Playing")
        .accessibilityHint("Toggles playback")
        .accessibilityAddTraits([.isButton, .isSelected, .updatesFrequently])
        .accessibilityIdentifier("a11y-play-btn")

      Box()
        .frame(width: 40, height: 20)
        .background(.red)
        .accessibilityHidden(true)
        .id("a11y-hidden-visible")

      Text("HashableID")
        .id(42)

      VStack(alignment: .leading, spacing: 4) {
        Text("Inherited").id("txt-inherited")
        Text("Override")
          .bold(false)
          .foregroundStyle(.green)
          .lineLimit(nil)
          .id("txt-override")
      }
      .foregroundStyle(.secondary)
      .bold()
      .italic()
      .underline()
      .strikethrough()
      .multilineTextAlignment(.trailing)
      .lineLimit(2)
    }

    let host = await SerenaAppHost.start(root: root, width: 300, height: 220, theme: .light)
    _ = await host.commit(at: 0.0)
    let desc = host.lowerDescriptor()

    let playNode = try #require(host.semanticTree.node(forKey: "a11y-play-btn"))
    #expect(playNode.role == .button)
    #expect(playNode.label == "Play Track")
    #expect(playNode.value == "Playing")
    #expect(playNode.description == "Toggles playback")
    #expect(playNode.states.contains(.selected))
    #expect(playNode.liveRegion == .polite)

    // .accessibilityHidden(true) hides semantically without hiding visually or collapsing layout.
    let a11yHiddenDesc = try #require(findNode(desc, key: "a11y-hidden-visible"))
    #expect(a11yHiddenDesc.visual.isVisuallyHidden == false)
    #expect(a11yHiddenDesc.style.display != .none)
    #expect(host.semanticTree.node(forKey: "a11y-hidden-visible")?.states.contains(.hidden) == true)

    // Non-String Hashable ID produces deterministic key.
    #expect(host.nodeID(forKey: "Swift.Int:42") != nil)

    // Inherited text environment modifiers propagate & direct Text overrides win.
    let inheritedStyle = try #require(findNode(desc, key: "txt-inherited")?.text?.1)
    #expect(inheritedStyle.color == Theme.light.palette.foregroundMuted)
    #expect(inheritedStyle.weight == .bold)
    #expect(inheritedStyle.style == .italic)
    #expect(inheritedStyle.underline == true)
    #expect(inheritedStyle.strikethrough == true)
    #expect(inheritedStyle.alignment == .trailing)
    #expect(inheritedStyle.maxLines == 2)

    let overrideStyle = try #require(findNode(desc, key: "txt-override")?.text?.1)
    #expect(overrideStyle.color == Color.green)
    #expect(overrideStyle.weight == .regular)
    #expect(overrideStyle.maxLines == nil)
    #expect(overrideStyle.style == .italic)
    #expect(overrideStyle.underline == true)
  }

  @Test("Image(systemName:), Image(icon:), .resizable, .aspectRatio, .interpolation, & .template")
  @AppActor
  func imageSystemNameBuiltInIconAndModifiers() async throws {
    // Every BuiltInIcon case rasterizes with visible pixels.
    #expect(BuiltInIcon.allCases.count == 23)
    for icon in BuiltInIcon.allCases {
      let fb = try icon.rasterize(size: 24, colorHex: "#FFFFFF")
      let hasLitPixel = fb.bytes.enumerated().contains { idx, byte in idx % 4 == 3 && byte > 0 }
      #expect(hasLitPixel, "Expected non-empty pixels for BuiltInIcon.\(icon.rawValue)")
    }
    #expect(BuiltInIcon(systemName: "gear") == .gear)
    #expect(BuiltInIcon(systemName: "magnifyingglass") == .search)
    #expect(BuiltInIcon(systemName: "star.fill") == .star)
    #expect(BuiltInIcon(systemName: "chevron.right") == .chevronRight)
    #expect(BuiltInIcon(systemName: "sidebar.left") == .sidebarLeft)
    #expect(BuiltInIcon(systemName: "trash") == .trash)

    var solidFB = RGBA8Framebuffer(width: 8, height: 4)
    for y in 0..<4 {
      for x in 0..<8 {
        solidFB.setPixel(x: x, y: y, RGBA8Pixel(r: 255, g: 255, b: 255, a: 255))
      }
    }

    let root = VStack(alignment: .leading, spacing: 6) {
      Image(systemName: "gear", size: 20)
        .foregroundStyle(.orange)
        .id("sys-gear")
      Image(icon: .star, size: 24)
        .renderingMode(.original)
        .id("icon-original")
      VStack(alignment: .leading, spacing: 4) {
        Image(systemName: "bell", size: 18)
          .id("env-tinted-bell")
      }
      .foregroundStyle(.secondary)
      Image(framebuffer: solidFB)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .interpolation(.none)
        .renderingMode(.template)
        .foregroundStyle(.cyan)
        .frame(width: 32, height: 16)
        .id("fb-resizable")
    }

    let host = await SerenaAppHost.start(root: root, width: 240, height: 180, theme: .light)
    _ = try await host.commitAndRender(at: 0.0)
    let desc = host.lowerDescriptor()

    let gearNode = try #require(findNode(desc, key: "sys-gear"))
    #expect(gearNode.visual.image?.tint == Color.orange)
    #expect(host.semanticTree.node(forKey: "sys-gear")?.label == "Settings")
    #expect(host.layoutRect(forKey: "sys-gear")?.size == SIMD2(20, 20))

    let origNode = try #require(findNode(desc, key: "icon-original"))
    #expect(origNode.visual.image?.tint == nil)

    let bellNode = try #require(findNode(desc, key: "env-tinted-bell"))
    #expect(bellNode.visual.image?.tint == Theme.light.palette.foregroundMuted)

    let fbNode = try #require(findNode(desc, key: "fb-resizable"))
    #expect(fbNode.visual.image?.contentMode == .fill)
    #expect(fbNode.visual.image?.nearest == true)
    #expect(fbNode.visual.image?.tint == Color.cyan)
    #expect(host.layoutRect(forKey: "fb-resizable")?.size == SIMD2(32, 16))
  }
}
