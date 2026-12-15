package import SerenaRender
import Synchronization

#if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
  internal import Metal
#endif

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Immutable, `Sendable` wrapper around a compiled `MTLRenderPipelineState`.
internal struct MetalRenderPipeline: Sendable, Equatable {
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    let raw: any MTLRenderPipelineState

    init(_ raw: any MTLRenderPipelineState) {
      self.raw = raw
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
      ObjectIdentifier(lhs.raw) == ObjectIdentifier(rhs.raw)
    }
  #endif
}

/// Immutable, `Sendable` wrapper around a compiled `MTLSamplerState`.
internal struct MetalSampler: Sendable {
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    let raw: any MTLSamplerState

    init(_ raw: any MTLSamplerState) {
      self.raw = raw
    }
  #endif
}

/// Collision-free cache key identifying a compiled MSL shader library by GPU device registry ID,
/// FNV-1a-64 hash, UTF-8 byte count, and exact MSL source text.
internal struct MetalLibraryCacheKey: Hashable, Sendable {
  let registryID: UInt64
  let safeMath: Bool
  let sourceHash: UInt64
  let sourceByteCount: Int
  let source: String

  init(registryID: UInt64, source: String, precomputedHash: UInt64? = nil, safeMath: Bool = false) {
    self.safeMath = safeMath
    self.registryID = registryID
    self.sourceHash = precomputedHash ?? Self.fnv1a64(source)
    self.sourceByteCount = source.utf8.count
    self.source = source
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.registryID == rhs.registryID
      && lhs.safeMath == rhs.safeMath
      && lhs.sourceHash == rhs.sourceHash
      && lhs.sourceByteCount == rhs.sourceByteCount
      && lhs.source == rhs.source
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(registryID)
    hasher.combine(safeMath)
    hasher.combine(sourceHash)
    hasher.combine(sourceByteCount)
  }

  static func fnv1a64(_ text: String) -> UInt64 {
    fnv1a64(bytes: text.utf8)
  }

  static func fnv1a64(bytes: some Sequence<UInt8>) -> UInt64 {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in bytes {
      hash ^= UInt64(byte)
      hash &*= 1_099_511_628_211
    }
    return hash
  }
}

/// Bounded, `Mutex`-synchronized cache of compiled `MTLLibrary` instances keyed by
/// `MetalLibraryCacheKey` with FIFO eviction so memory usage remains bounded with zero leaks.
internal final class MetalLibraryCache: Sendable {
  static let defaultCapacity = 16
  static let shared = MetalLibraryCache(capacity: defaultCapacity)

  struct Stats: Sendable, Equatable {
    let entryCount: Int
    let hitCount: Int
    let missCount: Int
  }

  private struct State: Sendable {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      var entries: [MetalLibraryCacheKey: Entry] = [:]
    #endif
    var insertionOrder: [MetalLibraryCacheKey] = []
    var hitCount = 0
    var missCount = 0
  }

  let capacity: Int
  private let state = Mutex<State>(State())

  init(capacity: Int = defaultCapacity) {
    self.capacity = max(capacity, 1)
  }

  var stats: Stats {
    state.withLock { s in
      #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
        return Stats(entryCount: s.entries.count, hitCount: s.hitCount, missCount: s.missCount)
      #else
        return Stats(entryCount: 0, hitCount: s.hitCount, missCount: s.missCount)
      #endif
    }
  }

  func cachedLibraryIdentity(
    context: MetalContext,
    source: String,
    shaderName: String = "customMSL"
  ) throws(SerenaGPUError) -> UInt {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      let lib = try library(device: context.device, source: source, shaderName: shaderName)
      return UInt(bitPattern: ObjectIdentifier(lib))
    #else
      throw .hardwareUnavailable("SerenaMetal is unavailable in this build configuration")
    #endif
  }

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    /// Preserve the compiler identity of the winning library across process cache hits.
    struct Entry: Sendable {
      let raw: any MTLLibrary
      let archiveID: String
    }

    func library(
      device: any MTLDevice,
      source: String,
      shaderName: String = "unifiedMSL",
      precomputedHash: UInt64? = nil, safeMath: Bool = false
    ) throws(SerenaGPUError) -> any MTLLibrary {
      try libraryWithCacheStatus(
        device: device,
        source: source,
        shaderName: shaderName,
        precomputedHash: precomputedHash, safeMath: safeMath
      ).entry.raw
    }

