public import SerenaCore

/// Pure-Swift `RenderPipelineBackend` fallback used when no concrete GPU or software rasterizer
/// module has registered a factory in `RenderBackendRegistry`.
///
/// Allows `SerenaRuntime` and `SerenaUI` to build and execute headless layout, motion, hit-testing,
/// and accessibility workloads without linking `SerenaGPU` or `SerenaRef`.
public final class NullRenderPipelineBackend: RenderPipelineBackend {
  public let adapterInfo = WebGPUAdapterInfo(
    backendKind: .softwareReference,
    name: "Serena Null Pipeline Backend",
    libraryPath: nil,
    supportsDualSourceBlending: false,
    supportsUnifiedMemoryDirectWrite: false,
    maxTextureDimension2D: 8_192,
    supportsTimestampQueries: false
  )
  public var activeAdapterInfo: WebGPUAdapterInfo? { nil }
  public var isUsingHardwareGPU: Bool { false }
  public private(set) var presentsWithTransaction: Bool = false
  public private(set) var lastFramePlan: GPUFramePlan = .empty
  public private(set) var lastSubmitTimings: GPUSubmitTimings = .zero
  public private(set) var framebuffer: RGBA8Framebuffer

  public var clearColor: SIMD4<Float>
  public var outlineStore: WindfoilOutlineStore?
  public var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)?
  public var effectRegistry: EffectRegistry?
  public var validateSwapchainFrames: Bool = false

  private var registeredImageCount: Int = 0
  private var registeredGlyphPageCount: Int = 0
  private var submittedFrameIndex: UInt64 = 0

  public var glyphPageCount: Int { registeredGlyphPageCount }
  public var imageCount: Int { registeredImageCount }

  public init(
    width: Int = 800,
    height: Int = 600,
    clearColor: SIMD4<Float> = .zero
  ) {
    let safeW = min(max(width, 0), 8_192)
    let safeH = min(max(height, 0), 8_192)
    self.clearColor = clearColor
    self.framebuffer = RGBA8Framebuffer(
      width: safeW,
      height: safeH,
      clear: RGBA8Framebuffer.encodeSRGB(clearColor)
    )
  }

  public func setPackedOutlineTexels(_: [UInt32]) {}
  public func setPackedOutlineTexels(_: [SIMD4<UInt32>]) {}

  public func setPresentsWithTransaction(_ enabled: Bool) {
    presentsWithTransaction = enabled
  }

  public func setPresentsWithTransaction(_ enabled: Bool, on _: borrowing GPUSurfaceTarget) {
    presentsWithTransaction = enabled
  }

  @discardableResult
  public func registerImage(_: RGBA8Framebuffer) -> Int {
    let index = registeredImageCount
    registeredImageCount += 1
    return index
  }

  public func replaceImage(at index: Int, _: RGBA8Framebuffer) {
    guard index >= 0 && index < Int.max else { return }
    if index >= registeredImageCount {
      registeredImageCount = index + 1
    }
  }

  public func truncateImages(to count: Int) {
    registeredImageCount = min(max(count, 0), registeredImageCount)
  }

  @discardableResult
  public func registerGlyphPage(_: GlyphPage) -> Int {
    let index = registeredGlyphPageCount
    registeredGlyphPageCount += 1
    return index
  }

  public func replaceGlyphPage(at index: Int, _: GlyphPage) {
    guard index >= 0 && index < Int.max else { return }
    if index >= registeredGlyphPageCount {
      registeredGlyphPageCount = index + 1
    }
  }

  public func truncateGlyphPages(to count: Int) {
    registeredGlyphPageCount = min(max(count, 0), registeredGlyphPageCount)
  }

  public func invalidateDamage() {}

  public func createSurfaceTarget(
    descriptor _: NativeSurfaceDescriptor,
    width _: Int,
    height _: Int,
    presentMode _: SurfacePresentMode,
    transparent _: Bool
  ) throws(SerenaGPUError) -> GPUSurfaceTarget {
    throw .surfaceError("NullRenderPipelineBackend does not support native surfaces")
  }

  public func submit(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads _: [GPUEffectPayload]
  ) throws(SerenaGPUError) {
    let (w, h) = try validateViewport(globals)
    if framebuffer.width != w || framebuffer.height != h {
      framebuffer = RGBA8Framebuffer(
        width: w,
        height: h,
        clear: RGBA8Framebuffer.encodeSRGB(clearColor)
      )
    } else {
      framebuffer.clear(linear: clearColor, srgbEncode: true)
    }
    recordFrame(instanceCount: instances.count)
  }

  public func submitWithoutReadback(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads _: [GPUEffectPayload]
  ) throws(SerenaGPUError) {
    _ = try validateViewport(globals)
    recordFrame(instanceCount: instances.count)
  }

  public func present(
    to _: borrowing GPUSurfaceTarget,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads _: [GPUEffectPayload]
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    _ = try validateViewport(globals)
    recordFrame(instanceCount: instances.count)
    return .presented
  }

  private func validateViewport(
    _ globals: GlobalsUniform
  ) throws(SerenaGPUError) -> (width: Int, height: Int) {
    let fw = globals.viewport.x
    let fh = globals.viewport.y
    guard fw.isFinite && fh.isFinite && fw >= 0.0 && fh >= 0.0 else {
      throw .invalidViewport(width: fw, height: fh)
    }
    let clampedW = min(fw, 8_192.0)
    let clampedH = min(fh, 8_192.0)
    return (Int(clampedW.rounded()), Int(clampedH.rounded()))
  }

  private func recordFrame(instanceCount: Int) {
    submittedFrameIndex &+= 1
    lastFramePlan = GPUFramePlan(
      frameIndex: submittedFrameIndex,
      backendKind: .softwareReference,
      activeShaderVariant: .classic,
      layerPlan: .empty,
      keptDraw: .whole(reason: submittedFrameIndex == 1 ? .firstFrame : .invalidated),
      stagedBytes: 0,
      skippedRedraw: false
    )
    lastSubmitTimings = GPUSubmitTimings(
      commandBufferCount: 0,
      drawCallCount: 0,
      layerPassCount: 0,
      instanceCount: instanceCount,
      wasSkipped: false
    )
  }
}
