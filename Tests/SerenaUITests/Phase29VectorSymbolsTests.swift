import SerenaA11y
import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

private struct CustomAcmeSymbolPack: SymbolPack {
  var packID: String { "com.acme.symbols" }

  private let icons: [String: SymbolIcon] = [
    // Overrides built-in "gear" with a solid horizontal bar for deterministic pixel verification.
    "gear": SymbolIcon(
      name: "gear",
      svgBody:
        "<rect x=\"2\" y=\"8\" width=\"20\" height=\"8\" fill=\"currentColor\" stroke=\"none\"/>",
      isFilled: true,
      accessibilityLabel: "Acme Gear"
    ),
    // Adds a brand-new custom symbol.
    "acme.rocket": SymbolIcon(
      name: "acme.rocket",
      svgBody:
        "<path d=\"M12 2 L18 14 L12 12 L6 14 Z\" fill=\"currentColor\" stroke=\"none\"/>"
        + "<circle cx=\"12\" cy=\"18\" r=\"2.5\" fill=\"currentColor\" stroke=\"none\""
        + " data-layer=\"secondary\"/>",
      isFilled: true,
      accessibilityLabel: "Acme Rocket"
    ),
    // Multi-layer 3-color + multicolor test badge with three non-overlapping blocks.
    "acme.layers": SymbolIcon(
      name: "acme.layers",
      svgBody:
        "<rect x=\"1\" y=\"4\" width=\"6\" height=\"16\" fill=\"currentColor\" stroke=\"none\"/>"
        + "<rect x=\"9\" y=\"4\" width=\"6\" height=\"16\" fill=\"currentColor\" stroke=\"none\""
        + " data-layer=\"secondary\"/>"
        + "<rect x=\"17\" y=\"4\" width=\"6\" height=\"16\" fill=\"currentColor\" stroke=\"none\""
        + " data-layer=\"tertiary\"/>",
      isFilled: true,
      accessibilityLabel: "Acme Layers"
    ),
    // Multicolor symbol with explicit yellow + currentColor accent.
    "acme.badge": SymbolIcon(
      name: "acme.badge",
      svgBody:
        "<rect x=\"2\" y=\"4\" width=\"9\" height=\"16\" fill=\"#ffff00\" stroke=\"none\"/>"
        + "<rect x=\"13\" y=\"4\" width=\"9\" height=\"16\" fill=\"currentColor\""
        + " stroke=\"none\"/>",
      isFilled: true,
      isMulticolor: true,
      accessibilityLabel: "Acme Badge"
    ),
  ]

  func symbol(named name: String) -> SymbolIcon? { icons[name] }
  var allSymbolNames: [String] { icons.keys.sorted() }
}

@Suite("Phase 29: Vector Symbol Engine, Optical Weights, Rendering Modes, & HiDPI Cache")
struct Phase29VectorSymbolsTests {
  init() { ensureTestGPUBackendRegistered() }

  internal static func findNode(_ root: NodeDescriptor, key: String) -> NodeDescriptor? {
    if root.key == key { return root }
    for child in root.children {
      if let found = findNode(child, key: key) { return found }
    }
    return nil
  }

  internal static func totalAlpha(_ fb: RGBA8Framebuffer) -> Int {
    var sum = 0
    for y in 0..<fb.height {
      for x in 0..<fb.width {
        sum += Int(fb.pixel(x: x, y: y).a)
      }
    }
    return sum
  }

  private static func maxChannelDelta(_ a: RGBA8Framebuffer, _ b: RGBA8Framebuffer) -> Int {
    guard a.width == b.width && a.height == b.height else { return 255 }
    var worst = 0
    for i in 0..<min(a.bytes.count, b.bytes.count) {
      let diff = abs(Int(a.bytes[i]) - Int(b.bytes[i]))
      if diff > worst { worst = diff }
    }
    return worst
  }

  @Test("EnvironmentValues (8B) and EnvironmentDependency (<= 32B) budgets stay strictly enforced")
  func environmentMemoryLayoutBudgets() {
    #expect(MemoryLayout<EnvironmentValues>.size == MemoryLayout<Int>.size)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
  }

