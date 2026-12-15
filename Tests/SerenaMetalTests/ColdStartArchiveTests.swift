import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaMetal

#if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
  private import Metal
#endif

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Fast Cold Metal Startup (MTLBinaryArchive & .metallib Loader)")
struct ColdStartArchiveTests {
  // MARK: - Helpers

  private func makeTempDirectory(tag: String) throws -> URL {
    let base = FileManager.default.temporaryDirectory
    let pid = ProcessInfo.processInfo.processIdentifier
    let rand = UInt64.random(in: 0...UInt64.max)
    let unique = "serena-p38b-\(tag)-\(pid)-\(rand)"
    let dir = base.appendingPathComponent(unique, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func cleanupDirectory(_ dir: URL) {
    try? FileManager.default.removeItem(at: dir)
  }

  private func renderSimpleScene(
    using context: MetalContext,
    width: Int = 64,
    height: Int = 64
  ) throws -> (metal: RGBA8Framebuffer, ref: RGBA8Framebuffer) {
    let clear = SIMD4<Float>(0.05, 0.08, 0.12, 1.0)
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let instances: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(8, 8, 48, 48),
        radius: 10,
        fill: Color(red: 0.9, green: 0.25, blue: 0.2, alpha: 1.0),
        border: Color.white,
        borderWidth: 2
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(20, 20, 24, 24),
        radius: 6,
        fill: Color(red: 0.2, green: 0.75, blue: 0.95, alpha: 0.7)
      ),
    ]
    let renderer = try MetalRenderer(context: context)
    let metalFB = try renderer.renderOffscreen(
      width: width,
      height: height,
      clearColor: clear,
      globals: globals,
      instances: instances.span,
      variant: .windfoil,
      pinnedEnabled: true
    )
    var refFB = RGBA8Framebuffer(width: width, height: height)
    TiledRasterizer.render(
      into: &refFB, clearColor: clear, globals: globals, instances: instances
    )
    return (metalFB, refFB)
  }

  // MARK: - Pure-Swift Keying, Path Resolution, & Sidecar Validation

  @Test("Archive cache keying sanitizes device and OS components and formats 16-hex FNV-1a hash")
  func archiveKeyingAndFilenameFormatting() {
    #expect(MetalBinaryArchiveCache.formatHex64(0) == "0000000000000000")
    #expect(MetalBinaryArchiveCache.formatHex64(0x0123_4567_89AB_CDEF) == "0123456789abcdef")

    #expect(MetalBinaryArchiveCache.sanitizeKeyComponent("Apple M4 Max") == "apple_m4_max")
    #expect(
      MetalBinaryArchiveCache.sanitizeKeyComponent("Version 27.2 (Build 27C100)")
        == "version_27.2_build_27c100"
    )
    #expect(MetalBinaryArchiveCache.sanitizeKeyComponent("///   !!!") == "unknown")

