public import SerenaRender

/// Native Apple `CAMetalLayer` presentation surface driving non-blocking 120 Hz Metal swapchain
/// frames.
public final class MetalSurface {
  public let context: MetalContext
  public let layerHandle: MetalLayerHandle
  public private(set) var width = 0
  public private(set) var height = 0
  public private(set) var isConfigured = false
  public private(set) var pixelFormat: MetalPixelFormat = .bgra8Unorm
  public private(set) var presentMode: MetalPresentMode = .fifo
  public private(set) var presentsWithTransaction = false
  public var needsFreshPresent = true

  public init(
    context: MetalContext,
    layerHandle: MetalLayerHandle,
    width: Int,
    height: Int,
    presentMode: MetalPresentMode = .fifo
  ) throws(MetalError) {
    guard !layerHandle.isNull else {
      throw .surfaceError("Cannot create MetalSurface from a null CAMetalLayer handle")
    }
    self.context = context
    self.layerHandle = layerHandle
    if width != 0 || height != 0 {
      try configure(width: width, height: height, presentMode: presentMode)
    } else {
      self.presentMode = presentMode
    }
  }

  /// Configures the host `CAMetalLayer` for `BGRA8Unorm` rendering and presentation sync mode.
  public func configure(
    width: Int,
    height: Int,
    presentMode: MetalPresentMode
  ) throws(MetalError) {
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
      pixelFormat: .bgra8Unorm,
      presentMode: presentMode
    )
    self.width = width
    self.height = height
    self.pixelFormat = .bgra8Unorm
    self.presentMode = presentMode
    self.isConfigured = true
    self.needsFreshPresent = true
    if presentsWithTransaction {
      MetalLayerBridge.setPresentsWithTransaction(true, on: layerHandle)
    }
  }

  /// Toggles CoreAnimation transaction-synchronized presentation (`presentsWithTransaction`) for
  /// tear-free interactive macOS live resize.
  public func setPresentsWithTransaction(_ enabled: Bool) {
    guard presentsWithTransaction != enabled else { return }
    presentsWithTransaction = enabled
    MetalLayerBridge.setPresentsWithTransaction(enabled, on: layerHandle)
  }

  /// Acquires the next `CAMetalDrawable`, encodes the entire frame into a single
  /// `MetalCommandBuffer` directly blitting to the drawable, and submits non-blocking presentation.
  public func presentFrame(
    renderer: MetalRenderer,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: MetalLayerPlan = .empty,
    retainedLayerIDs: Set<UInt64> = [],
    keptDraw: MetalKeptDraw = .whole,
    variant: MetalUberVariant = .windfoil,
    pinnedEnabled: Bool = true
  ) throws(MetalError) -> MetalSurfaceStatus {
    guard isConfigured && width > 0 && height > 0 else {
      needsFreshPresent = true
      renderer.invalidateRetainedState()
      renderer.setLastSubmitTimings(MetalSubmitTimings(wasSkipped: true))
      return .needsReconfigure
    }
    guard let drawable = MetalLayerBridge.nextDrawable(from: layerHandle) else {
      needsFreshPresent = true
      renderer.invalidateRetainedState()
      renderer.setLastSubmitTimings(MetalSubmitTimings(wasSkipped: true))
      return .skippedOccluded
    }
    guard drawable.width > 0 && drawable.height > 0 else {
      needsFreshPresent = true
      renderer.invalidateRetainedState()
      renderer.setLastSubmitTimings(MetalSubmitTimings(wasSkipped: true))
      return .needsReconfigure
    }

    let suboptimal = drawable.width != width || drawable.height != height
    let effectiveKeptDraw: MetalKeptDraw = (needsFreshPresent || suboptimal) ? .whole : keptDraw
    do {
      try renderer.renderToDrawable(
        drawable: drawable,
        format: pixelFormat,
        clearColor: clearColor,
        globals: globals,
        instances: instances,
        layerPlan: layerPlan,
        retainedLayerIDs: retainedLayerIDs,
        keptDraw: effectiveKeptDraw,
        variant: variant,
        pinnedEnabled: pinnedEnabled,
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
  internal func renderToDrawable(
    drawable: MetalOwnedDrawable,
    format: MetalPixelFormat,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    layerPlan: MetalLayerPlan,
    retainedLayerIDs: Set<UInt64>,
    keptDraw: MetalKeptDraw,
    variant: MetalUberVariant,
    pinnedEnabled: Bool,
    presentsWithTransaction: Bool = false
  ) throws(MetalError) {
    setLastSubmitTimings(.zero)
    let width = drawable.width
    let height = drawable.height
    guard width > 0 && height > 0 else { return }

    let frameStart = MetalClock.now()
    resetFrameCounters()
    let encodeSRGB = !format.isSRGB && (globals.flags.x <= 0.5)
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
      postMainPass: { cmd, mainTarget throws(MetalError) in
        try encodePresentBlitPass(
          cmd: cmd,
          source: mainTarget,
          drawable: drawable,
          format: format,
          encodeSRGB: encodeSRGB
        )
      },
      commitPass: { cmd, slot throws(MetalError) in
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
      MetalSubmitTimings(
        uploadMs: stageTimings.uploadMs,
        encodeMs: stageTimings.encodeMs,
        submitMs: stageTimings.submitMs,
        readbackMs: 0.0,
        totalGpuMs: MetalClock.elapsedMs(since: frameStart),
        commandBufferCount: activeCommandBufferCount,
        drawCallCount: activeDrawCallCount,
        layerPassCount: activeLayerPassCount,
        instanceCount: instances.count,
        wasSkipped: false
      )
    )
  }
}