  @Test("Dynamic font size, .imageScale, explicit size, and 2x HiDPI session.scale resolution")
  @AppActor
  func dynamicFontScaleAndHiDPIResolution() async throws {
    let root = VStack(alignment: .leading, spacing: 6) {
      Image(systemName: "magnifyingglass").font(.title).id("sym-title")
      Image(systemName: "magnifyingglass").font(.body).id("sym-body")
      Image(systemName: "magnifyingglass").font(.caption).id("sym-caption")
      Image(systemName: "magnifyingglass").imageScale(.small).id("sym-small")
      Image(systemName: "magnifyingglass").imageScale(.medium).id("sym-medium")
      Image(systemName: "magnifyingglass").imageScale(.large).id("sym-large")
      Image(systemName: "gear", size: 20).font(.title).imageScale(.large).id("sym-explicit")
    }

    let host1x = await SerenaAppHost.start(root: root, width: 240, height: 300, scale: 1.0)
    _ = await host1x.commit(at: 0.0)
    let desc1x = host1x.lowerDescriptor()

    let titleRect = try #require(host1x.layoutRect(forKey: "sym-title"))
    let bodyRect = try #require(host1x.layoutRect(forKey: "sym-body"))
    let captionRect = try #require(host1x.layoutRect(forKey: "sym-caption"))
    #expect(titleRect.width > bodyRect.width && bodyRect.width > captionRect.width)

    let smallRect = try #require(host1x.layoutRect(forKey: "sym-small"))
    let mediumRect = try #require(host1x.layoutRect(forKey: "sym-medium"))
    let largeRect = try #require(host1x.layoutRect(forKey: "sym-large"))
    #expect(largeRect.width > mediumRect.width && mediumRect.width > smallRect.width)

    let explicitRect = try #require(host1x.layoutRect(forKey: "sym-explicit"))
    #expect(explicitRect.width == 20 && explicitRect.height == 20)

    let titleFB1x = try #require(Self.findNode(desc1x, key: "sym-title")?.visual.image?.framebuffer)
    let explicitFB1x = try #require(
      Self.findNode(desc1x, key: "sym-explicit")?.visual.image?.framebuffer
    )