    let nameA = MetalBinaryArchiveCache.archiveFilename(
      deviceName: "Apple M4 Max", osVersion: "27.2", mslHash: 0xDEAD_BEEF_CAFE_BABE
    )
    let nameB = MetalBinaryArchiveCache.archiveFilename(
      deviceName: "Apple M4 Max", osVersion: "27.2", mslHash: 0xDEAD_BEEF_CAFE_BABF
    )
    #expect(nameA == "serena-apple_m4_max-27.2-deadbeefcafebabe.binarchive")
    #expect(nameA != nameB)
  }

  @Test("Cache directory priority respects override, SERENA_METAL_CACHE_DIR, XDG, HOME, and temp")
  func cacheDirectoryResolutionPriority() {
    let envAll: [String: String] = [
      "SERENA_METAL_CACHE_DIR": "/env/metal",
      "XDG_CACHE_HOME": "/env/xdg",
      "HOME": "/env/home",
    ]
    #expect(
      MetalBinaryArchiveCache.resolveCacheDirectory(override: "/explicit/dir", environment: envAll)?
        .path == "/explicit/dir"
    )
    #expect(
      MetalBinaryArchiveCache.resolveCacheDirectory(override: nil, environment: envAll)?.path
        == "/env/metal"
    )
    #expect(
      MetalBinaryArchiveCache.resolveCacheDirectory(
        override: nil, environment: ["XDG_CACHE_HOME": "/env/xdg", "HOME": "/env/home"]
      )?.path == "/env/xdg/serena/metal"
    )
    #expect(
      MetalBinaryArchiveCache.resolveCacheDirectory(
        override: nil, environment: ["HOME": "/env/home"]
      )?.path == "/env/home/Library/Caches/dev.serena.metal"
    )
    let tempFallback = MetalBinaryArchiveCache.resolveCacheDirectory(
      override: nil, environment: [:]
    )
    #expect(tempFallback != nil)
    #expect(tempFallback?.lastPathComponent == "serena-metal-cache")

    #expect(
      MetalBinaryArchiveCache.isArchiveDisabled(
        explicitFlag: false, environment: ["SERENA_DISABLE_METAL_ARCHIVE": "1"]
      )
    )
    #expect(
      MetalBinaryArchiveCache.isArchiveDisabled(
        explicitFlag: false, environment: ["SERENA_DISABLE_METAL_ARCHIVE": "true"]
      )
    )
    #expect(
      !MetalBinaryArchiveCache.isArchiveDisabled(
        explicitFlag: false, environment: ["SERENA_DISABLE_METAL_ARCHIVE": "0"]
      )
    )
    #expect(MetalBinaryArchiveCache.isArchiveDisabled(explicitFlag: true, environment: [:]))
  }

  @Test("Sidecar hash parser accepts fnv1a64 key-value and bare 16-hex formats")
  func sidecarHashParsing() {
    let kv = "# Serena metallib\nfnv1a64=0123456789ABCDEF\nmsl_sha256=deadbeef\n"
    #expect(MetalLibraryLoader.parseHashSidecar(kv) == "0123456789abcdef")

    let bare = "  fedcba9876543210  \n"
    #expect(MetalLibraryLoader.parseHashSidecar(bare) == "fedcba9876543210")

    #expect(MetalLibraryLoader.parseHashSidecar("not-a-hash") == nil)
    #expect(MetalLibraryLoader.parseHashSidecar("fnv1a64=1234") == nil)
    #expect(MetalLibraryLoader.parseHashSidecar("") == nil)
  }

  // MARK: - Hardware Metal Binary Archive & Fallback Verification

  @Test(
    "MTLBinaryArchive serializes atomically and reloads on a fresh MetalContext",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func binaryArchiveSerializeAndReload() throws {
    let tempDir = try makeTempDirectory(tag: "archive-reload")
    defer { cleanupDirectory(tempDir) }

    // Cold launch: no archive on disk yet.
    let coldCtx = try MetalContext(archiveDirectory: tempDir.path)
    #expect(!coldCtx.startupMetrics.binaryArchiveLoaded)
    let archivePath = try #require(coldCtx.startupMetrics.binaryArchivePath)
    #expect(archivePath.hasPrefix(tempDir.path))
    #expect(coldCtx.startupMetrics.libraryLoadMs >= 0.0)
    #expect(coldCtx.startupMetrics.archiveLoadMs >= 0.0)

    let firstRender = try renderSimpleScene(using: coldCtx)
    let firstDiff = PixelDiff.compare(firstRender.metal, firstRender.ref, channelTolerance: 1)
    #expect(firstDiff.maxChannelDelta <= 1)
    let coldStats = coldCtx.binaryArchive?.stats
    #expect((coldStats?.hitCount ?? -1) == 0)
    #expect((coldStats?.missCount ?? 0) > 0)

    _ = coldCtx.flushBinaryArchive()
    #expect(FileManager.default.fileExists(atPath: archivePath))

    // Ensure atomic rename left zero stray temp files behind.
    let contents = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
    #expect(contents.filter { $0.contains(".tmp-") }.isEmpty)

    // Warm launch: fresh MetalContext loads persisted binary archive from disk and hits GPU ISA.
    let warmCtx = try MetalContext(archiveDirectory: tempDir.path)
    #expect(warmCtx.startupMetrics.binaryArchiveLoaded)
    #expect(warmCtx.startupMetrics.binaryArchivePath == archivePath)
    #expect(warmCtx.startupMetrics.archiveLoadMs >= 0.0)

    let secondRender = try renderSimpleScene(using: warmCtx)
    let secondDiff = PixelDiff.compare(secondRender.metal, secondRender.ref, channelTolerance: 1)
    #expect(secondDiff.maxChannelDelta <= 1)
    let warmStats = warmCtx.binaryArchive?.stats
    #expect((warmStats?.hitCount ?? 0) > 0)
    #expect((warmStats?.missCount ?? -1) == 0)
  }

  @Test(
    "Corrupt MTLBinaryArchive file is deleted gracefully and frames still render pixel-perfectly",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func corruptBinaryArchiveGracefulRecovery() throws {
    let tempDir = try makeTempDirectory(tag: "corrupt-archive")
    defer { cleanupDirectory(tempDir) }

    // Discover the exact archive path for this device/OS/MSL hash, then overwrite it with garbage.
    let probeCtx = try MetalContext(archiveDirectory: tempDir.path)
    let archivePath = try #require(probeCtx.startupMetrics.binaryArchivePath)
    let garbage = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0xFF, 0x13, 0x37, 0x42, 0x99])
    try garbage.write(to: URL(fileURLWithPath: archivePath))
    #expect(FileManager.default.fileExists(atPath: archivePath))

    // Fresh context must detect corruption, remove the bad file, and still render accurately.
    let recoveredCtx = try MetalContext(archiveDirectory: tempDir.path)
    #expect(!recoveredCtx.startupMetrics.binaryArchiveLoaded)
    #expect(recoveredCtx.startupMetrics.binaryArchivePath == archivePath)

    let rendered = try renderSimpleScene(using: recoveredCtx)
    let diff = PixelDiff.compare(rendered.metal, rendered.ref, channelTolerance: 1)
    #expect(diff.maxChannelDelta <= 1)

    // Flushing ensures a valid archive is persisted on disk and reloads cleanly.
    _ = recoveredCtx.flushBinaryArchive()
    #expect(FileManager.default.fileExists(atPath: archivePath))
    let reloadedCtx = try MetalContext(archiveDirectory: tempDir.path)
    #expect(reloadedCtx.startupMetrics.binaryArchiveLoaded)
  }

  @Test(
    "Disabled binary archive flag skips archive creation and reports binaryArchivePath == nil",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func disabledBinaryArchiveMode() throws {
    let tempDir = try makeTempDirectory(tag: "disabled-archive")
    defer { cleanupDirectory(tempDir) }

    let ctx = try MetalContext(archiveDirectory: tempDir.path, disableBinaryArchive: true)
    #expect(!ctx.startupMetrics.binaryArchiveLoaded)
    #expect(ctx.startupMetrics.binaryArchivePath == nil)
    #expect(!ctx.flushBinaryArchive())

    let rendered = try renderSimpleScene(using: ctx)
    let diff = PixelDiff.compare(rendered.metal, rendered.ref, channelTolerance: 1)
    #expect(diff.maxChannelDelta <= 1)

    let contents = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
    #expect(contents.isEmpty)
  }

  @Test(
    "Missing, corrupt, or hash-mismatched metallibPath falls back cleanly to runtime MSL",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func invalidAndMismatchedMetallibFallback() throws {
    let tempDir = try makeTempDirectory(tag: "metallib-fallback")
    defer { cleanupDirectory(tempDir) }

    // 1. Missing metallib path with bypassed process cache -> compiles via .runtimeMSL.
    let missingPath = tempDir.appendingPathComponent("does-not-exist.metallib").path
    let missingCtx = try MetalContext(
      archiveDirectory: tempDir.path,
      metallibPath: missingPath,
      disableBinaryArchive: true,
      bypassProcessLibraryCache: true
    )
    #expect(missingCtx.startupMetrics.librarySource == .runtimeMSL)
    #expect(missingCtx.startupMetrics.libraryLoadMs > 0.0)
    let renderMissing = try renderSimpleScene(using: missingCtx)
    #expect(
      PixelDiff.compare(renderMissing.metal, renderMissing.ref, channelTolerance: 1)
        .maxChannelDelta <= 1
    )

    // 2. Corrupt metallib bytes -> rejected cleanly, falls back to runtime MSL.
    let corruptURL = tempDir.appendingPathComponent("corrupt.metallib")
    try Data("not-a-valid-metallib-binary".utf8).write(to: corruptURL)
    let corruptCtx = try MetalContext(
      archiveDirectory: tempDir.path,
      metallibPath: corruptURL.path,
      disableBinaryArchive: true,
      bypassProcessLibraryCache: true
    )
    #expect(corruptCtx.startupMetrics.librarySource == .runtimeMSL)

    // 3. Mismatched .sha sidecar -> rejected before loading, falls back to runtime MSL.
    let mismatchedURL = tempDir.appendingPathComponent("stale.metallib")
    let sidecarURL = URL(fileURLWithPath: mismatchedURL.path + ".sha")
    try Data([0x4D, 0x54, 0x4C, 0x42, 0x00, 0x01]).write(to: mismatchedURL)
    try Data("fnv1a64=0000000000000000\n".utf8).write(to: sidecarURL)
    let mismatchedCtx = try MetalContext(
      archiveDirectory: tempDir.path,
      metallibPath: mismatchedURL.path,
      disableBinaryArchive: true,
      bypassProcessLibraryCache: false
    )
    #expect(mismatchedCtx.startupMetrics.librarySource != .precompiledMetallib)
    let renderMismatched = try renderSimpleScene(using: mismatchedCtx)
    #expect(
      PixelDiff.compare(renderMismatched.metal, renderMismatched.ref, channelTolerance: 1)
        .maxChannelDelta <= 1
    )
  }

  @Test(
    "Concurrent MetalContext pipeline validation and archive flushes stay atomic and uncorrupted",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func concurrentArchiveSerializationSafety() async throws {
    let tempDir = try makeTempDirectory(tag: "concurrent-archive")
    defer { cleanupDirectory(tempDir) }

    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<4 {
        group.addTask {
          let ctx = try MetalContext(archiveDirectory: tempDir.path)
          let validated = try ctx.validateAllShaders()
          #expect(validated.count == 20)
          _ = ctx.flushBinaryArchive()
        }
      }
      try await group.waitForAll()
    }

    let finalCtx = try MetalContext(archiveDirectory: tempDir.path)
    #expect(finalCtx.startupMetrics.binaryArchiveLoaded)
    let validated = try finalCtx.validateAllShaders()
    #expect(validated.count == 20)
    let contents = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
    #expect(contents.filter { $0.contains(".tmp-") }.isEmpty)
  }
}

