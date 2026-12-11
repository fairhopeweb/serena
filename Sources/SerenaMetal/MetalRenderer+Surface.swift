public import SerenaCore
public import SerenaRender

/// Native Apple `CAMetalLayer` presentation surface driving non-blocking 120 Hz Metal swapchain
/// frames.
public final class MetalSurface: GPUSurfaceHandle {
  public let context: MetalContext
  public let layerHandle: NativeSurfaceHandle
  public private(set) var width = 0
  public private(set) var height = 0
  public private(set) var isConfigured = false
  public private(set) var pixelFormat: MetalPixelFormat = .bgra8Unorm
  public private(set) var presentMode: SurfacePresentMode = .fifo
  public private(set) var transparent = false
  public private(set) var colorSpace: SurfaceColorSpace = .srgb
  public private(set) var enableEDR = false
  public private(set) var edrMetadata: EDRMetadataMode = .none
  public private(set) var presentsWithTransaction = false
  public var needsFreshPresent = true

  /// Current display Extended Dynamic Range headroom (`>= 1.0`), updated by the windowing host.
  public var edrHeadroom: Float = 1.0 {
    didSet {
      if !edrHeadroom.isFinite || edrHeadroom < 1.0 {
        edrHeadroom = 1.0
      }
    }
  }

  /// Effective color space applied to the host `CAMetalLayer` (non-extended color spaces are
  /// promoted to `.extendedLinearSRGB` whenever `enableEDR` is active so the layer matches the
  /// linear extended blit output).
  public var effectiveColorSpace: SurfaceColorSpace {
    (enableEDR && !colorSpace.isExtendedLinear) ? .extendedLinearSRGB : colorSpace
  }

  /// Reads the underlying `CAMetalLayer.colorspace` classification when running on Apple Metal.
  internal var layerColorSpace: SurfaceColorSpace? {
    MetalLayerBridge.layerColorSpace(layerHandle)
  }

  /// Reads the underlying `CAMetalLayer.isOpaque` property when running on Apple Metal.
  public var isLayerOpaque: Bool? {
    MetalLayerBridge.isLayerOpaque(layerHandle)
  }

  public init(
    context: MetalContext,
    layerHandle: NativeSurfaceHandle,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false,
    colorSpace: SurfaceColorSpace = .srgb,
    enableEDR: Bool = false,
    edrMetadata: EDRMetadataMode = .none
  ) throws(SerenaGPUError) {
    guard !layerHandle.isNull else {
      throw .surfaceError("Cannot create MetalSurface from a null CAMetalLayer handle")
    }
    self.context = context
    self.layerHandle = layerHandle
    self.transparent = transparent
    self.colorSpace = colorSpace
    self.enableEDR = enableEDR
    self.edrMetadata = edrMetadata
    if width != 0 || height != 0 {
      try configure(
        width: width,
        height: height,
        presentMode: presentMode,
        transparent: transparent,
        colorSpace: colorSpace,
        enableEDR: enableEDR,
        edrMetadata: edrMetadata
      )
    } else {
      self.presentMode = presentMode
    }
  }

  /// Applies a complete `MetalSurfaceConfiguration` to the host `CAMetalLayer`.
  public func configure(_ configuration: MetalSurfaceConfiguration) throws(SerenaGPUError) {
    try configure(
      width: configuration.width,
      height: configuration.height,
      pixelFormat: configuration.pixelFormat,
      presentMode: configuration.presentMode,
      transparent: configuration.transparent,
      colorSpace: configuration.colorSpace,
      enableEDR: configuration.enableEDR,
      edrMetadata: configuration.edrMetadata
    )
  }

