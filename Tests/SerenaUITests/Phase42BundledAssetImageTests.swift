import Observation
import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@AppActor
@Observable
private final class Phase42TriggerModel {
  var tick: Int = 0
}

private struct Phase42BundledImagesView: View {
  let pngPath: String
  let bundle: ResourceBundleRef
  let missingPath: String
  let cache: ImageFileCache
  let model: Phase42TriggerModel

  var body: some View {
    let _ = model.tick
    HStack(spacing: 8) {
      Image(filePath: pngPath, cache: cache).id("disk-png")
      Image(named: "shape", in: bundle, cache: cache).id("bundle-svg")
      Image(filePath: missingPath, cache: cache).id("missing-img")
    }
    .padding(8)
    .background(.black)
  }
}

@Suite("Phase 42B — Bundled Image Assets: Image(filePath:), Image(named:in:), & BundleLocator")
struct Phase42BundledAssetImageTests {
  init() { ensureTestGPUBackendRegistered() }

  private static func makeTempDir(_ label: String) throws -> String {
    let name = "serena-p42b-\(label)-\(UInt64.random(in: 1...UInt64.max))"
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.path
  }

  private static func makeSolidPNG(
    width: Int,
    height: Int,
    rgba: (UInt8, UInt8, UInt8, UInt8)
  ) -> [UInt8] {
    var fb = RGBA8Framebuffer(width: width, height: height)
    for i in 0..<(width * height) {
      let base = i * 4
      fb.bytes[base] = rgba.0
      fb.bytes[base + 1] = rgba.1
      fb.bytes[base + 2] = rgba.2
      fb.bytes[base + 3] = rgba.3
    }
    return PNGCodec.encode(fb)
  }

  private static func makeSolidSVG(width: Int, height: Int, hexColor: String) -> [UInt8] {
    let svg =
      "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"\(height)\" "
      + "viewBox=\"0 0 \(width) \(height)\">"
      + "<rect x=\"0\" y=\"0\" width=\"\(width)\" height=\"\(height)\" fill=\"\(hexColor)\"/>"
      + "</svg>"
    return Array(svg.utf8)
  }

  private static func writeFile(_ bytes: [UInt8], at path: String) throws {
    let url = URL(fileURLWithPath: path)
    let parent = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    try Data(bytes).write(to: url)
  }

  private static func regionPixelCount(
    in fb: RGBA8Framebuffer,
    rect: LayoutRect,
    matching predicate: (RGBA8Pixel) -> Bool
  ) -> Int {
    let x0 = max(Int(rect.x.rounded(.down)), 0)
    let y0 = max(Int(rect.y.rounded(.down)), 0)
    let x1 = min(Int((rect.x + rect.width).rounded(.up)), fb.width)
    let y1 = min(Int((rect.y + rect.height).rounded(.up)), fb.height)
    guard x0 < x1 && y0 < y1 else { return 0 }
    var count = 0
    for y in y0..<y1 {
      for x in x0..<x1 where predicate(fb.pixel(x: x, y: y)) {
        count += 1
      }
    }
    return count
  }