    func libraryWithCacheStatus(
      device: any MTLDevice,
      source: String,
      shaderName: String = "unifiedMSL",
      precomputedHash: UInt64? = nil, safeMath: Bool = false
    ) throws(SerenaGPUError) -> (entry: Entry, fromCache: Bool) {
      let key = MetalLibraryCacheKey(
        registryID: device.registryID,
        source: source,
        precomputedHash: precomputedHash, safeMath: safeMath
      )
      if let cached = lookup(key) {
        return (cached, true)
      }
      let compiled = try Self.compileMSL(
        device: device, source: source, shaderName: shaderName, safeMath: safeMath)
      let outcome = insertOrReuseWithHit(key: key, compiled: compiled)
      return (outcome.library, outcome.hitExisting)
    }

    func lookupCached(
      device: any MTLDevice,
      source: String,
      precomputedHash: UInt64? = nil
    ) -> Entry? {
      let key = MetalLibraryCacheKey(
        registryID: device.registryID,
        source: source,
        precomputedHash: precomputedHash
      )
      return lookup(key)
    }

    func insertCached(
      device: any MTLDevice,
      source: String,
      precomputedHash: UInt64? = nil,
      library: Entry
    ) -> Entry {
      let key = MetalLibraryCacheKey(
        registryID: device.registryID,
        source: source,
        precomputedHash: precomputedHash
      )
      return insertOrReuseWithHit(key: key, compiled: library).library
    }

    static func compileMSL(
      device: any MTLDevice,
      source: String,
      shaderName: String, safeMath: Bool = false
    ) throws(SerenaGPUError) -> Entry {
      let options = MTLCompileOptions()
      options.mathMode = safeMath ? .safe : .fast
      options.optimizationLevel = .default
      do {
        let library = try device.makeLibrary(source: source, options: options)
        let archiveID =
          "msl-\(options.languageVersion.rawValue)-\(options.mathMode.rawValue)"
          + "-\(options.optimizationLevel.rawValue)"
        return Entry(raw: library, archiveID: archiveID)
      } catch {
        throw .shaderCompilationFailed(shader: shaderName, message: String(describing: error))
      }
    }

    private func lookup(_ key: MetalLibraryCacheKey) -> Entry? {
      state.withLock { s in
        guard let existing = s.entries[key] else { return nil }
        s.hitCount &+= 1
        return existing
      }
    }

    private func insertOrReuseWithHit(
      key: MetalLibraryCacheKey,
      compiled: Entry
    ) -> (library: Entry, hitExisting: Bool) {
      let outcome: (winner: Entry, hit: Bool, released: Entry?) =
        state.withLock { s in
          if let existing = s.entries[key] {
            s.hitCount &+= 1
            return (existing, true, compiled)
          }
          var evicted: Entry?
          while s.entries.count >= capacity, !s.insertionOrder.isEmpty {
            let oldest = s.insertionOrder.removeFirst()
            if let removed = s.entries.removeValue(forKey: oldest) {
              evicted = removed
            }
          }
          s.entries[key] = compiled
          s.insertionOrder.append(key)
          s.missCount &+= 1
          return (compiled, false, evicted)
        }
      _ = outcome.released
      return (outcome.winner, outcome.hit)
    }
  #endif
}