  /// Configures the host `CAMetalLayer` for pixel format, color space, EDR headroom/metadata,
  /// alpha compositing, and presentation sync mode.
  public func configure(
    width: Int,
    height: Int,
    pixelFormat: MetalPixelFormat = .bgra8Unorm,
    presentMode: SurfacePresentMode,
    transparent: Bool? = nil,
    colorSpace: SurfaceColorSpace? = nil,
    enableEDR: Bool? = nil,
    edrMetadata: EDRMetadataMode? = nil
  ) throws(SerenaGPUError) {
    let resolvedTransparent = transparent ?? self.transparent
    let resolvedColorSpace = colorSpace ?? self.colorSpace
    let resolvedEnableEDR = enableEDR ?? self.enableEDR
    let resolvedMetadata = edrMetadata ?? self.edrMetadata
    let resolvedEffectiveColorSpace: SurfaceColorSpace =
      (resolvedEnableEDR && !resolvedColorSpace.isExtendedLinear)
      ? .extendedLinearSRGB
      : resolvedColorSpace
    let effectiveFormat: MetalPixelFormat =
      (resolvedEnableEDR || resolvedEffectiveColorSpace.isExtendedLinear)
      ? .rgba16Float
      : pixelFormat
    let maxDim = context.adapterInfo.maxTextureDimension2D
    guard width >= 1 && height >= 1 && width <= maxDim && height <= maxDim else {
      throw .surfaceError(
        "Surface dimensions out of bounds: \(width)x\(height) (valid 1...\(maxDim))"
      )
    }
    try MetalLayerBridge.configure(
      context: context,
      layer: layerHandle,
      width: width,
      height: height,
      pixelFormat: effectiveFormat,
      presentMode: presentMode,
      transparent: resolvedTransparent,
      colorSpace: resolvedEffectiveColorSpace,
      enableEDR: resolvedEnableEDR,
      edrMetadata: resolvedMetadata
    )
    self.width = width
    self.height = height
    self.pixelFormat = effectiveFormat
    self.presentMode = presentMode
    self.transparent = resolvedTransparent
    self.colorSpace = resolvedColorSpace
    self.enableEDR = resolvedEnableEDR
    self.edrMetadata = resolvedMetadata
    self.isConfigured = true
    self.needsFreshPresent = true
    if presentsWithTransaction {
      MetalLayerBridge.setPresentsWithTransaction(true, on: layerHandle)
    }
  }

  /// Updates `CAMetalLayer.isOpaque` live inside a disabled-action `CATransaction`.
  public func setTransparent(_ enabled: Bool) {
    guard transparent != enabled else { return }
    transparent = enabled
    needsFreshPresent = true
    if isConfigured {
      MetalLayerBridge.setTransparent(enabled, on: layerHandle)
    }
  }

  /// Toggles CoreAnimation transaction-synchronized presentation (`presentsWithTransaction`) for
  /// tear-free interactive macOS live resize.
  public func setPresentsWithTransaction(_ enabled: Bool) {
    guard presentsWithTransaction != enabled else { return }
    presentsWithTransaction = enabled
    MetalLayerBridge.setPresentsWithTransaction(enabled, on: layerHandle)
  }

  /// Sanitizes `clearColor` for transparent premultiplied swapchains, guaranteeing alpha `0.0`
  /// clears to exact `(0, 0, 0, 0)` and RGB channels never exceed premultiplied alpha.
  internal static func effectiveClearColor(
    _ clearColor: SIMD4<Float>,
    transparent: Bool
  ) -> SIMD4<Float> {
    let sanitized = MetalRenderer.sanitizeColor(clearColor)
    guard transparent else { return sanitized }
    let alpha = min(max(sanitized.w, 0.0), 1.0)
    if alpha <= 0.0 {
      return .zero
    }
    return SIMD4(
      min(max(sanitized.x, 0.0), alpha),
      min(max(sanitized.y, 0.0), alpha),
      min(max(sanitized.z, 0.0), alpha),
      alpha
    )
  }

  package func configure(
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode,
    transparent: Bool
  ) throws(SerenaGPUError) {
    try configure(
      width: width,
      height: height,
      pixelFormat: pixelFormat,
      presentMode: presentMode,
      transparent: transparent
    )
  }

