import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

@Suite("Phase 30: Curated Lucide 1.89.0 Starter Symbol Pack & 100% Rasterization Gate")
struct StarterSymbolPackTests {
  init() { ensureTestGPUBackendRegistered() }

  private static func countInkPixels(_ fb: RGBA8Framebuffer) -> Int {
    var count = 0
    for y in 0..<fb.height {
      for x in 0..<fb.width where fb.pixel(x: x, y: y).a > 0 {
        count += 1
      }
    }
    return count
  }

  private static func totalAlpha(_ fb: RGBA8Framebuffer) -> Int {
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

  @Test("Starter pack meets symbol/alias count targets and memory layout invariants")
  func starterPackInventoryAndMemoryBudgets() {
    let pack = SerenaStarterSymbolPack.shared
    #expect(pack.packID == "serena.starter.lucide.1.89.0")
    let symbols = pack.allSymbolNames
    let aliases = pack.allAliasNames
    #expect(symbols.count == 325)
    #expect(aliases.count == 565)
    #expect(symbols == symbols.sorted())
    #expect(aliases == aliases.sorted())
    #expect(Set(symbols).count == symbols.count)
    #expect(Set(aliases).count == aliases.count)
    #expect(SymbolCatalog.default.packIDs == ["serena.starter.lucide.1.89.0"])
    #expect(pack.symbol(named: "gear")?.accessibilityLabel == "Settings")
    #expect(pack.symbol(named: "bell")?.accessibilityLabel == "Notifications")
    #expect(pack.symbol(named: "trash")?.accessibilityLabel == "Delete")
    #expect(pack.symbol(named: "sidebar.left")?.accessibilityLabel == "Sidebar")
    #expect(pack.symbol(named: "git-pull-request")?.accessibilityLabel == "Git Pull Request")
    #expect(MemoryLayout<EnvironmentValues>.size == MemoryLayout<Int>.size)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
  }

  @Test("100% of canonical symbols and 100% of SF Symbol & Lucide aliases resolve & rasterize")
  func everySymbolAndAliasRasterizationGate() throws {
    let pack = SerenaStarterSymbolPack.shared
    let catalog = SymbolCatalog.default
    let canonicalSet = Set(pack.allSymbolNames)

    // Verify 100% of canonical symbols resolve through SymbolCatalog.default and rasterize.
    for name in pack.allSymbolNames {
      let resolved = try #require(
        catalog.resolve(named: name),
        "Canonical symbol '\(name)' must resolve via SymbolCatalog.default"
      )
      let bytes = resolved.fullSVGBytes(strokeWidth: resolved.defaultStrokeWidth)
      let fb = try SVGRasterizer.rasterize(bytes, targetSize: (width: 48, height: 48))
      #expect(fb.width == 48 && fb.height == 48)
      let ink = Self.countInkPixels(fb)
      #expect(ink > 0, "Canonical symbol '\(name)' rasterized with zero ink pixels")
    }

    // Verify 100% of SF Symbol and classic Lucide aliases resolve onto canonical symbols.
    for alias in pack.allAliasNames {
      let target = try #require(
        pack.canonicalName(for: alias),
        "Alias '\(alias)' must map to a canonical name"
      )
      #expect(
        canonicalSet.contains(target),
        "Alias '\(alias)' target '\(target)' must be in allSymbolNames"
      )
      let resolved = try #require(
        catalog.resolve(named: alias),
        "Alias '\(alias)' must resolve via SymbolCatalog.default"
      )
      #expect(resolved.name == target)
    }
  }

  @Test("Explicit solid .fill variants carry strictly more ink than their stroke base")
  func solidFilledVariantsExceedOutlineInk() throws {
    let pairs: [(base: String, filled: String)] = [
      ("star", "star.fill"),
      ("heart", "heart.fill"),
      ("bookmark", "bookmark.fill"),
      ("folder", "folder.fill"),
      ("play", "play.fill"),
      ("circle", "circle.fill"),
      ("square", "square.fill"),
      ("zap", "bolt.fill"),
      ("flame", "flame.fill"),
      ("shield", "shield.fill"),
      ("cloud", "cloud.fill"),
    ]
    let catalog = SymbolCatalog.default
    for (base, filled) in pairs {
      let baseSym = try #require(catalog.resolve(named: base))
      let fillSym = try #require(catalog.resolve(named: filled))
      let baseFB = try SVGRasterizer.rasterize(
        baseSym.fullSVGBytes(strokeWidth: baseSym.defaultStrokeWidth),
        targetSize: (width: 48, height: 48)
      )
      let fillFB = try SVGRasterizer.rasterize(
        fillSym.fullSVGBytes(strokeWidth: fillSym.defaultStrokeWidth),
        targetSize: (width: 48, height: 48)
      )
      #expect(
        Self.totalAlpha(fillFB) > Self.totalAlpha(baseFB),
        "Expected filled variant '\(filled)' to have more ink than '\(base)'"
      )
    }
  }

  @Test("BuiltInIcon.allCases unify cleanly onto SerenaStarterSymbolPack with non-empty rasters")
  func builtInIconAllCasesUnified() throws {
    #expect(BuiltInIcon.allCases.count == 23)
    for icon in BuiltInIcon.allCases {
      let starterSym = SerenaStarterSymbolPack.shared.symbol(for: icon)
      #expect(starterSym.accessibilityLabel == icon.accessibilityLabel)

      let directFB = try icon.rasterize(size: 48, colorHex: "#FFFFFF")
      #expect(
        Self.countInkPixels(directFB) > 0,
        "BuiltInIcon.\(icon.rawValue) rasterized with zero ink"
      )

      let catalogSym = try #require(
        SymbolCatalog.default.resolve(named: icon.rawValue),
        "BuiltInIcon raw value '\(icon.rawValue)' must resolve via SymbolCatalog.default"
      )
      let catalogFB = try SVGRasterizer.rasterize(
        catalogSym.fullSVGBytes(strokeWidth: catalogSym.defaultStrokeWidth),
        targetSize: (width: 48, height: 48)
      )
      #expect(Self.countInkPixels(catalogFB) > 0)
    }
  }

  private static func countMatchingPixels(
    in fb: RGBA8Framebuffer,
    rect: LayoutRect,
    predicate: (RGBA8Pixel) -> Bool
  ) -> Int {
    let minX = max(Int(rect.x), 0)
    let maxX = min(Int(rect.x + rect.width), fb.width)
    let minY = max(Int(rect.y), 0)
    let maxY = min(Int(rect.y + rect.height), fb.height)
    var count = 0
    for y in minY..<maxY {
      for x in minX..<maxX where predicate(fb.pixel(x: x, y: y)) {
        count += 1
      }
    }
    return count
  }

  @Test("Palette badge emblems render distinct white & green pixels with GPU/Ref parity <= 1")
  @AppActor
  func paletteEmblemRenderingGPURefParity() async throws {
    let scene = HStack(alignment: .center, spacing: 12) {
      Image(systemName: "checkmark.circle.fill", size: 48)
        .symbolRenderingMode(.palette)
        .foregroundStyle(.white, .green)
        .id("emblem-check")
      Image(systemName: "xmark.circle.fill", size: 48)
        .symbolRenderingMode(.palette)
        .foregroundStyle(.white, .red)
        .id("emblem-x")
      Image(systemName: "exclamationmark.triangle.fill", size: 48)
        .symbolRenderingMode(.palette)
        .foregroundStyle(.white, .orange)
        .id("emblem-warn")
      Image(systemName: "info.circle.fill", size: 48)
        .symbolRenderingMode(.palette)
        .foregroundStyle(.white, .blue)
        .id("emblem-info")
      Image(systemName: "checkmark.circle.fill", size: 48)
        .symbolRenderingMode(.monochrome)
        .foregroundStyle(.green)
        .id("emblem-check-mono")
    }
    .padding(12)
    .background(.black)

    let gpuHost = await SerenaAppHost.start(
      root: scene, width: 320, height: 80, theme: .dark, preferNativeWebGPU: true
    )
    let refHost = await SerenaAppHost.start(
      root: scene, width: 320, height: 80, theme: .dark, preferNativeWebGPU: false
    )
    _ = try await gpuHost.commitAndRender(at: 0.0)
    _ = try await refHost.commitAndRender(at: 0.0)

    let gpuFB = await gpuHost.pipeline.framebuffer()
    let refFB = await refHost.pipeline.framebuffer()
    #expect(Self.maxChannelDelta(gpuFB, refFB) <= 1)

    let checkRect = try #require(gpuHost.layoutRect(forKey: "emblem-check"))
    let whitePixels = Self.countMatchingPixels(in: gpuFB, rect: checkRect) {
      $0.r > 220 && $0.g > 220 && $0.b > 220
    }
    let greenPixels = Self.countMatchingPixels(in: gpuFB, rect: checkRect) {
      $0.g > 150 && $0.r < 90 && $0.b < 110
    }
    #expect(whitePixels >= 20, "Expected crisp white checkmark pixels, found \(whitePixels)")
    #expect(greenPixels >= 200, "Expected solid green circle pixels, found \(greenPixels)")

    let monoRect = try #require(gpuHost.layoutRect(forKey: "emblem-check-mono"))
    let midGreen = Self.countMatchingPixels(in: gpuFB, rect: monoRect) {
      $0.g >= 45 && $0.g <= 145
    }
    let brightGreen = Self.countMatchingPixels(in: gpuFB, rect: monoRect) { $0.g >= 180 }
    #expect(midGreen >= 100 && brightGreen >= 15)
  }

  @Test("Scene-level fontResolutionPolicy propagates and restores default on nil reset")
  @AppActor
  func sceneFontResolutionPolicyPropagation() async {
    // Default .bundledOnly host: override -> update -> reset nil restores .bundledOnly.
    let defaultHost = await SerenaAppHost.start(root: Text("Hello"), width: 120, height: 40)
    #expect(defaultHost.session.fontResolutionPolicy == .bundledOnly)
    defaultHost.applySceneEnvironment { $0.fontResolutionPolicy = .synchronous }
    #expect(defaultHost.session.fontResolutionPolicy == .synchronous)
    defaultHost.applySceneEnvironment { $0.fontResolutionPolicy = .asyncNonBlocking }
    #expect(defaultHost.session.fontResolutionPolicy == .asyncNonBlocking)
    defaultHost.applySceneEnvironment { $0.fontResolutionPolicy = nil }
    #expect(defaultHost.session.fontResolutionPolicy == .bundledOnly)

    // DesktopWindowLoop-style .asyncNonBlocking host preserves default across unrelated updates
    // and restores .asyncNonBlocking when an override resets to nil.
    let liveHost = await SerenaAppHost.start(
      root: Text("Hello"),
      width: 120,
      height: 40,
      fontResolutionPolicy: .asyncNonBlocking
    )
    #expect(liveHost.session.fontResolutionPolicy == .asyncNonBlocking)
    liveHost.applySceneEnvironment { $0.theme = .dark }
    #expect(liveHost.session.fontResolutionPolicy == .asyncNonBlocking)
    liveHost.applySceneEnvironment { $0.fontResolutionPolicy = .synchronous }
    #expect(liveHost.session.fontResolutionPolicy == .synchronous)
    liveHost.applySceneEnvironment { $0.fontResolutionPolicy = nil }
    #expect(liveHost.session.fontResolutionPolicy == .asyncNonBlocking)
  }
}