/// Owner of an Apple Metal device, command queue, unified MSL library, linear sampler,
/// and thread-safe compiled render pipeline cache.
@safe
package final class MetalContext: Sendable {
  /// Windows and offscreen captures share the device, library and pipeline state.
  /// Each renderer owns a separate, independently releasable texture and buffer pool.
  private static let shared = Mutex<MetalContext?>(nil)

  internal static func processContext() throws(SerenaGPUError) -> MetalContext {
    try shared.withLock { (slot: inout MetalContext?) throws(SerenaGPUError) in
      if let slot { return slot }
      let context = try MetalContext()
      slot = context
      return context
    }
  }

  package var pipelineCacheID: ObjectIdentifier { ObjectIdentifier(pipelines) }

  /// Returns `true` when compiled with the `SerenaMetal` trait on Apple platforms and a hardware
  /// Metal device is available.
  package static var isSupported: Bool {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      return MTLCreateSystemDefaultDevice() != nil
    #else
      return false
    #endif
  }

  internal static let unifiedMSLHash: UInt64 = MetalLibraryCacheKey.fnv1a64(
    MetalShaders.unifiedMSLSource
  )
  internal static let unifiedMSLHashHex: String = MetalBinaryArchiveCache.formatHex64(
    unifiedMSLHash
  )

  /// Capabilities and identity of the active Metal GPU adapter.
  package let adapterInfo: WebGPUAdapterInfo

  /// Hardware Metal device registry identifier used to key compiled binary archives.
  package let deviceRegistryID: UInt64

  /// Cold-start shader library and `MTLBinaryArchive` load telemetry for this context.
  package let startupMetrics: MetalStartupMetrics

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    internal let device: any MTLDevice
    internal let readbackQueue: any MTLCommandQueue
    internal let library: any MTLLibrary
  #endif

  internal let linearSampler: MetalSampler
  internal let binaryArchive: MetalBinaryArchiveCache?
  internal let pipelines: MetalPipelineCache

  internal var libraryIdentity: UInt {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      return UInt(bitPattern: ObjectIdentifier(library))
    #else
      return 0
    #endif
  }

  /// Initializes a native Apple Metal device, retrieves or loads the unified shader library
  /// (precompiled `.metallib` when valid, bounded process cache, or runtime MSL fallback), opens
  /// the persistent `MTLBinaryArchive`, and prepares the on-demand pipeline cache.
  package convenience init() throws(SerenaGPUError) {
    try self.init(
      archiveDirectory: nil,
      metallibPath: nil,
      disableBinaryArchive: false,
      bypassProcessLibraryCache: false
    )
  }

  /// Package initializer enabling isolated cache directories and `.metallib` paths for parallel
  /// testing without mutating process-wide environment variables.
  package init(
    archiveDirectory: String? = nil,
    metallibPath: String? = nil,
    disableBinaryArchive: Bool = false,
    bypassProcessLibraryCache: Bool = false
  ) throws(SerenaGPUError) {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard let device = MTLCreateSystemDefaultDevice() else {
        throw .hardwareUnavailable("No Metal device available")
      }
      guard let commandQueue = device.makeCommandQueue() else {
        throw .hardwareUnavailable("Failed to create MTLCommandQueue")
      }
      let maxTex = Self.maxTextureDimension2D(on: device)
      let info = WebGPUAdapterInfo(
        backendKind: .metalNative,
        name: device.name,
        libraryPath: "<native:Metal>",
        supportsDualSourceBlending: true,
        supportsUnifiedMemoryDirectWrite: device.hasUnifiedMemory,
        maxTextureDimension2D: maxTex,
        supportsTimestampQueries: device.supportsCounterSampling(.atStageBoundary)
      )

      let cacheDir = MetalBinaryArchiveCache.resolveCacheDirectory(override: archiveDirectory)
      let loadedLib = try MetalLibraryLoader.resolveUnifiedLibrary(
        device: device,
        source: MetalShaders.unifiedMSLSource,
        mslHash: Self.unifiedMSLHash,
        mslHashHex: Self.unifiedMSLHashHex,
        metallibPath: metallibPath,
        cacheDirectory: cacheDir,
        bypassProcessCache: bypassProcessLibraryCache
      )
      let archiveCache = MetalBinaryArchiveCache(
        device: device,
        mslHash: Self.unifiedMSLHash,
        libraryID: loadedLib.entry.archiveID,
        archiveDirectory: archiveDirectory,
        disableBinaryArchive: disableBinaryArchive
      )
      let sampler = try Self.createLinearSampler(device: device)

      self.adapterInfo = info
      self.deviceRegistryID = device.registryID
      self.startupMetrics = MetalStartupMetrics(
        librarySource: loadedLib.source,
        binaryArchiveLoaded: archiveCache.loadedFromDisk,
        binaryArchivePath: archiveCache.archivePath,
        libraryLoadMs: loadedLib.loadMs,
        archiveLoadMs: archiveCache.loadDurationMs
      )
      self.device = device
      self.readbackQueue = commandQueue
      self.library = loadedLib.entry.raw
      self.linearSampler = sampler
      self.binaryArchive = archiveCache
      self.pipelines = MetalPipelineCache(
        device: device,
        library: loadedLib.entry.raw,
        supportsDualSource: info.supportsDualSourceBlending,
        binaryArchive: archiveCache
      )
    #else
      _ = archiveDirectory
      _ = metallibPath
      _ = disableBinaryArchive
      _ = bypassProcessLibraryCache
      throw .hardwareUnavailable("SerenaMetal is unavailable in this build configuration")
    #endif
  }

  deinit {
    binaryArchive?.flushPendingSync(duringShutdown: true)
    pipelines.releaseAll()
  }

  /// Waits up to five seconds for pending archive writes. On timeout the worker retains
  /// any batch in progress, and this call returns `false`.
  @discardableResult
  package func flushBinaryArchive() -> Bool {
    binaryArchive?.flushPendingSync() ?? false
  }

  /// Compiles and caches every Metal render pipeline specialization on the active GPU, returning
  /// the validated pipeline names.
  package func validateAllShaders() throws(SerenaGPUError) -> [String] {
    var validated: [String] = []
    validated.reserveCapacity(20)

    _ = try pipelines.uberPipeline(variant: .classic, blendMode: .sourceOver)
    validated.append("uber.classic.sourceOver")

    _ = try pipelines.uberPipeline(variant: .windfoil, blendMode: .sourceOver)
    validated.append("uber.windfoil.sourceOver")

    _ = try pipelines.uberPipeline(variant: .windfoil, blendMode: .additive)
    validated.append("uber.windfoil.additive")
    _ = try pipelines.uberPipeline(variant: .windfoil, blendMode: .unitClamp)
    validated.append("uber.windfoil.unitClamp")

    if adapterInfo.supportsDualSourceBlending {
      _ = try pipelines.uberPipeline(variant: .lcdDualSource, blendMode: .dualSourceLCD)
      validated.append("uber.lcdDualSource")
    }

    for kind in [PrimitiveKind.rect, .shadow, .glyph] {
      _ = try pipelines.uberPipeline(variant: .windfoil, blendMode: .sourceOver, pinnedKind: kind)
      validated.append("uber.pinned.\(kind)")
    }

    _ = try pipelines.backdropDown()
    validated.append("backdropBlur.down")
    _ = try pipelines.backdropUp()
    validated.append("backdropBlur.up")
    _ = try pipelines.backdropComposite()
    validated.append("backdropComposite")

    _ = try pipelines.layerBlur(mode: 0)
    validated.append("layerBlur.normal")
    _ = try pipelines.uberPipeline(variant: .windfoil, blendMode: .dstOut)
    validated.append("uber.windfoil.dstOut")
    _ = try pipelines.layerBlur(mode: 2)
    validated.append("layerBlur.areaPrefilter")
    _ = try pipelines.layerBlur(mode: 3)
    validated.append("layerBlur.shadowComposite")

    _ = try pipelines.clearColor()
    validated.append("clearColor")

    _ = try pipelines.effectPipeline()
    validated.append("effect")

    for format in [MetalPixelFormat.rgba8Unorm, .bgra8Unorm, .bgra8UnormSRGB] {
      _ = try pipelines.presentBlit(format: format)
      validated.append("presentBlit.\(format)")
    }
    return validated
  }

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    private static func createLinearSampler(
      device: any MTLDevice
    ) throws(SerenaGPUError) -> MetalSampler {
      let descriptor = MTLSamplerDescriptor()
      descriptor.minFilter = .linear
      descriptor.magFilter = .linear
      descriptor.mipFilter = .notMipmapped
      descriptor.sAddressMode = .clampToEdge
      descriptor.tAddressMode = .clampToEdge
      descriptor.rAddressMode = .clampToEdge
      descriptor.maxAnisotropy = 1
      descriptor.lodMinClamp = 0.0
      descriptor.lodMaxClamp = 32.0
      guard let sampler = device.makeSamplerState(descriptor: descriptor) else {
        throw .deviceError("Failed to create linear MTLSamplerState")
      }
      return MetalSampler(sampler)
    }
  #endif
}

#if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
  extension MetalPixelFormat {
    internal var mtlPixelFormat: MTLPixelFormat {
      switch self {
      case .rgba16Float:
        return .rgba16Float
      case .rgba8Unorm:
        return .rgba8Unorm
      case .bgra8Unorm:
        return .bgra8Unorm
      case .bgra8UnormSRGB:
        return .bgra8Unorm_srgb
      case .r8Unorm:
        return .r8Unorm
      case .rgba8UnormSRGB:
        return .rgba8Unorm_srgb
      case .rgba32Uint:
        return .rgba32Uint
      }
    }
  }

  extension MetalTextureUsage {
    internal var mtlTextureUsage: MTLTextureUsage {
      var usage: MTLTextureUsage = []
      if contains(.shaderRead) { usage.insert(.shaderRead) }
      if contains(.renderTarget) { usage.insert(.renderTarget) }
      if contains(.shaderWrite) { usage.insert(.shaderWrite) }
      return usage.isEmpty ? .shaderRead : usage
    }
  }

  extension MetalPrimitiveType {
    internal var mtlPrimitiveType: MTLPrimitiveType {
      switch self {
      case .triangle:
        return .triangle
      case .triangleStrip:
        return .triangleStrip
      }
    }
  }
#endif