    let host2x = await SerenaAppHost.start(root: root, width: 240, height: 300, scale: 2.0)
    _ = await host2x.commit(at: 0.0)
    let desc2x = host2x.lowerDescriptor()
    let titleFB2x = try #require(Self.findNode(desc2x, key: "sym-title")?.visual.image?.framebuffer)
    let explicitFB2x = try #require(
      Self.findNode(desc2x, key: "sym-explicit")?.visual.image?.framebuffer
    )

    // Logical layout stays invariant at 2x while rasterized backing resolution doubles.
    #expect(host2x.layoutRect(forKey: "sym-explicit")?.width == 20)
    #expect(titleFB2x.width > titleFB1x.width && titleFB2x.height > titleFB1x.height)
    #expect(explicitFB2x.width == explicitFB1x.width * 2)
  }

  @Test("Optical weight scaling increases stroke width and ink coverage monotonically")
  @AppActor
  func opticalWeightScalingAndInkCoverage() async throws {
    let weights: [FontWeight] = [
      .thin, .extraLight, .light, .regular, .medium, .semiBold, .bold, .extraBold, .black,
    ]
    var prevStroke: Float = 0
    for weight in weights {
      let s = SymbolMetrics.opticalStrokeWidth(base: 2.0, weight: weight, logicalSize: 20)
      #expect(s > prevStroke)
      prevStroke = s
    }

    let root = HStack(spacing: 8) {
      Image(systemName: "magnifyingglass", size: 32).fontWeight(.light).id("w-light")
      Image(systemName: "magnifyingglass", size: 32).fontWeight(.regular).id("w-regular")
      Image(systemName: "magnifyingglass", size: 32).fontWeight(.bold).id("w-bold")
      Image(systemName: "magnifyingglass", size: 32).bold().id("w-bold-mod")
    }
    let host = await SerenaAppHost.start(root: root, width: 200, height: 60, scale: 2.0)
    _ = await host.commit(at: 0.0)
    let desc = host.lowerDescriptor()

    let lightNode = try #require(Self.findNode(desc, key: "w-light")?.visual.image)
    let regNode = try #require(Self.findNode(desc, key: "w-regular")?.visual.image)
    let boldNode = try #require(Self.findNode(desc, key: "w-bold")?.visual.image)
    let boldModNode = try #require(Self.findNode(desc, key: "w-bold-mod")?.visual.image)

    let lightInk = Self.totalAlpha(lightNode.framebuffer)
    let regInk = Self.totalAlpha(regNode.framebuffer)
    let boldInk = Self.totalAlpha(boldNode.framebuffer)
    #expect(lightInk > 0 && lightInk < regInk && regInk < boldInk)
    #expect(boldNode.key == boldModNode.key)
    #expect(lightNode.key != boldNode.key)
  }

  @Test("Rendering modes and multi-style foregroundStyle match GPU & SerenaRef within delta <= 1")
  @AppActor
  func renderingModesAndGPURefParity() async throws {
    let pack = CustomAcmeSymbolPack()
    let scene = HStack(alignment: .center, spacing: 8) {
      Image(systemName: "acme.layers", size: 36)
        .symbolRenderingMode(.monochrome)
        .foregroundStyle(.red)
        .id("mode-mono")
      Image(systemName: "acme.layers", size: 36)
        .symbolRenderingMode(.hierarchical)
        .foregroundStyle(.red)
        .id("mode-hier")
      Image(systemName: "acme.layers", size: 36)
        .symbolRenderingMode(.palette)
        .foregroundStyle(.red, .blue, .green)
        .id("mode-pal")
      Image(systemName: "acme.badge", size: 36)
        .symbolRenderingMode(.multicolor)
        .foregroundStyle(.blue)
        .id("mode-multi")
      // Inner single-style .foregroundStyle clears inherited secondary/tertiary from outer scope.
      VStack(spacing: 0) {
        Image(systemName: "acme.layers", size: 36)
          .foregroundStyle(.green)
          .id("mode-inner-clear")
      }
      .foregroundStyle(.red, .blue)
    }
    .padding(8)
    .background(.black)
    .symbolPack(pack)

    let gpuHost = await SerenaAppHost.start(
      root: scene, width: 260, height: 64, theme: .dark, preferNativeWebGPU: true
    )
    let refHost = await SerenaAppHost.start(
      root: scene, width: 260, height: 64, theme: .dark, preferNativeWebGPU: false
    )
    _ = try await gpuHost.commitAndRender(at: 0.0)
    _ = try await refHost.commitAndRender(at: 0.0)

    let gpuFB = await gpuHost.pipeline.framebuffer()
    let refFB = await refHost.pipeline.framebuffer()
    #expect(Self.maxChannelDelta(gpuFB, refFB) <= 1)

    let desc = gpuHost.lowerDescriptor()
    #expect(Self.findNode(desc, key: "mode-mono")?.visual.image?.tint == .red)
    #expect(Self.findNode(desc, key: "mode-hier")?.visual.image?.tint == nil)
    #expect(Self.findNode(desc, key: "mode-pal")?.visual.image?.tint == nil)
    #expect(Self.findNode(desc, key: "mode-multi")?.visual.image?.tint == nil)
    // Inner single-style cleared inherited secondary -> falls back to monochrome green tint.
    #expect(Self.findNode(desc, key: "mode-inner-clear")?.visual.image?.tint == .green)

    // Verify palette RGB channels directly in GPU framebuffer (left=red, mid=blue, right=green).
    let palRect = try #require(gpuHost.layoutRect(forKey: "mode-pal"))
    let py = Int(palRect.y + palRect.height * 0.5)
    let palLeft = gpuFB.pixel(x: Int(palRect.x + palRect.width * 0.16), y: py)
    let palMid = gpuFB.pixel(x: Int(palRect.x + palRect.width * 0.50), y: py)
    let palRight = gpuFB.pixel(x: Int(palRect.x + palRect.width * 0.84), y: py)
    #expect(palLeft.r > 200 && palLeft.b < 90)
    #expect(palMid.b > 200 && palMid.r < 50)
    #expect(palRight.g > 170 && palRight.r < 90 && palRight.b < 110)

    // Verify hierarchical drops brightness cleanly from primary -> secondary -> tertiary on black.
    let hierRect = try #require(gpuHost.layoutRect(forKey: "mode-hier"))
    let hy = Int(hierRect.y + hierRect.height * 0.5)
    let h1 = gpuFB.pixel(x: Int(hierRect.x + hierRect.width * 0.16), y: hy)
    let h2 = gpuFB.pixel(x: Int(hierRect.x + hierRect.width * 0.50), y: hy)
    let h3 = gpuFB.pixel(x: Int(hierRect.x + hierRect.width * 0.84), y: hy)
    #expect(h1.r > h2.r && h2.r > h3.r && h3.r > 20)

    // Verify multicolor keeps explicit yellow on left and currentColor blue on right.
    let multiRect = try #require(gpuHost.layoutRect(forKey: "mode-multi"))
    let my = Int(multiRect.y + multiRect.height * 0.5)
    let mLeft = gpuFB.pixel(x: Int(multiRect.x + multiRect.width * 0.25), y: my)
    let mRight = gpuFB.pixel(x: Int(multiRect.x + multiRect.width * 0.75), y: my)
    #expect(mLeft.r > 220 && mLeft.g > 220 && mLeft.b < 30)
    #expect(mRight.b > 200 && mRight.r < 50)
  }

  @Test("SymbolVariant resolves explicit .fill and synthesizes .circle, .square, and .slash")
  @AppActor
  func symbolVariantsExplicitAndSynthesized() async throws {
    let root = HStack(spacing: 4) {
      Image(systemName: "star", size: 32).id("v-base")
      Image(systemName: "star", size: 32).symbolVariant(.fill).id("v-fill")
      Image(systemName: "star", size: 32).symbolVariant(.circle).id("v-circle")
      Image(systemName: "star", size: 32).symbolVariant(.square).id("v-square")
      Image(systemName: "bell", size: 32).symbolVariant(.slash).id("v-slash")
      Image(systemName: "star.circle", size: 32).id("v-suffix-circle")
      Image(systemName: "bell.slash", size: 32).id("v-suffix-slash")
      // Nested .fill inside .circle combines into .circle.fill; .none resets inherited variant.
      HStack(spacing: 4) {
        Image(systemName: "star", size: 32).symbolVariant(.fill).id("v-circle-fill")
        Image(systemName: "star", size: 32).symbolVariant(.none).id("v-reset")
      }
      .symbolVariant(.circle)
    }

    let host = await SerenaAppHost.start(root: root, width: 340, height: 60, scale: 2.0)
    _ = await host.commit(at: 0.0)
    let desc = host.lowerDescriptor()

    let baseFB = try #require(Self.findNode(desc, key: "v-base")?.visual.image?.framebuffer)
    let fillFB = try #require(Self.findNode(desc, key: "v-fill")?.visual.image?.framebuffer)
    let circleFB = try #require(Self.findNode(desc, key: "v-circle")?.visual.image?.framebuffer)
    let squareFB = try #require(Self.findNode(desc, key: "v-square")?.visual.image?.framebuffer)
    let slashFB = try #require(Self.findNode(desc, key: "v-slash")?.visual.image?.framebuffer)
    let suffixCircleFB = try #require(
      Self.findNode(desc, key: "v-suffix-circle")?.visual.image?.framebuffer
    )
    let suffixSlashFB = try #require(
      Self.findNode(desc, key: "v-suffix-slash")?.visual.image?.framebuffer
    )
    let circleFillFB = try #require(
      Self.findNode(desc, key: "v-circle-fill")?.visual.image?.framebuffer
    )
    let resetFB = try #require(Self.findNode(desc, key: "v-reset")?.visual.image?.framebuffer)

    // Filled star has substantially more ink than outline star.
    #expect(Self.totalAlpha(fillFB) > Self.totalAlpha(baseFB))
    // Synthesized variants are distinct from base and match suffix-syntax equivalents bit-exact.
    #expect(circleFB != baseFB && squareFB != baseFB && squareFB != circleFB)
    #expect(circleFB == suffixCircleFB)
    #expect(slashFB == suffixSlashFB)
    // Combined .circle.fill fills interior enclosure; .none resets back to bare star.
    #expect(Self.totalAlpha(circleFillFB) > Self.totalAlpha(circleFB))
    #expect(resetFB == baseFB)
  }
}

