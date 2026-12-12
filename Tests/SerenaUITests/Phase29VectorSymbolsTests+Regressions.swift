import Observation
import SerenaCore
import SerenaHostSPI
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaUI

private struct EquatableDynamicPack: SymbolPack, Equatable {
  let packID: String
  let variant: Int

  func symbol(named name: String) -> SymbolIcon? {
    guard name == "dyn.badge" else { return nil }
    let body =
      variant == 0
      ? "<rect x=\"2\" y=\"2\" width=\"8\" height=\"20\" fill=\"currentColor\" stroke=\"none\"/>"
      : "<rect x=\"14\" y=\"2\" width=\"8\" height=\"20\" fill=\"currentColor\" stroke=\"none\"/>"
    return SymbolIcon(name: name, svgBody: body, isFilled: true, accessibilityLabel: "Dynamic")
  }

  var allSymbolNames: [String] { ["dyn.badge"] }
}

private struct AlternateDynamicPack: SymbolPack, Equatable {
  let packID: String

  func symbol(named name: String) -> SymbolIcon? {
    guard name == "dyn.badge" else { return nil }
    return SymbolIcon(
      name: name,
      svgBody: "<circle cx=\"12\" cy=\"12\" r=\"9\" fill=\"currentColor\" stroke=\"none\"/>",
      isFilled: true,
      accessibilityLabel: "Alternate"
    )
  }

  var allSymbolNames: [String] { ["dyn.badge"] }
}

private struct NonEquatablePack: SymbolPack {
  let packID: String
  let tag: Int

  func symbol(named name: String) -> SymbolIcon? { nil }
  var allSymbolNames: [String] { [] }
}

@AppActor
@Observable
private final class DynamicCatalogModel {
  var catalog: SymbolCatalog
  var unrelatedTick: Int = 0

  init(catalog: SymbolCatalog) {
    self.catalog = catalog
  }
}

private struct DynamicCatalogScene: View {
  let model: DynamicCatalogModel

  var body: some View {
    VStack(spacing: 4) {
      ObservedSubtree(id: "sym-cat-obs") {
        Image(systemName: "dyn.badge", size: 24).id("dyn-img")
      }
      .symbolCatalog(model.catalog)
    }
  }
}

extension Phase29VectorSymbolsTests {
  @Test("Blocker 2: formatCoord handles huge values without inf/nan and preserves 4096x4096 scale")
  @AppActor
  func formatCoordOverflowAndHighResViewBox() async throws {
    let hugeIcon = SymbolIcon(
      name: "huge",
      viewBox: SIMD4(1e20, 0, 1e37, 24),
      svgBody: "<path d=\"M0 0 L10 10\"/>"
    )
    let hugeSVG = String(decoding: hugeIcon.fullSVGBytes(strokeWidth: 1e20), as: UTF8.self)
    let lowered = hugeSVG.lowercased()
    #expect(!SymbolIcon.containsASCIIFolded(lowered, needle: "inf"))
    #expect(!SymbolIcon.containsASCIIFolded(lowered, needle: "nan"))

    // 4096x4096 viewBox synthesized inside .circle needs scale ≈ 0.003398 (must not collapse to 0).
    let hiResIcon = SymbolIcon(
      name: "hires4096",
      viewBox: SIMD4(0, 0, 4_096, 4_096),
      svgBody:
        "<rect x=\"512\" y=\"512\" width=\"3072\" height=\"3072\""
        + " fill=\"currentColor\" stroke=\"none\"/>",
      isFilled: true
    )
    let root = Image(symbol: hiResIcon, size: 48)
      .symbolVariant(.circle)
      .id("hires-circle")
    let host = await SerenaAppHost.start(root: root, width: 80, height: 80, scale: 1.0)
    _ = await host.commit(at: 0.0)
    let desc = host.lowerDescriptor()
    let fb = try #require(Self.findNode(desc, key: "hires-circle")?.visual.image?.framebuffer)
    // Circle outline leaves center empty; lit center pixel proves inner 4096 artwork survived.
    #expect(fb.pixel(x: fb.width / 2, y: fb.height / 2).a > 200)
  }

