public import SerenaRef

/// Errors thrown by the native Apple Metal backend (`SerenaMetal`).
public enum MetalError: Error, Sendable, Equatable {
  case unavailable(String)
  case invalidViewport(width: Float, height: Float)
  case shaderCompilationFailed(shader: String, message: String)
  case pipelineCreationFailed(name: String, message: String)
  case resourceCreationFailed(String)
  case commandBufferFailed(String)
  case surfaceError(String)
  case readbackFailed(String)
}

/// Capabilities and identity reported by the active Apple Metal GPU device.
public struct MetalAdapterInfo: Sendable, Equatable {
  public let name: String
  public let hasUnifiedMemory: Bool
  public let maxTextureDimension2D: Int
  public let supportsDualSourceBlending: Bool
  public let supportsTimestampQueries: Bool
  public let registryID: UInt64

  public init(
    name: String,
    hasUnifiedMemory: Bool,
    maxTextureDimension2D: Int,
    supportsDualSourceBlending: Bool,
    supportsTimestampQueries: Bool,
    registryID: UInt64
  ) {
    self.name = name
    self.hasUnifiedMemory = hasUnifiedMemory
    self.maxTextureDimension2D = maxTextureDimension2D
    self.supportsDualSourceBlending = supportsDualSourceBlending
    self.supportsTimestampQueries = supportsTimestampQueries
    self.registryID = registryID
  }
}

/// Texture pixel formats supported by the native Apple Metal backend.
@frozen
public enum MetalPixelFormat: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable {
  case rgba16Float = 0
  case rgba8Unorm = 1
  case bgra8Unorm = 2
  case bgra8UnormSRGB = 3
  case r8Unorm = 4
  case rgba8UnormSRGB = 5
  case rgba32Uint = 6

  @inlinable
  public var bytesPerPixel: Int {
    switch self {
    case .rgba16Float:
      return 8
    case .rgba8Unorm, .bgra8Unorm, .bgra8UnormSRGB, .rgba8UnormSRGB:
      return 4
    case .r8Unorm:
      return 1
    case .rgba32Uint:
      return 16
    }
  }

  @inlinable
  public var isSRGB: Bool {
    self == .bgra8UnormSRGB || self == .rgba8UnormSRGB
  }
}

/// Render pipeline color blend modes supported by the native Apple Metal backend.
@frozen
public enum MetalBlendMode: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable {
  case sourceOver = 0
  case additive = 1
  case dualSourceLCD = 2
  case none = 3
  case dstIn = 4
}

/// Active uber-shader specialization mode for `SerenaMetal`.
@frozen
public enum MetalUberVariant: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case classic = 0
  case windfoil = 1
  case lcdDualSource = 2
}

/// Swapchain presentation pacing mode for `CAMetalLayer`.
@frozen
public enum MetalPresentMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case fifo = 0
  case fifoRelaxed = 1
  case immediate = 2
  case mailbox = 3

  @inlinable
  public var displaySyncEnabled: Bool {
    self == .fifo || self == .fifoRelaxed
  }
}

/// Swapchain presentation color space applied to a host `CAMetalLayer`.
@frozen
public enum SurfaceColorSpace: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case srgb = 0
  case displayP3 = 1
  case extendedLinearSRGB = 2
}

/// HDR / Extended Dynamic Range metadata attached to a `CAMetalLayer`.
@frozen
public enum EDRMetadataMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case none = 0
  case hdr10 = 1
  case hlg = 2
}

/// Active display Extended Dynamic Range headroom (`>= 1.0`, `potential >= current`).
@frozen
public struct EDRHeadroomInfo: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let current: Float
  public let potential: Float

  @inlinable
  public init(current: Float, potential: Float) {
    let safeCurrent = (current.isFinite && current >= 1.0) ? current : 1.0
    let safePotential =
      (potential.isFinite && potential >= safeCurrent) ? potential : safeCurrent
    self.current = safeCurrent
    self.potential = safePotential
  }
}