extension Phase29VectorSymbolsTests {
  @Test("Custom SymbolPack overrides built-ins, extends catalog, and Image(svg:) renders directly")
  @AppActor
  func customSymbolPackAndDirectSVG() async throws {
    let customPack = CustomAcmeSymbolPack()
    let directSVG =
      "<svg viewBox=\"0 0 24 24\"><circle cx=\"12\" cy=\"12\" r=\"9\" fill=\"#00ff00\"/></svg>"

    let root = HStack(spacing: 8) {
      Image(systemName: "gear", size: 24).id("default-gear")
      HStack(spacing: 8) {
        Image(systemName: "gear", size: 24).id("override-gear")
        Image(systemName: "acme.rocket", size: 24).id("custom-rocket")
        Image(systemName: "star", size: 24).id("fallthrough-star")
      }
      .symbolPack(customPack)
      Image(svg: directSVG, name: "green-dot", size: 24).id("direct-svg")
    }

    let host = await SerenaAppHost.start(root: root, width: 220, height: 60)
    _ = await host.commit(at: 0.0)
    let desc = host.lowerDescriptor()

    let defaultGear = try #require(Self.findNode(desc, key: "default-gear")?.visual.image)
    let overrideGear = try #require(Self.findNode(desc, key: "override-gear")?.visual.image)
    let rocket = try #require(Self.findNode(desc, key: "custom-rocket")?.visual.image)
    let star = try #require(Self.findNode(desc, key: "fallthrough-star")?.visual.image)
    let direct = try #require(Self.findNode(desc, key: "direct-svg")?.visual.image)

    #expect(overrideGear.framebuffer != defaultGear.framebuffer)
    #expect(host.semanticTree.node(forKey: "override-gear")?.label == "Acme Gear")
    #expect(host.semanticTree.node(forKey: "custom-rocket")?.label == "Acme Rocket")
    #expect(Self.totalAlpha(rocket.framebuffer) > 0)
    #expect(Self.totalAlpha(star.framebuffer) > 0)
    // Direct explicit-color SVG renders pure green in the center with no monochrome tint override.
    #expect(direct.tint == nil)
    let center = direct.framebuffer.pixel(
      x: direct.framebuffer.width / 2, y: direct.framebuffer.height / 2
    )
    #expect(center.g == 255 && center.r == 0 && center.b == 0 && center.a == 255)
  }