  @Test("Blocker 3: Extreme frame bounds and viewBox ratios clamp cleanly to <= 512px without trap")
  @AppActor
  func extremeFrameAndViewBoxPixelClamping() async throws {
    let wideIcon = SymbolIcon(
      name: "wide",
      viewBox: SIMD4(0, 0, 1e25, 1),
      svgBody: "<rect x=\"0\" y=\"0\" width=\"10\" height=\"1\" fill=\"currentColor\"/>",
      isFilled: true
    )
    let root = VStack(spacing: 4) {
      Image(systemName: "star")
        .resizable()
        .frame(width: 1e25, height: 1e25)
        .id("huge-frame-img")
      Image(symbol: wideIcon)
        .id("huge-viewbox-img")
    }
    let host = await SerenaAppHost.start(root: root, width: 600, height: 600, scale: 2.0)
    _ = await host.commit(at: 0.0)
    let desc = host.lowerDescriptor()

    let frameFB = try #require(
      Self.findNode(desc, key: "huge-frame-img")?.visual.image?.framebuffer
    )
    let wideFB = try #require(
      Self.findNode(desc, key: "huge-viewbox-img")?.visual.image?.framebuffer
    )
    #expect(frameFB.width <= 512 && frameFB.height <= 512 && frameFB.width >= 16)
    #expect(wideFB.width <= 512 && wideFB.height <= 512 && wideFB.width >= 16)
  }

  @Test("Blocker 4: SymbolCatalog.== detects updated/colliding packs and keeps cache hits on equal")
  @AppActor
  func symbolCatalogEqualityInvalidationAndReuse() async throws {
    // Non-Equatable value packs sharing a packID compare unequal so updates are never dropped.
    let nonEqA = SymbolCatalog(packs: [NonEquatablePack(packID: "same", tag: 1)])
    let nonEqB = SymbolCatalog(packs: [NonEquatablePack(packID: "same", tag: 2)])
    #expect(nonEqA != nonEqB)
    // Shared reference packs stay O(1) equal across catalogs.
    #expect(SymbolCatalog.default == SymbolCatalog(packs: [SerenaStarterSymbolPack.shared]))

    let model = DynamicCatalogModel(
      catalog: SymbolCatalog(packs: [EquatableDynamicPack(packID: "com.test.dyn", variant: 0)])
    )
    let host = await SerenaAppHost.start(
      root: DynamicCatalogScene(model: model), width: 100, height: 100
    )
    _ = await host.commit(at: 0.0)
    let fb0 = try #require(
      Self.findNode(host.lowerDescriptor(), key: "dyn-img")?.visual.image?.framebuffer
    )
    #expect(host.evaluationCount(forSubtree: "sym-cat-obs") == 1)

    // Re-committing with an equal Equatable pack hits the ObservedSubtree cache.
    model.catalog = SymbolCatalog(
      packs: [EquatableDynamicPack(packID: "com.test.dyn", variant: 0)]
    )
    _ = await host.commit(at: 0.01)
    #expect(host.evaluationCount(forSubtree: "sym-cat-obs") == 1)

    // Updating the pack payload while keeping the same packID invalidates and re-renders pixels.
    model.catalog = SymbolCatalog(
      packs: [EquatableDynamicPack(packID: "com.test.dyn", variant: 1)]
    )
    _ = await host.commit(at: 0.02)
    let fb1 = try #require(
      Self.findNode(host.lowerDescriptor(), key: "dyn-img")?.visual.image?.framebuffer
    )
    #expect(host.evaluationCount(forSubtree: "sym-cat-obs") == 2)
    #expect(fb1 != fb0)

    // Swapping to a distinct pack type sharing the same packID also invalidates and updates.
    model.catalog = SymbolCatalog(packs: [AlternateDynamicPack(packID: "com.test.dyn")])
    _ = await host.commit(at: 0.03)
    let fb2 = try #require(
      Self.findNode(host.lowerDescriptor(), key: "dyn-img")?.visual.image?.framebuffer
    )
    #expect(host.evaluationCount(forSubtree: "sym-cat-obs") == 3)
    #expect(fb2 != fb1 && fb2 != fb0)
  }

  @Test("Blocker 5 & Cleanup 3: Cache releases evicted payloads, skips oversized, and keys scale")
  func rasterCachePayloadReleaseOversizedAndStrokeScaleKey() throws {
    let star = try #require(SerenaStarterSymbolPack.shared.symbol(named: "star"))
    let gear = try #require(SerenaStarterSymbolPack.shared.symbol(named: "gear"))
    let bell = try #require(SerenaStarterSymbolPack.shared.symbol(named: "bell"))
    let plus = try #require(SerenaStarterSymbolPack.shared.symbol(named: "plus"))

    // 24x24 RGBA8 = 2304B; maxBytes = 5000 fits 2 entries. Oversized 64x64 (16384B) must not evict.
    let cache = SymbolRasterCache(maxEntries: 10, maxBytes: 5_000)
    _ = try #require(
      cache.rasterize(
        icon: star, pixelSize: (24, 24), strokeWidth: 2.0,
        renderingMode: .monochrome, primaryColor: .white
      ))
    let oversized = try #require(
      cache.rasterize(
        icon: gear, pixelSize: (64, 64), strokeWidth: 2.0,
        renderingMode: .monochrome, primaryColor: .white
      ))
    #expect(oversized.framebuffer.width == 64 && oversized.framebuffer.height == 64)
    #expect(cache.stats.entryCount == 1 && cache.stats.evictions == 0)
    #expect(cache.retainedValueSlotCount == 1)

    // Inserting 3 more 24x24 icons evicts 2 entries and frees their stored payloads immediately.
    for icon in [gear, bell, plus] {
      _ = try #require(
        cache.rasterize(
          icon: icon, pixelSize: (24, 24), strokeWidth: 2.0,
          renderingMode: .monochrome, primaryColor: .white
        ))
    }
    #expect(cache.stats.entryCount == 2 && cache.stats.evictions == 2)
    #expect(cache.stats.currentBytes <= 5_000)
    #expect(cache.retainedValueSlotCount == 2)

    // Full <svg> docs with identical markup but different defaultStrokeWidth must not collide.
    let rawDoc =
      "<svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\">"
      + "<path d=\"M4 12 H20\"/></svg>"
    let iconA = SymbolIcon(name: "docA", svgBody: rawDoc, defaultStrokeWidth: 1.0)
    let iconB = SymbolIcon(name: "docB", svgBody: rawDoc, defaultStrokeWidth: 4.0)
    let scaleCache = SymbolRasterCache(maxEntries: 16, maxBytes: 1_000_000)
    let rasA = try #require(
      scaleCache.rasterize(
        icon: iconA, pixelSize: (48, 48), strokeWidth: 2.0,
        renderingMode: .monochrome, primaryColor: .white
      ))
    let rasB = try #require(
      scaleCache.rasterize(
        icon: iconB, pixelSize: (48, 48), strokeWidth: 2.0,
        renderingMode: .monochrome, primaryColor: .white
      ))
    #expect(rasA.key != rasB.key)
    #expect(Self.totalAlpha(rasA.framebuffer) > Self.totalAlpha(rasB.framebuffer))
  }

  @Test("Cleanup 6c: Double-enclosure keeps outermost shape; .scaleChange updates ObservedSubtree")
  @AppActor
  func doubleEnclosureAndDynamicScaleChangeOnObservedSubtree() async throws {
    let doubleEnc = try #require(SymbolCatalog.default.resolve(named: "star.circle.square"))
    let singleSquare = try #require(SymbolCatalog.default.resolve(named: "star.square"))
    #expect(doubleEnc.svgBody == singleSquare.svgBody)

    let root = ObservedSubtree(id: "scale-obs") {
      Image(systemName: "gear", size: 20).id("scaled-gear")
    }
    let host = await SerenaAppHost.start(root: root, width: 120, height: 120, scale: 1.0)
    _ = await host.commit(at: 0.0)
    let fb1x = try #require(
      Self.findNode(host.lowerDescriptor(), key: "scaled-gear")?.visual.image?.framebuffer
    )
    #expect(fb1x.width == 20 && fb1x.height == 20)

    try await host.dispatch(.scaleChange(2.0), at: 0.05)
    _ = await host.commit(at: 0.06)
    let fb2x = try #require(
      Self.findNode(host.lowerDescriptor(), key: "scaled-gear")?.visual.image?.framebuffer
    )
    #expect(fb2x.width == 40 && fb2x.height == 40)
  }
}