  @Test("Memory layout budgets stay intact and AsyncImageLoader.default enforces URL schemes")
  func memoryLayoutAndAsyncImageLoaderDefaults() async throws {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
    #expect(MemoryLayout<GPUInstance>.size == 128)
    #expect(ImageFileCache.defaultMaxFileBytes == 32 * 1_024 * 1_024)

    let httpsURL = try #require(URL(string: "https://example.com/photo.png"))
    await #expect(throws: AsyncImageError.unsupportedURLScheme("https")) {
      _ = try await AsyncImageLoader.default.load(from: httpsURL)
    }
    let httpURL = try #require(URL(string: "http://example.com/photo.png"))
    await #expect(throws: AsyncImageError.unsupportedURLScheme("http")) {
      _ = try await AsyncImageLoader.default.load(from: httpURL)
    }

    let pngBytes = Self.makeSolidPNG(width: 4, height: 4, rgba: (10, 20, 30, 255))
    let dataURL = try #require(
      URL(string: "data:image/png;base64,\(Data(pngBytes).base64EncodedString())")
    )
    let loadedData = try await AsyncImageLoader.default.load(from: dataURL)
    #expect(loadedData == pngBytes)
  }

  @Test("Image(filePath:) decodes PNG & SVG, caches hits, invalidates on edit, and evicts LRU")
  func imageFilePathDecodeCacheHitInvalidationAndEviction() throws {
    let dir = try Self.makeTempDir("file-cache")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let pngPath = "\(dir)/red.png"
    let svgPath = "\(dir)/green.svg"
    let thirdPath = "\(dir)/yellow.png"
    let symlinkPath = "\(dir)/red-link.png"
    try Self.writeFile(
      Self.makeSolidPNG(width: 16, height: 12, rgba: (255, 0, 0, 255)), at: pngPath)
    try Self.writeFile(Self.makeSolidSVG(width: 24, height: 24, hexColor: "#00ff00"), at: svgPath)
    try Self.writeFile(
      Self.makeSolidPNG(width: 10, height: 10, rgba: (255, 255, 0, 255)),
      at: thirdPath
    )
    try FileManager.default.createSymbolicLink(atPath: symlinkPath, withDestinationPath: pngPath)

    let cache = ImageFileCache(maxEntries: 2, maxBytes: 1_000_000)

    let img1 = Image(filePath: pngPath, cache: cache)
    #expect(img1.framebuffer.width == 16 && img1.framebuffer.height == 12)
    let p1 = img1.framebuffer.pixel(x: 8, y: 6)
    #expect(p1.r == 255 && p1.g == 0 && p1.b == 0 && p1.a == 255)
    #expect(cache.stats.misses == 1 && cache.stats.hits == 0 && cache.stats.entryCount == 1)

    // Repeated call and symlink call both hit cache with zero re-decode.
    let img2 = Image(filePath: pngPath, cache: cache)
    let imgSym = Image(filePath: symlinkPath, cache: cache)
    #expect(img2.key == img1.key && imgSym.key == img1.key)
    #expect(cache.stats.misses == 1 && cache.stats.hits == 2)

    // SVG decodes with explicit targetSize and caches alongside PNG.
    let svgImg = Image(filePath: svgPath, targetSize: (32, 32), cache: cache)
    #expect(svgImg.framebuffer.width == 32 && svgImg.framebuffer.height == 32)
    let sp = svgImg.framebuffer.pixel(x: 16, y: 16)
    #expect(sp.r == 0 && sp.g == 255 && sp.b == 0 && sp.a == 255)
    #expect(cache.stats.misses == 2 && cache.stats.entryCount == 2)

    // Overwriting file with different size invalidates stale entry cleanly.
    try Self.writeFile(
      Self.makeSolidPNG(width: 20, height: 14, rgba: (0, 0, 255, 255)), at: pngPath)
    let updated = Image(filePath: pngPath, cache: cache)
    #expect(updated.framebuffer.width == 20 && updated.framebuffer.height == 14)
    #expect(updated.framebuffer.pixel(x: 10, y: 7).b == 255)
    #expect(cache.stats.misses == 3 && cache.stats.entryCount == 2)

    // Inserting a 3rd entry evicts the LRU entry (svgPath), keeping pngPath and thirdPath.
    _ = Image(filePath: thirdPath, cache: cache)
    #expect(cache.stats.entryCount == 2 && cache.stats.evictions == 1)
    let missesBeforeHit = cache.stats.misses
    _ = Image(filePath: pngPath, cache: cache)
    #expect(cache.stats.misses == missesBeforeHit)

    // Byte-budget LRU eviction enforces maxBytes strictly.
    let tightCache = ImageFileCache(maxEntries: 16, maxBytes: 800)
    _ = Image(filePath: thirdPath, cache: tightCache)  // 10*10*4 = 400 bytes
    let tinyPath = "\(dir)/tiny.png"
    try Self.writeFile(Self.makeSolidPNG(width: 12, height: 12, rgba: (1, 2, 3, 255)), at: tinyPath)
    _ = Image(filePath: tinyPath, cache: tightCache)  // 12*12*4 = 576 bytes -> evicts thirdPath
    #expect(tightCache.stats.entryCount == 1 && tightCache.stats.currentBytes <= 800)
    #expect(tightCache.stats.evictions == 1)
  }

  @Test("Image(filePath:) degrades safely on missing, NUL, directory, corrupt, & oversized files")
  func imageFilePathGracefulFallbacks() throws {
    let dir = try Self.makeTempDir("fallbacks")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let corruptPath = "\(dir)/corrupt.png"
    let emptyPath = "\(dir)/empty.png"
    let validPath = "\(dir)/normal.png"
    try Self.writeFile([0x01, 0x02, 0x03, 0x04, 0x05], at: corruptPath)
    try Self.writeFile([], at: emptyPath)
    let normalPNG = Self.makeSolidPNG(width: 16, height: 16, rgba: (200, 100, 50, 255))
    try Self.writeFile(normalPNG, at: validPath)

    let cappedCache = ImageFileCache(maxEntries: 8, maxBytes: 1_000_000, maxFileBytes: 32)
    let fallbackCases: [Image] = [
      Image(filePath: "\(dir)/does-not-exist.png", cache: cappedCache),
      Image(filePath: "", cache: cappedCache),
      Image(filePath: "\(dir)/bad\0path.png", cache: cappedCache),
      Image(filePath: dir, cache: cappedCache),
      Image(filePath: corruptPath, cache: cappedCache),
      Image(filePath: emptyPath, cache: cappedCache),
      Image(filePath: validPath, targetSize: (0, 16), cache: cappedCache),
      Image(filePath: validPath, cache: cappedCache),  // > 32 byte file cap
    ]
    for image in fallbackCases {
      #expect(image.framebuffer.width == 0 && image.framebuffer.height == 0)
    }
    #expect(cappedCache.stats.entryCount == 0 && cappedCache.stats.misses == 0)

    // Same file loads cleanly with default 32 MiB cap.
    let okCache = ImageFileCache()
    let loaded = Image(filePath: validPath, scale: .nan, cache: okCache)
    #expect(loaded.framebuffer.width == 16 && loaded.framebuffer.height == 16)
    #expect(loaded.intrinsicDisplaySize == nil)
  }

  @Test("Image(named:in:subdirectory:) probes extensions, prefers @2x, and blocks path traversal")
  func imageNamedExtensionProbingHiDPIAndSubdirectory() throws {
    let dir = try Self.makeTempDir("named-assets")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    try Self.writeFile(
      Self.makeSolidPNG(width: 16, height: 12, rgba: (255, 0, 0, 255)),
      at: "\(dir)/hero.png"
    )
    try Self.writeFile(
      Self.makeSolidPNG(width: 32, height: 24, rgba: (0, 0, 255, 255)),
      at: "\(dir)/hero@2x.png"
    )
    try Self.writeFile(
      Self.makeSolidSVG(width: 24, height: 24, hexColor: "#00ff00"),
      at: "\(dir)/badge.svg"
    )
    try Self.writeFile(
      Self.makeSolidPNG(width: 10, height: 10, rgba: (255, 255, 0, 255)),
      at: "\(dir)/icons/spark.png"
    )

    let cache = ImageFileCache()
    let refFromURL = try #require(ResourceBundleRef(resourceURL: URL(fileURLWithPath: dir)))
    #expect(refFromURL == ResourceBundleRef.directory(dir))
    #expect(ResourceBundleRef(resourceURL: nil) == nil)
    #expect(ResourceBundleRef(resourceURL: URL(string: "https://example.com/res")) == nil)

    // Prefers @2x when present and computes 2x logical display size.
    let hiDPI = Image(named: "hero", in: refFromURL, cache: cache)
    #expect(hiDPI.framebuffer.width == 32 && hiDPI.framebuffer.height == 24)
    #expect(hiDPI.framebuffer.pixel(x: 16, y: 12).b == 255)
    #expect(hiDPI.intrinsicDisplaySize == SIMD2(16, 12))

    // preferHiDPI: false selects 1x asset directly.
    let lowDPI = Image(named: "hero", in: dir, preferHiDPI: false, cache: cache)
    #expect(lowDPI.framebuffer.width == 16 && lowDPI.framebuffer.height == 12)
    #expect(lowDPI.framebuffer.pixel(x: 8, y: 6).r == 255)
    #expect(lowDPI.intrinsicDisplaySize == nil)

    // Extension probing finds SVG and subdirectory lookup finds icons/spark.png.
    let svgImg = Image(named: "badge", in: dir, cache: cache)
    #expect(svgImg.framebuffer.width == 24 && svgImg.framebuffer.height == 24)
    #expect(svgImg.framebuffer.pixel(x: 12, y: 12).g == 255)

    let subImg = Image(named: "spark", in: dir, subdirectory: "icons", cache: cache)
    #expect(subImg.framebuffer.width == 10 && subImg.framebuffer.height == 10)
    #expect(
      subImg.framebuffer.pixel(x: 5, y: 5).r == 255 && subImg.framebuffer.pixel(x: 5, y: 5).g == 255
    )

    let relImg = Image(named: "icons/spark", in: dir, cache: cache)
    #expect(relImg.key == subImg.key)

    // Path traversal & NUL names degrade safely without escaping the bundle root.
    #expect(Image(named: "../hero", in: "\(dir)/icons", cache: cache).framebuffer.width == 0)
    #expect(Image(named: "/etc/passwd", in: dir, cache: cache).framebuffer.width == 0)
    #expect(
      Image(named: "spark", in: dir, subdirectory: "../icons", cache: cache).framebuffer.width == 0)
    #expect(Image(named: "bad\0asset", in: dir, cache: cache).framebuffer.width == 0)
  }
}