  /// Acquires the next `CAMetalDrawable`, encodes the entire frame into a single
  /// `MetalCommandBuffer` directly blitting to the drawable, and submits non-blocking presentation.
  package func presentFrame(
    renderer: MetalRenderer,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan = .empty,
    retainedLayerIDs: Set<UInt64> = [],
    keptDraw: KeptDraw = .whole(reason: .firstFrame),
    variant: ActiveUberVariant = .windfoil,
    pinnedEnabled: Bool = true,
    effectPayloads: [GPUEffectPayload] = []
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    guard isConfigured && width > 0 && height > 0 else {
      needsFreshPresent = true
      renderer.invalidateRetainedState()
      renderer.setLastSubmitTimings(GPUSubmitTimings(wasSkipped: true))
      return .needsReconfigure
    }
    guard let drawable = MetalLayerBridge.nextDrawable(from: layerHandle) else {
      needsFreshPresent = true
      renderer.invalidateRetainedState()
      renderer.setLastSubmitTimings(GPUSubmitTimings(wasSkipped: true))
      return .skippedOccluded
    }
    guard drawable.width > 0 && drawable.height > 0 else {
      needsFreshPresent = true
      renderer.invalidateRetainedState()
      renderer.setLastSubmitTimings(GPUSubmitTimings(wasSkipped: true))
      return .needsReconfigure
    }

    let suboptimal = drawable.width != width || drawable.height != height
    let effectiveKeptDraw: KeptDraw =
      (needsFreshPresent || suboptimal) ? .whole(reason: .invalidated) : keptDraw
    let effectiveClear = Self.effectiveClearColor(clearColor, transparent: transparent)
    let linearExtended = effectiveColorSpace.isExtendedLinear
    do {
      try renderer.renderToDrawable(
        drawable: drawable,
        format: pixelFormat,
        linearExtended: linearExtended,
        clearColor: effectiveClear,
        globals: globals,
        instances: instances,
        layerPlan: layerPlan,
        retainedLayerIDs: retainedLayerIDs,
        keptDraw: effectiveKeptDraw,
        variant: variant,
        pinnedEnabled: pinnedEnabled,
        effectPayloads: effectPayloads,
        presentsWithTransaction: presentsWithTransaction
      )
      needsFreshPresent = suboptimal
      return suboptimal ? .suboptimalPresented : .presented
    } catch {
      needsFreshPresent = true
      renderer.invalidateRetainedState()
      renderer.setLastSubmitTimings(.zero)
      throw error
    }
  }
}

extension MetalRenderer {
  /// Renders one offscreen frame through `presentBlit(format: .rgba16Float)` and returns the
  /// linear RGBA Float32 samples (preserving EDR luminance values `> 1.0`).
  package func renderOffscreenRGBA16Float(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan = .empty,
    retainedLayerIDs: Set<UInt64> = [],
    keptDraw: KeptDraw = .whole(reason: .firstFrame),
    variant: ActiveUberVariant = .windfoil,
    pinnedEnabled: Bool = true,
    effectPayloads: [GPUEffectPayload] = [],
    linearExtended: Bool = true
  ) throws(SerenaGPUError) -> [SIMD4<Float>] {
    setLastSubmitTimings(.zero)
    let maxDim = context.adapterInfo.maxTextureDimension2D
    guard width > 0 && height > 0 && width <= maxDim && height <= maxDim else {
      throw .invalidViewport(width: Float(width), height: Float(height))
    }
    let frameStart = GPUClock.now()
    resetFrameCounters()
    let target = try MetalOwnedTexture(
      context: context,
      width: width,
      height: height,
      format: .rgba16Float,
      usage: [.renderTarget, .shaderRead],
      shared: true
    )
    let encodeSRGB = !linearExtended && (globals.flags.x <= 0.5)
    let stageTimings = try encodeFrameToMainTarget(
      width: width,
      height: height,
      clearColor: Self.sanitizeColor(clearColor),
      globals: globals,
      instances: instances,
      layerPlan: layerPlan,
      retainedLayerIDs: retainedLayerIDs,
      keptDraw: keptDraw,
      variant: variant,
      pinnedEnabled: pinnedEnabled,
      effectPayloads: effectPayloads,
      postMainPass: { cmd, mainTarget throws(SerenaGPUError) in
        try encodePresentBlitPass(
          cmd: cmd,
          source: mainTarget,
          destination: target,
          width: width,
          height: height,
          encodeSRGB: encodeSRGB,
          linearExtended: linearExtended
        )
      },
      commitPass: { cmd, slot throws(SerenaGPUError) in
        try cmd.commitAndWait()
        resources.clearSlotInFlight(slot)
      }
    )
    let readbackStart = GPUClock.now()
    let pixels = try target.readbackRGBA16Float()
    let frameEnd = GPUClock.now()
    setLastSubmitTimings(
      GPUSubmitTimings(
        uploadMs: stageTimings.uploadMs,
        encodeMs: stageTimings.encodeMs,
        submitMs: stageTimings.submitMs,
        readbackMs: GPUClock.elapsedMs(since: readbackStart, to: frameEnd),
        totalGpuMs: GPUClock.elapsedMs(since: frameStart, to: frameEnd),
        commandBufferCount: activeCommandBufferCount,
        drawCallCount: activeDrawCallCount,
        layerPassCount: activeLayerPassCount,
        instanceCount: instances.count,
        wasSkipped: false
      )
    )
    return pixels
  }