/// Complete swapchain configuration applied to a `MetalSurface` / `CAMetalLayer`.
@frozen
public struct MetalSurfaceConfiguration: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var width: Int
  public var height: Int
  public var pixelFormat: MetalPixelFormat
  public var presentMode: MetalPresentMode
  public var transparent: Bool
  public var colorSpace: SurfaceColorSpace
  public var enableEDR: Bool
  public var edrMetadata: EDRMetadataMode

  /// Resolved swapchain pixel format (automatically promoted to `.rgba16Float` for EDR or
  /// `.extendedLinearSRGB` color spaces).
  @inlinable
  public var effectivePixelFormat: MetalPixelFormat {
    (enableEDR || colorSpace == .extendedLinearSRGB) ? .rgba16Float : pixelFormat
  }

  /// Resolved swapchain color space (promoted to `.extendedLinearSRGB` whenever `enableEDR` is
  /// true so the `CAMetalLayer` matches the linear extended present-blit shader output).
  @inlinable
  public var effectiveColorSpace: SurfaceColorSpace {
    enableEDR ? .extendedLinearSRGB : colorSpace
  }

  @inlinable
  public init(
    width: Int,
    height: Int,
    pixelFormat: MetalPixelFormat = .bgra8Unorm,
    presentMode: MetalPresentMode = .fifo,
    transparent: Bool = false,
    colorSpace: SurfaceColorSpace = .srgb,
    enableEDR: Bool = false,
    edrMetadata: EDRMetadataMode = .none
  ) {
    self.width = width
    self.height = height
    self.pixelFormat = pixelFormat
    self.presentMode = presentMode
    self.transparent = transparent
    self.colorSpace = colorSpace
    self.enableEDR = enableEDR
    self.edrMetadata = edrMetadata
  }
}

/// Outcome of presenting one frame onto a live `CAMetalLayer` surface.
@frozen
public enum MetalSurfaceStatus: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case presented = 0
  case suboptimalPresented = 1
  case skippedOccluded = 2
  case needsReconfigure = 3
}

/// Opaque, `Sendable` wrapper around a host `CAMetalLayer` pointer passed across module boundaries.
@frozen
@safe
public struct MetalLayerHandle: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let bitPattern: UInt

  @inlinable
  public init(bitPattern: UInt) {
    self.bitPattern = bitPattern
  }

  @unsafe
  public init(_ pointer: UnsafeMutableRawPointer) {
    self.bitPattern = UInt(bitPattern: pointer)
  }

  @inlinable
  public var isNull: Bool { bitPattern == 0 }

  internal var rawPointer: UnsafeMutableRawPointer? {
    unsafe UnsafeMutableRawPointer(bitPattern: bitPattern)
  }
}

/// Zero-allocation per-frame Metal submission timings and command counters.
@frozen
public struct MetalSubmitTimings: BitwiseCopyable, Sendable, Equatable {
  public var uploadMs: Double
  public var encodeMs: Double
  public var submitMs: Double
  public var readbackMs: Double
  public var totalGpuMs: Double
  public var commandBufferCount: Int
  public var drawCallCount: Int
  public var layerPassCount: Int
  public var instanceCount: Int
  public var wasSkipped: Bool

  public static let zero = Self(
    uploadMs: 0.0,
    encodeMs: 0.0,
    submitMs: 0.0,
    readbackMs: 0.0,
    totalGpuMs: 0.0,
    commandBufferCount: 0,
    drawCallCount: 0,
    layerPassCount: 0,
    instanceCount: 0,
    wasSkipped: false
  )

  @inlinable
  public init(
    uploadMs: Double = 0.0,
    encodeMs: Double = 0.0,
    submitMs: Double = 0.0,
    readbackMs: Double = 0.0,
    totalGpuMs: Double = 0.0,
    commandBufferCount: Int = 0,
    drawCallCount: Int = 0,
    layerPassCount: Int = 0,
    instanceCount: Int = 0,
    wasSkipped: Bool = false
  ) {
    self.uploadMs = Self.sanitizeDuration(uploadMs)
    self.encodeMs = Self.sanitizeDuration(encodeMs)
    self.submitMs = Self.sanitizeDuration(submitMs)
    self.readbackMs = Self.sanitizeDuration(readbackMs)
    self.totalGpuMs = Self.sanitizeDuration(totalGpuMs)
    self.commandBufferCount = max(commandBufferCount, 0)
    self.drawCallCount = max(drawCallCount, 0)
    self.layerPassCount = max(layerPassCount, 0)
    self.instanceCount = max(instanceCount, 0)
    self.wasSkipped = wasSkipped
  }