extension Phase42BundledAssetImageTests {
  @Test("BundleLocator resolves packaged macOS .app and Linux AppDir .bundle layouts")
  func bundleLocatorMacOSAppAndLinuxAppDirLayouts() throws {
    let root = try Self.makeTempDir("packaged-layouts")
    defer { try? FileManager.default.removeItem(atPath: root) }

    // Simulated macOS .app bundle layout: Demo.app/Contents/Resources/Demo_Demo.bundle
    let macApp = "\(root)/Demo.app"
    let macExe = "\(macApp)/Contents/MacOS/Demo"
    let macBundle = "\(macApp)/Contents/Resources/Demo_Demo.bundle"
    try Self.writeFile([0xCF, 0xFA, 0xED, 0xFE], at: macExe)
    try Self.writeFile(
      Self.makeSolidPNG(width: 20, height: 20, rgba: (255, 0, 0, 255)),
      at: "\(macBundle)/logo.png"
    )
    try Self.writeFile(
      Self.makeSolidPNG(width: 40, height: 40, rgba: (0, 255, 255, 255)),
      at: "\(macBundle)/logo@2x.png"
    )
    try Self.writeFile(
      Self.makeSolidSVG(width: 16, height: 16, hexColor: "#00ff00"),
      at: "\(macBundle)/Contents/Resources/icons/mark.svg"
    )

    // Simulated Linux AppDir layout: Demo.AppDir/usr/share/Demo_Demo.bundle & usr/bin/*.resources
    let appDir = "\(root)/Demo.AppDir"
    let linuxExe = "\(appDir)/usr/bin/Demo"
    let linuxShareBundle = "\(appDir)/usr/share/Demo_Demo.bundle"
    let linuxBinBundle = "\(appDir)/usr/bin/Extra_Extra.resources"
    try Self.writeFile([0x7F, 0x45, 0x4C, 0x46], at: linuxExe)
    try Self.writeFile(
      Self.makeSolidPNG(width: 28, height: 18, rgba: (255, 128, 0, 255)),
      at: "\(linuxShareBundle)/banner.png"
    )
    try Self.writeFile(
      Self.makeSolidPNG(width: 12, height: 12, rgba: (255, 0, 255, 255)),
      at: "\(linuxBinBundle)/dot.png"
    )

    let cache = ImageFileCache()

    // macOS .app lookup by app root and executable path.
    let locatedMac = try #require(BundleLocator.locateBundle(named: "Demo_Demo", in: macApp))
    #expect(locatedMac.directoryPath == macBundle)
    let locatedMacFromExe = try #require(
      BundleLocator.locateBundle(named: "Demo_Demo", relativeToExecutable: macExe)
    )
    #expect(locatedMacFromExe.directoryPath.hasSuffix("Demo_Demo.bundle"))

