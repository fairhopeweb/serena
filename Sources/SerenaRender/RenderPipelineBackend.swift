public import SerenaCore
private import Synchronization

/// Backend-agnostic rendering contract consumed by `RenderPipeline` on `@RenderActor`,
/// decoupling runtime and UI modules from concrete GPU driver modules (`SerenaGPU`, `SerenaMetal`).
public protocol RenderPipelineBackend: AnyObject {
  var adapterInfo: WebGPUAdapterInfo { get }
  var activeAdapterInfo: WebGPUAdapterInfo? { get }
  var isUsingHardwareGPU: Bool { get }
  var presentsWithTransaction: Bool { get }
  var lastFramePlan: GPUFramePlan { get }
  var lastSubmitTimings: GPUSubmitTimings { get }
  var framebuffer: RGBA8Framebuffer { get }

  var clearColor: SIMD4<Float> { get set }
  var outlineStore: WindfoilOutlineStore? { get set }
  var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)? { get set }
  var effectRegistry: EffectRegistry? { get set }
  var validateSwapchainFrames: Bool { get set }

  var glyphPageCount: Int { get }
  var imageCount: Int { get }

  func setPackedOutlineTexels(_ texels: [UInt32])
  func setPackedOutlineTexels(_ texels: [SIMD4<UInt32>])

  func setPresentsWithTransaction(_ enabled: Bool)
  func setPresentsWithTransaction(_ enabled: Bool, on surface: borrowing GPUSurfaceTarget)

  @discardableResult
  func registerImage(_ image: RGBA8Framebuffer) -> Int
  func replaceImage(at index: Int, _ image: RGBA8Framebuffer)
  func truncateImages(to count: Int)

  @discardableResult
  func registerGlyphPage(_ page: GlyphPage) -> Int
  func replaceGlyphPage(at index: Int, _ page: GlyphPage)
  func truncateGlyphPages(to count: Int)

  func invalidateDamage()

  func createSurfaceTarget(
    descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode,
    transparent: Bool
  ) throws(SerenaGPUError) -> GPUSurfaceTarget

  func submit(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload]
  ) throws(SerenaGPUError)

  func submitWithoutReadback(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload]
  ) throws(SerenaGPUError)

  func present(
    to surface: borrowing GPUSurfaceTarget,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload]
  ) throws(SerenaGPUError) -> SurfaceFrameStatus
}

extension RenderPipelineBackend {
  public func submit(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) {
    try submit(globals: globals, instances: instances, effectPayloads: [])
  }

  public func submitWithoutReadback(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) {
    try submitWithoutReadback(globals: globals, instances: instances, effectPayloads: [])
  }

  public func createSurfaceTarget(
    descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false
  ) throws(SerenaGPUError) -> GPUSurfaceTarget {
    try createSurfaceTarget(
      descriptor: descriptor,
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: transparent
    )
  }

  public func present(
    to surface: borrowing GPUSurfaceTarget,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    try present(to: surface, globals: globals, instances: instances, effectPayloads: [])
  }
}

/// Parameters passed to a registered `RenderBackendRegistry` factory when constructing a backend.
@frozen
public struct RenderBackendRequest: Sendable, Equatable {
  public var width: Int
  public var height: Int
  public var clearColor: SIMD4<Float>
  public var preferNativeGPU: Bool
  public var executionMode: GPUExecutionMode
  public var backendPreference: GPUBackendPreference?

  @inlinable
  public init(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    preferNativeGPU: Bool = true,
    executionMode: GPUExecutionMode? = nil,
    backendPreference: GPUBackendPreference? = nil
  ) {
    self.width = width
    self.height = height
    self.clearColor = clearColor
    self.preferNativeGPU = preferNativeGPU
    self.executionMode = executionMode ?? (preferNativeGPU ? .automatic : .referenceOnly)
    self.backendPreference = backendPreference
  }
}

/// Factory closure constructing a `RenderPipelineBackend` for `RenderBackendRegistry`.
public typealias RenderPipelineBackendFactory =
  @Sendable (RenderBackendRequest) -> any RenderPipelineBackend

/// Thread-safe registry allowing concrete GPU modules (`SerenaGPU`, `SerenaDesktop`) to supply
/// the default `RenderPipelineBackend` implementation to `SerenaRuntime` without inverting target
/// dependencies.
public enum RenderBackendRegistry: Sendable {
  private static let factoryStorage = Mutex<RenderPipelineBackendFactory?>(nil)

  /// Registers the process-wide default backend factory.
  public static func register(_ factory: @escaping RenderPipelineBackendFactory) {
    factoryStorage.withLock { $0 = factory }
  }

  /// Clears any registered backend factory (primarily for unit tests).
  public static func reset() {
    factoryStorage.withLock { $0 = nil }
  }

  /// Returns `true` when a backend factory has been registered.
  public static var hasRegisteredFactory: Bool {
    factoryStorage.withLock { $0 != nil }
  }

  /// Constructs a `RenderPipelineBackend` using the registered factory, or `nil` if none is
  /// registered.
  public static func makeBackend(
    _ request: RenderBackendRequest
  ) -> (any RenderPipelineBackend)? {
    let factory = factoryStorage.withLock { $0 }
    return factory?(request)
  }

  /// Convenience helper constructing a `RenderPipelineBackend` from basic viewport parameters.
  public static func makeBackend(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    preferNativeGPU: Bool = true
  ) -> (any RenderPipelineBackend)? {
    makeBackend(
      RenderBackendRequest(
        width: width,
        height: height,
        clearColor: clearColor,
        preferNativeGPU: preferNativeGPU
      )
    )
  }
}