  @inlinable
  internal static func sanitizeDuration(_ value: Double) -> Double {
    value.isFinite ? max(value, 0.0) : 0.0
  }
}

/// Target disposition for one balanced `Layer` / `LayerEnd` scope passed into `SerenaMetal`.
public enum MetalLayerDisposition: Sendable, Equatable {
  case skip
  case inline
  case render(rect: SIMD4<Float>, targetID: UInt64)
  case cached(rect: SIMD4<Float>, targetID: UInt64)

  public var targetID: UInt64? {
    switch self {
    case .render(_, let id), .cached(_, let id):
      return id
    case .skip, .inline:
      return nil
    }
  }

  public var isCached: Bool {
    if case .cached = self { return true }
    return false
  }
}

/// Planned layer scope descriptor consumed by the Metal frame renderer.
public struct MetalLayerScope: Sendable, Equatable {
  public let index: Int
  public let beginIndex: Int
  public let endIndex: Int
  public let parentIndex: Int?
  public let depth: Int
  public let disposition: MetalLayerDisposition
  public let blurSigma: Float
  public let isAdditive: Bool
  public let isDstIn: Bool
  public let isTurned: Bool
  public let isScaled: Bool

  public var isCached: Bool { disposition.isCached }

  public init(
    index: Int,
    beginIndex: Int,
    endIndex: Int,
    parentIndex: Int?,
    depth: Int,
    disposition: MetalLayerDisposition,
    blurSigma: Float,
    isAdditive: Bool,
    isDstIn: Bool = false,
    isTurned: Bool,
    isScaled: Bool = false
  ) {
    self.index = index
    self.beginIndex = beginIndex
    self.endIndex = endIndex
    self.parentIndex = parentIndex
    self.depth = depth
    self.disposition = disposition
    self.blurSigma = blurSigma
    self.isAdditive = isAdditive
    self.isDstIn = isDstIn
    self.isTurned = isTurned
    self.isScaled = isScaled
  }
}

/// Frame-level isolated layer execution plan for the Metal backend.
public struct MetalLayerPlan: Sendable, Equatable {
  public let scopes: [MetalLayerScope]
  public let hasUnbalancedScopes: Bool
  public let hasIsolatedLayers: Bool
  public let hasTurnedLayers: Bool
  public let hasBlurOrEffect: Bool

  public static let empty = Self(
    scopes: [],
    hasUnbalancedScopes: false,
    hasIsolatedLayers: false,
    hasTurnedLayers: false,
    hasBlurOrEffect: false
  )

  public init(
    scopes: [MetalLayerScope],
    hasUnbalancedScopes: Bool = false,
    hasIsolatedLayers: Bool = false,
    hasTurnedLayers: Bool = false,
    hasBlurOrEffect: Bool = false
  ) {
    self.scopes = scopes
    self.hasUnbalancedScopes = hasUnbalancedScopes
    self.hasIsolatedLayers = hasIsolatedLayers
    self.hasTurnedLayers = hasTurnedLayers
    self.hasBlurOrEffect = hasBlurOrEffect
  }
}

/// Partial-damage vs whole-frame redraw plan consumed by the Metal renderer.
public enum MetalKeptDraw: Sendable, Equatable {
  case partial([PixelRect])
  case whole

  public var isWhole: Bool {
    if case .whole = self { return true }
    return false
  }

  public var isPartialDamage: Bool {
    if case .partial = self { return true }
    return false
  }

  public var isNoOpSkip: Bool {
    if case .partial(let rects) = self { return rects.isEmpty }
    return false
  }
}

/// Texture usage bitmask for Metal render targets and shader resources.
internal struct MetalTextureUsage: OptionSet, BitwiseCopyable, Sendable, Equatable {
  let rawValue: UInt32

  static let shaderRead = Self(rawValue: 1 << 0)
  static let renderTarget = Self(rawValue: 1 << 1)
  static let shaderWrite = Self(rawValue: 1 << 2)
}

/// Primitive topology for Metal draw calls.
internal enum MetalPrimitiveType: UInt32, BitwiseCopyable, Sendable, Equatable {
  case triangle = 0
  case triangleStrip = 1
}