extension ColdStartArchiveTests {
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    @Test(
      "Archive lookups keep caller descriptors isolated and queued snapshots independent",
      .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
    )
    func descriptorIsolation() throws {
      let dir = try makeTempDirectory(tag: "descriptor-isolation")
      defer { cleanupDirectory(dir) }
      let cold = try MetalContext(archiveDirectory: dir.path)
      let cache = try #require(cold.binaryArchive)
      let descriptor = MTLRenderPipelineDescriptor()
      let owned = try cold.device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor())
      descriptor.binaryArchives = [owned]
      descriptor.vertexFunction = cold.library.makeFunction(name: "clear_color_vs")
      descriptor.fragmentFunction = cold.library.makeFunction(name: "clear_color_fs")
      descriptor.colorAttachments[0].pixelFormat = .rgba16Float
      let miss = cache.tryMakePipelineFromArchive(
        device: cold.device, key: "clear", descriptor: descriptor
      )
      #expect(miss == nil)
      #expect(descriptor.binaryArchives?.first === owned)
      cache.recordMissedPipeline(key: "clear", descriptor: descriptor)
      descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
      cold.flushBinaryArchive()

      let warm = try MetalContext(archiveDirectory: dir.path)
      #expect(warm.startupMetrics.binaryArchiveLoaded)
      descriptor.colorAttachments[0].pixelFormat = .rgba16Float
      let hit = warm.binaryArchive?.tryMakePipelineFromArchive(
        device: warm.device, key: "clear", descriptor: descriptor
      )
      #expect(hit != nil)
      #expect(descriptor.binaryArchives?.first === owned)
    }
  #endif

  @Test("Required .metallib entry points cover the MetalPipelineCache shader functions")
  func requiredEntryPointsCompleteness() {
    #expect(MetalLibraryLoader.requiredEntryPoints.count == 17)
    let set = Set(MetalLibraryLoader.requiredEntryPoints)
    #expect(set.count == 17)
    let required = [
      "uber_vs", "uber_fs", "uber_fs_lcd", "uber_fs_unit_clamp",
      "backdrop_blur_fs_down",
      "layer_blur_fs",
      "clear_color_fs",
      "present_blit_fs",
      "effect_vs",
      "effect_fs",
    ]
    for name in required {
      #expect(set.contains(name))
    }
  }

  @Test(
    "Blocker 3: Interleaved pipeline misses and concurrent flushes on one context lose no entries",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func interleavedCompileAndConcurrentFlushOnSameContext() async throws {
    for run in 0..<3 {
      let tempDir = try makeTempDirectory(tag: "blocker3-flush-race-\(run)")
      defer { cleanupDirectory(tempDir) }

      let sharedCtx = try MetalContext(archiveDirectory: tempDir.path)
      #expect(!sharedCtx.startupMetrics.binaryArchiveLoaded)

      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          _ = try sharedCtx.pipelines.uberPipeline(variant: .classic, blendMode: .sourceOver)
          _ = sharedCtx.flushBinaryArchive()
          _ = try sharedCtx.pipelines.uberPipeline(variant: .windfoil, blendMode: .sourceOver)
          _ = sharedCtx.flushBinaryArchive()
          _ = try sharedCtx.pipelines.uberPipeline(variant: .windfoil, blendMode: .additive)
          _ = try sharedCtx.pipelines.uberPipeline(variant: .windfoil, blendMode: .unitClamp)
          _ = try sharedCtx.pipelines.uberPipeline(
            variant: .lcdDualSource, blendMode: .dualSourceLCD
          )
          for kind in [PrimitiveKind.rect, .shadow, .glyph] {
            _ = try sharedCtx.pipelines.uberPipeline(
              variant: .windfoil, blendMode: .sourceOver, pinnedKind: kind
            )
          }
        }
        group.addTask {
          _ = try sharedCtx.pipelines.backdropDown()
          _ = try sharedCtx.pipelines.backdropUp()
          _ = try sharedCtx.pipelines.backdropComposite()
          _ = try sharedCtx.pipelines.layerBlur(mode: 0)
          _ = try sharedCtx.pipelines.uberPipeline(variant: .windfoil, blendMode: .dstOut)
          _ = try sharedCtx.pipelines.layerBlur(mode: 2)
          _ = try sharedCtx.pipelines.layerBlur(mode: 3)
          _ = try sharedCtx.pipelines.clearColor()
          _ = try sharedCtx.pipelines.effectPipeline()
          for fmt in [MetalPixelFormat.rgba8Unorm, .bgra8Unorm, .bgra8UnormSRGB] {
            _ = try sharedCtx.pipelines.presentBlit(format: fmt)
          }
        }
        for _ in 0..<4 {
          group.addTask {
            for _ in 0..<6 {
              _ = sharedCtx.flushBinaryArchive()
              try? await Task.sleep(for: .milliseconds(2))
            }
          }
        }
        try await group.waitForAll()
      }
      _ = sharedCtx.flushBinaryArchive()

      let warmCtx = try MetalContext(archiveDirectory: tempDir.path)
      #expect(warmCtx.startupMetrics.binaryArchiveLoaded)
      let validated = try warmCtx.validateAllShaders()
      #expect(validated.count == 20)
      let warmStats = try #require(warmCtx.binaryArchive?.stats)
      #expect(warmStats.hitCount == 20)
      #expect(warmStats.missCount == 0)
      let contents = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
      #expect(contents.filter { $0.contains(".tmp-") }.isEmpty)
    }
  }

  @Test(
    "Warm-launch incremental miss rebuilds archive so subsequent launch hits both uber variants",
    .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
  )
  func warmLaunchIncrementalMissRebuildsCleanly() throws {
    let tempDir = try makeTempDirectory(tag: "incremental-miss")
    defer { cleanupDirectory(tempDir) }

    // Context 1: compiles uber.classic.sourceOver and flushes to disk.
    let ctx1 = try MetalContext(archiveDirectory: tempDir.path)
    #expect(!ctx1.startupMetrics.binaryArchiveLoaded)
    _ = try ctx1.pipelines.uberPipeline(variant: .classic, blendMode: .sourceOver)
    #expect(ctx1.flushBinaryArchive())

    // Context 2: loads from disk, hits classic, misses windfoil (shared uber_vs), and flushes.
    let ctx2 = try MetalContext(archiveDirectory: tempDir.path)
    #expect(ctx2.startupMetrics.binaryArchiveLoaded)
    _ = try ctx2.pipelines.uberPipeline(variant: .classic, blendMode: .sourceOver)
    _ = try ctx2.pipelines.uberPipeline(variant: .windfoil, blendMode: .sourceOver)
    let ctx2Stats = try #require(ctx2.binaryArchive?.stats)
    #expect(ctx2Stats.hitCount == 1)
    #expect(ctx2Stats.missCount == 1)
    #expect(ctx2.flushBinaryArchive())

    // Context 3: loads rebuilt archive from disk and hits BOTH variants with zero misses.
    let ctx3 = try MetalContext(archiveDirectory: tempDir.path)
    #expect(ctx3.startupMetrics.binaryArchiveLoaded)
    _ = try ctx3.pipelines.uberPipeline(variant: .classic, blendMode: .sourceOver)
    _ = try ctx3.pipelines.uberPipeline(variant: .windfoil, blendMode: .sourceOver)
    let ctx3Stats = try #require(ctx3.binaryArchive?.stats)
    #expect(ctx3Stats.hitCount == 2)
    #expect(ctx3Stats.missCount == 0)
    let contents = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
    #expect(contents.filter { $0.contains(".tmp-") }.isEmpty)
  }

  @Test("SerenaConfiguration.withValues controls SerenaMetal settings")
  func serenaConfigurationWithValuesControlsMetalSettings() throws {
    SerenaConfiguration.withValues([
      "SERENA_DISABLE_METAL_ARCHIVE": "true",
      "SERENA_METAL_CACHE_DIR": "  /cfg/metal-cache  ",
      "SERENA_METALLIB_PATH": "  /cfg/custom.metallib  ",
      "XDG_CACHE_HOME": "/cfg/xdg",
      "HOME": "/cfg/home",
    ]) {
      #expect(MetalBinaryArchiveCache.isArchiveDisabled(explicitFlag: false))
      #expect(
        MetalBinaryArchiveCache.resolveCacheDirectory(override: nil)?.path == "/cfg/metal-cache"
      )
      let candidates = MetalLibraryLoader.resolveCandidateMetallibURLs(
        explicitPath: nil, cacheDirectory: nil, mslHashHex: "0123456789abcdef"
      )
      #expect(candidates.first?.url.path == "/cfg/custom.metallib")
    }

    SerenaConfiguration.withValues([
      "SERENA_DISABLE_METAL_ARCHIVE": "0",
      "XDG_CACHE_HOME": "/cfg/xdg-only",
    ]) {
      #expect(!MetalBinaryArchiveCache.isArchiveDisabled(explicitFlag: false))
      #expect(
        MetalBinaryArchiveCache.resolveCacheDirectory(override: nil)?.path
          == "/cfg/xdg-only/serena/metal"
      )
    }

    if MetalTestEnv.isMetalAvailableOrRequired {
      let tempDir = try makeTempDirectory(tag: "cfg-override")
      defer { cleanupDirectory(tempDir) }

      try SerenaConfiguration.withValues(["SERENA_DISABLE_METAL_ARCHIVE": "1"]) {
        let disabledCtx = try MetalContext()
        #expect(disabledCtx.startupMetrics.binaryArchivePath == nil)
        #expect(!disabledCtx.startupMetrics.binaryArchiveLoaded)
      }

      try SerenaConfiguration.withValues(["SERENA_METAL_CACHE_DIR": tempDir.path]) {
        let customDirCtx = try MetalContext()
        let path = try #require(customDirCtx.startupMetrics.binaryArchivePath)
        #expect(path.hasPrefix(tempDir.path))
      }
    }
  }
}
