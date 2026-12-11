import SerenaCore
import SerenaImage
import SerenaRender
import Testing

@testable import SerenaUI

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#endif

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension Phase42BundledAssetImageTests {
  private static func makeRegressionTempDir(_ label: String) throws -> String {
    let name = "serena-p42b-reg-\(label)-\(UInt64.random(in: 1...UInt64.max))"
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.path
  }

  private static func makeRegressionPNG(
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

  private static func makeRegressionSVG(width: Int, height: Int, hexColor: String) -> [UInt8] {
    let svg =
      "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"\(height)\" "
      + "viewBox=\"0 0 \(width) \(height)\">"
      + "<rect x=\"0\" y=\"0\" width=\"\(width)\" height=\"\(height)\" fill=\"\(hexColor)\"/>"
      + "</svg>"
    return Array(svg.utf8)
  }

  private static func writeRegressionFile(_ bytes: [UInt8], at path: String) throws {
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try Data(bytes).write(to: url)
  }

  @Test("Blocker 1: BundleLocator blocks symlink escapes while keeping intra-bundle symlinks")
  func bundleLocatorSymlinkContainmentRegression() throws {
    let root = try Self.makeRegressionTempDir("symlink-escape")
    defer { try? FileManager.default.removeItem(atPath: root) }

    let outsideDir = "\(root)/outside"
    let outsideSubdir = "\(outsideDir)/sub"
    let outsideBundle = "\(outsideDir)/External.bundle"
    let searchRoot = "\(root)/app-root"
    let bundleDir = "\(searchRoot)/Assets.bundle"

    try Self.writeRegressionFile(
      Self.makeRegressionPNG(width: 12, height: 12, rgba: (255, 0, 0, 255)),
      at: "\(outsideDir)/secret.png"
    )
    try Self.writeRegressionFile(
      Self.makeRegressionPNG(width: 12, height: 12, rgba: (255, 128, 0, 255)),
      at: "\(outsideSubdir)/leaked.png"
    )
    try Self.writeRegressionFile(
      Self.makeRegressionPNG(width: 12, height: 12, rgba: (128, 0, 255, 255)),
      at: "\(outsideBundle)/stolen.png"
    )
    try Self.writeRegressionFile(
      Self.makeRegressionPNG(width: 14, height: 14, rgba: (0, 255, 255, 255)),
      at: "\(bundleDir)/sibling.png"
    )

    // (a) File symlink inside bundle pointing outside.
    try FileManager.default.createSymbolicLink(
      atPath: "\(bundleDir)/escape.png", withDestinationPath: "\(outsideDir)/secret.png"
    )
    // (b) Subdirectory symlink inside bundle pointing outside.
    try FileManager.default.createSymbolicLink(
      atPath: "\(bundleDir)/ext-sub", withDestinationPath: outsideSubdir
    )
    // (c) .bundle symlink inside searchRoot pointing outside.
    try FileManager.default.createSymbolicLink(
      atPath: "\(searchRoot)/Escaped.bundle", withDestinationPath: outsideBundle
    )
    // (d) Intra-bundle symlink pointing to a sibling PNG inside the same bundle.
    try FileManager.default.createSymbolicLink(
      atPath: "\(bundleDir)/alias.png", withDestinationPath: "\(bundleDir)/sibling.png"
    )

    let cache = ImageFileCache()

    // (a) Outside file symlink rejected.
    #expect(BundleLocator.findResource(named: "escape", inBundleDirectory: bundleDir) == nil)
    #expect(Image(named: "escape", in: bundleDir, cache: cache).framebuffer.width == 0)

    // (b) Outside subdirectory symlink rejected.
    #expect(
      BundleLocator.findResource(
        named: "leaked", inBundleDirectory: bundleDir, subdirectory: "ext-sub"
      ) == nil
    )
    #expect(
      BundleLocator.findResource(named: "ext-sub/leaked", inBundleDirectory: bundleDir) == nil)
    #expect(
      Image(named: "leaked", in: bundleDir, subdirectory: "ext-sub", cache: cache).framebuffer.width
        == 0
    )

    // (c) Outside .bundle symlink rejected in both locateBundle and findResource.
    #expect(BundleLocator.locateBundle(named: "Escaped", in: searchRoot) == nil)
    #expect(BundleLocator.findResource(named: "stolen", inBundleDirectory: searchRoot) == nil)
    #expect(Image(named: "stolen", in: searchRoot, cache: cache).framebuffer.width == 0)

    // (d) Intra-bundle sibling symlink resolves and decodes cleanly.
    let intraPath = try #require(
      BundleLocator.findResource(named: "alias", inBundleDirectory: bundleDir)
    )
    #expect(intraPath.hasSuffix("sibling.png"))
    let intraImg = Image(named: "alias", in: bundleDir, cache: cache)
    #expect(intraImg.framebuffer.width == 14 && intraImg.framebuffer.height == 14)
    let p = intraImg.framebuffer.pixel(x: 7, y: 7)
    #expect(p.r == 0 && p.g == 255 && p.b == 255 && p.a == 255)
  }

  @Test("Blocker 2a/b: Exact maxFileBytes boundary and POSIX FIFO non-blocking fallback")
  func imageFileCacheBoundaryAndFIFORegression() throws {
    let dir = try Self.makeRegressionTempDir("boundary-fifo")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    // (a) Exact maxFileBytes boundary accepted; maxFileBytes + 1 rejected.
    let exactPath = "\(dir)/exact.png"
    let pngBytes = Self.makeRegressionPNG(width: 12, height: 10, rgba: (10, 200, 90, 255))
    try Self.writeRegressionFile(pngBytes, at: exactPath)
    let exactLen = pngBytes.count

    let exactCache = ImageFileCache(maxEntries: 8, maxBytes: 1_000_000, maxFileBytes: exactLen)
    let accepted = Image(filePath: exactPath, cache: exactCache)
    #expect(accepted.framebuffer.width == 12 && accepted.framebuffer.height == 10)
    #expect(exactCache.stats.entryCount == 1 && exactCache.stats.misses == 1)

    let underCache = ImageFileCache(maxEntries: 8, maxBytes: 1_000_000, maxFileBytes: exactLen - 1)
    let rejected = Image(filePath: exactPath, cache: underCache)
    #expect(rejected.framebuffer.width == 0 && rejected.framebuffer.height == 0)
    #expect(underCache.stats.entryCount == 0 && underCache.stats.misses == 0)

    // (b) POSIX FIFO safely returns empty fallback without blocking.
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let fifoPath = "\(dir)/pipe.fifo"
      let mkStatus = fifoPath.withCString { cPath in
        unsafe mkfifo(cPath, 0o600)
      }
      #expect(mkStatus == 0)
      let fifoCache = ImageFileCache()
      let fifoImg = Image(filePath: fifoPath, cache: fifoCache)
      #expect(fifoImg.framebuffer.width == 0 && fifoImg.framebuffer.height == 0)
      #expect(fifoCache.stats.entryCount == 0 && fifoCache.stats.misses == 0)
    #endif
  }

  @Test("Blocker 2c: Post-read size and mtime mismatches never poison cache under stale metadata")
  func imageFileCacheTOCTOUMismatchRegression() throws {
    let dir = try Self.makeRegressionTempDir("toctou-guard")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    // Size + content mutation between initial stat and read must not poison cache.
    let racePath = "\(dir)/race.png"
    try Self.writeRegressionFile(
      Self.makeRegressionPNG(width: 16, height: 12, rgba: (255, 0, 0, 255)), at: racePath
    )
    let raceCache = ImageFileCache()
    let racySizeResult = raceCache.loadInternal(filePath: racePath) {
      let replacement = Self.makeRegressionPNG(width: 20, height: 14, rgba: (0, 0, 255, 255))
      try? Data(replacement).write(to: URL(fileURLWithPath: racePath))
    }
    #expect(racySizeResult == nil)
    #expect(raceCache.stats.entryCount == 0 && raceCache.stats.misses == 0)

    let cleanAfterRace = try #require(raceCache.load(filePath: racePath))
    #expect(cleanAfterRace.framebuffer.width == 20 && cleanAfterRace.framebuffer.height == 14)
    #expect(raceCache.stats.entryCount == 1)

    // Same-size in-place mtime mutation between initial stat and read must not poison cache.
    let mtimeRacePath = "\(dir)/mtime-race.svg"
    let redSVG = Self.makeRegressionSVG(width: 16, height: 16, hexColor: "#ff0000")
    let blueSVG = Self.makeRegressionSVG(width: 16, height: 16, hexColor: "#0000ff")
    #expect(redSVG.count == blueSVG.count)
    try Self.writeRegressionFile(redSVG, at: mtimeRacePath)
    let mtimeCache = ImageFileCache()
    let racyMtimeResult = mtimeCache.loadInternal(filePath: mtimeRacePath) {
      try? Data(blueSVG).write(to: URL(fileURLWithPath: mtimeRacePath))
      let future = Date(timeIntervalSinceNow: 120)
      try? FileManager.default.setAttributes(
        [.modificationDate: future], ofItemAtPath: mtimeRacePath
      )
    }
    #expect(racyMtimeResult == nil)
    #expect(mtimeCache.stats.entryCount == 0)

    // Direct checks for shared post-read metadata helper (covers Windows path too).
    let baseMeta = CoreFileIdentity(mtimeSec: 1_700_000_000, mtimeNsec: 123, fileSize: 100)
    #expect(
      ImageFileCache.isConsistentRead(
        before: baseMeta, after: baseMeta, byteCount: 100, maxFileBytes: 100
      )
    )
    #expect(
      !ImageFileCache.isConsistentRead(
        before: baseMeta, after: nil, byteCount: 100, maxFileBytes: 100
      )
    )
    #expect(
      !ImageFileCache.isConsistentRead(
        before: baseMeta, after: baseMeta, byteCount: 99, maxFileBytes: 100
      )
    )
    #expect(
      !ImageFileCache.isConsistentRead(
        before: baseMeta, after: baseMeta, byteCount: 101, maxFileBytes: 100
      )
    )
    let diffNsec = CoreFileIdentity(mtimeSec: 1_700_000_000, mtimeNsec: 124, fileSize: 100)
    #expect(
      !ImageFileCache.isConsistentRead(
        before: baseMeta, after: diffNsec, byteCount: 100, maxFileBytes: 100
      )
    )
  }

  @Test("Suggestion 1: Multi-targetSize SVG cache stores distinct keys & invalidates both on edit")
  func multiTargetSizeSVGCacheAndInvalidation() throws {
    let dir = try Self.makeRegressionTempDir("svg-multisize")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let svgPath = "\(dir)/icon.svg"
    try Self.writeRegressionFile(
      Self.makeRegressionSVG(width: 24, height: 24, hexColor: "#ff0000"), at: svgPath
    )

    let cache = ImageFileCache(maxEntries: 8, maxBytes: 1_000_000)
    let small = Image(filePath: svgPath, targetSize: (16, 16), cache: cache)
    let large = Image(filePath: svgPath, targetSize: (48, 48), cache: cache)
    #expect(small.framebuffer.width == 16 && small.framebuffer.height == 16)
    #expect(large.framebuffer.width == 48 && large.framebuffer.height == 48)
    #expect(small.key != large.key)
    #expect(small.framebuffer.pixel(x: 8, y: 8).r == 255)
    #expect(large.framebuffer.pixel(x: 24, y: 24).r == 255)
    #expect(cache.stats.entryCount == 2 && cache.stats.misses == 2 && cache.stats.hits == 0)

    // Both sizes hit cache cleanly.
    #expect(Image(filePath: svgPath, targetSize: (16, 16), cache: cache).key == small.key)
    #expect(Image(filePath: svgPath, targetSize: (48, 48), cache: cache).key == large.key)
    #expect(cache.stats.misses == 2 && cache.stats.hits == 2)

    // Editing file invalidates BOTH cached targetSize entries cleanly.
    try Self.writeRegressionFile(
      Self.makeRegressionSVG(width: 24, height: 24, hexColor: "#0000ff"), at: svgPath
    )
    let future = Date(timeIntervalSinceNow: 90)
    try FileManager.default.setAttributes([.modificationDate: future], ofItemAtPath: svgPath)

    let smallAfter = Image(filePath: svgPath, targetSize: (16, 16), cache: cache)
    #expect(smallAfter.framebuffer.pixel(x: 8, y: 8).b == 255)
    #expect(cache.stats.entryCount == 1 && cache.stats.misses == 3)

    let largeAfter = Image(filePath: svgPath, targetSize: (48, 48), cache: cache)
    #expect(largeAfter.framebuffer.pixel(x: 24, y: 24).b == 255)
    #expect(largeAfter.key != smallAfter.key && largeAfter.key != large.key)
    #expect(cache.stats.entryCount == 2 && cache.stats.misses == 4)
  }
}