  @Test("SymbolRasterCache enforces bounded maxEntries and maxBytes LRU eviction and shares mono")
  func symbolRasterCacheLRUEvictionAndSharing() throws {
    let cache = SymbolRasterCache(maxEntries: 3, maxBytes: 1_000_000)
    let star = try #require(SerenaStarterSymbolPack.shared.symbol(named: "star"))
    let gear = try #require(SerenaStarterSymbolPack.shared.symbol(named: "gear"))
    let bell = try #require(SerenaStarterSymbolPack.shared.symbol(named: "bell"))
    let plus = try #require(SerenaStarterSymbolPack.shared.symbol(named: "plus"))

    // Monochrome shares the exact white raster across different foreground colors.
    let starRed = try #require(
      cache.rasterize(
        icon: star, pixelSize: (24, 24), strokeWidth: 2.0,
        renderingMode: .monochrome, primaryColor: .red
      ))
    let starBlue = try #require(
      cache.rasterize(
        icon: star, pixelSize: (24, 24), strokeWidth: 2.0,
        renderingMode: .monochrome, primaryColor: .blue
      ))
    #expect(starRed.key == starBlue.key)
    #expect(cache.stats.misses == 1 && cache.stats.hits == 1 && cache.stats.entryCount == 1)

    // Fill cache to capacity (3), touch `star` so `gear` becomes LRU, then insert `plus`.
    _ = cache.rasterize(
      icon: gear, pixelSize: (24, 24), strokeWidth: 2.0,
      renderingMode: .monochrome, primaryColor: .white
    )
    _ = cache.rasterize(
      icon: bell, pixelSize: (24, 24), strokeWidth: 2.0,
      renderingMode: .monochrome, primaryColor: .white
    )
    _ = cache.rasterize(
      icon: star, pixelSize: (24, 24), strokeWidth: 2.0,
      renderingMode: .monochrome, primaryColor: .white
    )
    _ = cache.rasterize(
      icon: plus, pixelSize: (24, 24), strokeWidth: 2.0,
      renderingMode: .monochrome, primaryColor: .white
    )
    #expect(cache.stats.entryCount == 3 && cache.stats.evictions == 1)

    // `star` is still cached (hit), while evicted `gear` misses.
    let missesBeforeStar = cache.stats.misses
    _ = cache.rasterize(
      icon: star, pixelSize: (24, 24), strokeWidth: 2.0,
      renderingMode: .monochrome, primaryColor: .white
    )
    #expect(cache.stats.misses == missesBeforeStar)
    _ = cache.rasterize(
      icon: gear, pixelSize: (24, 24), strokeWidth: 2.0,
      renderingMode: .monochrome, primaryColor: .white
    )
    #expect(cache.stats.misses == missesBeforeStar + 1)

    // Byte budget cap (24x24 RGBA8 = 2304 bytes -> maxBytes 3000 fits only 1 entry at a time).
    let tightCache = SymbolRasterCache(maxEntries: 64, maxBytes: 3_000)
    _ = tightCache.rasterize(
      icon: star, pixelSize: (24, 24), strokeWidth: 2.0,
      renderingMode: .monochrome, primaryColor: .white
    )
    _ = tightCache.rasterize(
      icon: gear, pixelSize: (24, 24), strokeWidth: 2.0,
      renderingMode: .monochrome, primaryColor: .white
    )
    #expect(tightCache.stats.entryCount == 1)
    #expect(tightCache.stats.currentBytes <= 3_000)
    #expect(tightCache.stats.evictions == 1)
  }
}