  internal func renderToDrawable(
    drawable: MetalOwnedDrawable,
    format: MetalPixelFormat,
    linearExtended: Bool = false,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: LayerFramePlan,
    retainedLayerIDs: Set<UInt64>,
    keptDraw: KeptDraw,
    variant: ActiveUberVariant,
    pinnedEnabled: Bool,
    effectPayloads: [GPUEffectPayload] = [],
    presentsWithTransaction: Bool = false
  ) throws(SerenaGPUError) {
    setLastSubmitTimings(.zero)
    let width = drawable.width
    let height = drawable.height
    guard width > 0 && height > 0 else { return }

    let frameStart = GPUClock.now()
    resetFrameCounters()
    let encodeSRGB = !linearExtended && !format.isSRGB && (globals.flags.x <= 0.5)
    let stageTimings = try encodeFrameToMainTarget(
      width: width,
      height: height,
      clearColor: Self.sanitizeColor(clearColor),
      globals: globals,
      instances: instances,
      layerPlan: layerPlan,
      retainedLayerIDs: retainedLayerIDs,
      keptDraw: keptDraw,
      variant: variant,
      pinnedEnabled: pinnedEnabled,
      effectPayloads: effectPayloads,
      postMainPass: { cmd, mainTarget throws(SerenaGPUError) in
        try encodePresentBlitPass(
          cmd: cmd,
          source: mainTarget,
          drawable: drawable,
          format: format,
          encodeSRGB: encodeSRGB,
          linearExtended: linearExtended
        )
      },
      commitPass: { cmd, slot throws(SerenaGPUError) in
        try cmd.presentAndCommit(
          drawable: drawable,
          presentsWithTransaction: presentsWithTransaction
        )
        if validateSwapchainFrames {
          try cmd.waitUntilCompleted()
          resources.clearSlotInFlight(slot)
        } else {
          resources.markSlotInFlight(slot, commandBuffer: cmd)
        }
      }
    )
    setLastSubmitTimings(
      GPUSubmitTimings(
        uploadMs: stageTimings.uploadMs,
        encodeMs: stageTimings.encodeMs,
        submitMs: stageTimings.submitMs,
        readbackMs: 0.0,
        totalGpuMs: GPUClock.elapsedMs(since: frameStart),
        commandBufferCount: activeCommandBufferCount,
        drawCallCount: activeDrawCallCount,
        layerPassCount: activeLayerPassCount,
        instanceCount: instances.count,
        wasSkipped: false
      )
    )
  }
}