    let macLogoPath = try #require(
      BundleLocator.findResource(named: "logo", inBundleDirectory: macApp)
    )
    #expect(macLogoPath.hasSuffix("logo@2x.png"))
    let macLogo = Image(named: "logo", in: macApp, cache: cache)
    #expect(macLogo.framebuffer.width == 40 && macLogo.framebuffer.height == 40)
    #expect(macLogo.intrinsicDisplaySize == SIMD2(20, 20))
    #expect(macLogo.framebuffer.pixel(x: 20, y: 20).g == 255)

    let macNestedSVG = Image(named: "mark", in: macApp, subdirectory: "icons", cache: cache)
    #expect(macNestedSVG.framebuffer.width == 16 && macNestedSVG.framebuffer.height == 16)
    #expect(macNestedSVG.framebuffer.pixel(x: 8, y: 8).g == 255)

    // Linux AppDir lookup across usr/share/<Name>.bundle and usr/bin/<Name>.resources.
    let locatedLinux = try #require(ResourceBundleRef.locate(named: "Demo_Demo", in: appDir))
    #expect(locatedLinux.directoryPath == linuxShareBundle)
    let locatedLinuxExe = try #require(
      BundleLocator.locateBundle(named: "Demo_Demo", relativeToExecutable: linuxExe)
    )
    #expect(locatedLinuxExe.directoryPath.hasSuffix("usr/share/Demo_Demo.bundle"))
    #expect(
      BundleLocator.locateBundle(named: "Extra_Extra", in: appDir)?.directoryPath == linuxBinBundle)

    let linuxBanner = Image(named: "banner", in: appDir, cache: cache)
    #expect(linuxBanner.framebuffer.width == 28 && linuxBanner.framebuffer.height == 18)
    #expect(linuxBanner.framebuffer.pixel(x: 14, y: 9).r == 255)

    let linuxDot = Image(named: "dot", in: appDir, cache: cache)
    #expect(linuxDot.framebuffer.width == 12 && linuxDot.framebuffer.height == 12)
    #expect(linuxDot.framebuffer.pixel(x: 6, y: 6).b == 255)
  }

  @Test("GPU rendering in SerenaAppHost renders non-empty PNG & SVG pixels with zero re-decode")
  @AppActor
  func gpuRenderBundledAssetsAndRepeatedRenderCacheHit() async throws {
    let dir = try Self.makeTempDir("gpu-render")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let pngPath = "\(dir)/square.png"
    let bundleDir = "\(dir)/Assets.bundle"
    try Self.writeFile(
      Self.makeSolidPNG(width: 32, height: 32, rgba: (255, 0, 0, 255)),
      at: pngPath
    )
    try Self.writeFile(
      Self.makeSolidSVG(width: 32, height: 32, hexColor: "#00ff00"),
      at: "\(bundleDir)/shape.svg"
    )

    let cache = ImageFileCache()
    let model = Phase42TriggerModel()
    let host = await SerenaAppHost.start(
      root: Phase42BundledImagesView(
        pngPath: pngPath,
        bundle: .directory(bundleDir),
        missingPath: "\(dir)/missing.png",
        cache: cache,
        model: model
      ),
      width: 160,
      height: 80
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(cache.stats.misses == 2 && cache.stats.hits == 0)

    let pngRect = try #require(host.layoutRect(forKey: "disk-png"))
    let svgRect = try #require(host.layoutRect(forKey: "bundle-svg"))
    #expect(abs(pngRect.width - 32) < 0.5 && abs(pngRect.height - 32) < 0.5)
    #expect(abs(svgRect.width - 32) < 0.5 && abs(svgRect.height - 32) < 0.5)

    let fb0 = await host.pipeline.framebuffer()
    let redPixels = Self.regionPixelCount(in: fb0, rect: pngRect) {
      $0.r > 200 && $0.g < 40 && $0.a > 200
    }
    let greenPixels = Self.regionPixelCount(in: fb0, rect: svgRect) {
      $0.g > 200 && $0.r < 40 && $0.a > 200
    }
    #expect(redPixels > 500)
    #expect(greenPixels > 500)

    let capturedPNG = try await host.capturePNG()
    _ = try PNGCodec.validate(capturedPNG)

    // Trigger repeated view re-evaluations and renders: zero additional disk decodes.
    for step in 1...3 {
      model.tick = step
      _ = try await host.commitAndRender(at: Double(step) * 0.016)
    }
    #expect(cache.stats.misses == 2)
    #expect(cache.stats.hits >= 6)

    // Steady renderFrame without commit preserves rendered pixels with zero extra decodes.
    _ = try await host.renderFrame(at: 0.080)
    let fbSteady = await host.pipeline.framebuffer()
    #expect(Self.regionPixelCount(in: fbSteady, rect: pngRect) { $0.r > 200 && $0.a > 200 } > 500)
    #expect(cache.stats.misses == 2)
  }

  @Test("ImageFileCache invalidates on mtime change alone and supports concurrent loads")
  func imageFileCacheMtimeOnlyInvalidationAndConcurrency() async throws {
    let dir = try Self.makeTempDir("mtime-concurrent")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let svgPath = "\(dir)/swatch.svg"
    let redSVG = Self.makeSolidSVG(width: 16, height: 16, hexColor: "#ff0000")
    let blueSVG = Self.makeSolidSVG(width: 16, height: 16, hexColor: "#0000ff")
    #expect(redSVG.count == blueSVG.count)
    try Self.writeFile(redSVG, at: svgPath)

    let cache = ImageFileCache(maxEntries: 8, maxBytes: 1_000_000)
    let first = Image(filePath: svgPath, cache: cache)
    #expect(first.framebuffer.pixel(x: 8, y: 8).r == 255)
    #expect(cache.stats.misses == 1)

    // Replace with identical byte length and bumped mtime -> must invalidate stale cache entry.
    try Self.writeFile(blueSVG, at: svgPath)
    let future = Date(timeIntervalSinceNow: 60)
    try FileManager.default.setAttributes([.modificationDate: future], ofItemAtPath: svgPath)
    let reloaded = Image(filePath: svgPath, cache: cache)
    #expect(reloaded.framebuffer.pixel(x: 8, y: 8).b == 255)
    #expect(cache.stats.misses == 2 && cache.stats.entryCount == 1)

    // Explicit extension & @2x stem resolution + missing named asset graceful fallback.
    try Self.writeFile(
      Self.makeSolidPNG(width: 24, height: 16, rgba: (0, 200, 100, 255)),
      at: "\(dir)/card@2x.png"
    )
    let explicit2x = Image(named: "card@2x", in: dir, cache: cache)
    #expect(explicit2x.framebuffer.width == 24 && explicit2x.intrinsicDisplaySize == SIMD2(12, 8))
    let withExt = Image(named: "card.png", in: dir, cache: cache)
    #expect(withExt.key == explicit2x.key)
    #expect(Image(named: "does-not-exist", in: dir, cache: cache).framebuffer.width == 0)

    // Concurrent reads across tasks share the cache safely.
    let expectedKey = reloaded.key
    let results = await withTaskGroup(of: ImageKey.self, returning: [ImageKey].self) { group in
      for _ in 0..<16 {
        group.addTask { Image(filePath: svgPath, cache: cache).key }
      }
      var keys: [ImageKey] = []
      for await key in group { keys.append(key) }
      return keys
    }
    #expect(results.count == 16 && results.allSatisfy { $0 == expectedKey })
    #expect(cache.stats.hits >= 16)
  }
}
