public import SerenaGPU
import SerenaMotion
import SerenaRender

extension RenderPipeline {
  /// Whether a live OS swapchain surface is currently attached to this pipeline.
  public var hasAttachedSurface: Bool { surfaceTarget != nil }

  /// Whether the underlying `SerenaGPUBackend` is executing on a real `wgpu-native` GPU device.
  public var isUsingHardwareGPU: Bool { backend.isUsingHardwareGPU }

  /// Active hardware WebGPU adapter metadata, or `nil` when running on `SerenaRef` fallback.
  public var activeAdapterInfo: WebGPUAdapterInfo? { backend.activeAdapterInfo }

  /// Whether `MotionScene`, any active `ScrollPhysics`, or GPU spring tracks still require
  /// continuous frame pacing, allowing live window loops to park idle once animations settle.
  public var hasActiveAnimations: Bool {
    if gpuSpringsActive || motionScene.store.activeTrackCount > 0 || motionScene.exitingCount > 0
      || !scrollAnimations.isEmpty || hasActiveScrollBars
    {
      return true
    }
    for (nodeID, gesture) in scrollGestures where gesture.isActive {
      if gesture.hasNativePhases {
        continue
      }
      if !gesture.hasExplicitPhase {
        return true
      }
      if scrollStates[nodeID]?.isCurrentlyDragging == true {
        return true
      }
    }
    return scrollStates.values.contains { $0.isAnimating }
  }

  /// Creates and configures a live `GPUSurfaceTarget` bound to a native OS window/layer handle.
  ///
  /// Rejects overlapping attachments, out-of-range dimensions, or null native handles cleanly
  /// without mutating existing pipeline state.
  public func attachSurface(
    _ descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo
  ) throws(SerenaGPUError) {
    guard surfaceTarget == nil else {
      throw .surfaceError(
        "Cannot attach surface while another surface is attached; call detachSurface() first"
      )
    }
    let maxDim = backend.adapterInfo.maxTextureDimension2D
    guard width >= 1 && height >= 1 && width <= maxDim && height <= maxDim else {
      throw .surfaceError(
        "Surface dimensions out of bounds: \(width)x\(height) (valid 1...\(maxDim))"
      )
    }
    let target = try backend.createSurfaceTarget(
      descriptor: descriptor,
      width: width,
      height: height,
      presentMode: presentMode
    )
    surfaceTarget = consume target
    backend.invalidateDamage()
  }

  /// Updates configured swapchain dimensions on the attached `GPUSurfaceTarget` and marks the
  /// pipeline needing a fresh presentation on the next frame.
  public func resizeSurface(width: Int, height: Int) throws(SerenaGPUError) {
    guard var surface = surfaceTarget.take() else {
      throw .surfaceError("Cannot resize surface: no GPUSurfaceTarget is attached")
    }
    do {
      try surface.resize(width: width, height: height)
      surfaceTarget = consume surface
      backend.invalidateDamage()
    } catch {
      surfaceTarget = consume surface
      throw error
    }
  }

  /// Detaches and releases the attached `GPUSurfaceTarget` synchronously on `@RenderActor` before
  /// the host destroys its OS window or Metal view. Idempotent when no surface is attached.
  public func detachSurface() {
    guard surfaceTarget != nil else { return }
    surfaceTarget = nil
    backend.invalidateDamage()
  }

  /// Advances `MotionScene` and `ScrollPhysics`, encodes `UniqueArray<GPUInstance>`, presents
  /// directly to the attached swapchain surface with zero CPU readback stall, and records a
  /// `FrameProfileSample` into `profilerRing`.
  ///
  /// When no surface is attached, delegates cleanly to `renderFrame(at:recordTrace:)` and returns
  /// `(stats, .presented)`.
  public func renderAndPresentFrame(
    at timestamp: Double,
    recordTrace: Bool = false
  ) throws(SerenaGPUError) -> (stats: FrameStats, status: SurfaceFrameStatus) {
    guard var surface = surfaceTarget.take() else {
      let stats = try renderFrame(at: timestamp, recordTrace: recordTrace)
      return (stats, .presented)
    }

    let prepared = prepareRenderFrame(at: timestamp, recordTrace: recordTrace)
    do {
      var status = try Self.presentInstances(
        surface: &surface,
        backend: &backend,
        globals: prepared.globals,
        instances: instanceBuffer
      )
      if status == .needsReconfigure {
        status = try retryPresentAfterReconfigure(
          surface: &surface,
          globals: prepared.globals
        )
      }
      surfaceTarget = consume surface
      let stats = finishRenderFrame(prepared, recordTrace: recordTrace)
      return (stats, status)
    } catch {
      surfaceTarget = consume surface
      throw error
    }
  }

  private func retryPresentAfterReconfigure(
    surface: inout GPUSurfaceTarget,
    globals: GlobalsUniform
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    let width = surface.width
    let height = surface.height
    let maxDim = backend.adapterInfo.maxTextureDimension2D
    guard width >= 1 && height >= 1 && width <= maxDim && height <= maxDim else {
      return .needsReconfigure
    }
    do {
      try surface.resize(width: width, height: height)
    } catch {
      return .needsReconfigure
    }
    backend.invalidateDamage()
    return try Self.presentInstances(
      surface: &surface,
      backend: &backend,
      globals: globals,
      instances: instanceBuffer
    )
  }

  private static func presentInstances(
    surface: inout GPUSurfaceTarget,
    backend: inout SerenaGPUBackend,
    globals: GlobalsUniform,
    instances: borrowing UniqueArray<GPUInstance>
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    try surface.renderAndPresent(using: &backend, globals: globals, instances: instances.span)
  }
}

extension AppSession {
  /// Whether a live OS swapchain surface is currently attached to `pipeline`.
  public var hasAttachedSurface: Bool {
    get async {
      await pipeline.hasAttachedSurface
    }
  }

  /// Whether `pipeline` is executing on a real `wgpu-native` hardware GPU device.
  public var isUsingHardwareGPU: Bool {
    get async {
      await pipeline.isUsingHardwareGPU
    }
  }

  /// Active hardware WebGPU adapter metadata, or `nil` when running on `SerenaRef` fallback.
  public var activeAdapterInfo: WebGPUAdapterInfo? {
    get async {
      await pipeline.activeAdapterInfo
    }
  }

  /// Whether `pipeline` has active motion or scroll animations requiring continuous frame pacing.
  public var hasActiveAnimations: Bool {
    get async {
      await pipeline.hasActiveAnimations
    }
  }

  /// Creates and configures a live `GPUSurfaceTarget` on `@RenderActor`.
  public func attachSurface(
    _ descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo
  ) async throws(SerenaGPUError) {
    try await pipeline.attachSurface(
      descriptor,
      width: width,
      height: height,
      presentMode: presentMode
    )
  }

  /// Reconfigures the attached swapchain surface dimensions on `@RenderActor`.
  public func resizeSurface(width: Int, height: Int) async throws(SerenaGPUError) {
    try await pipeline.resizeSurface(width: width, height: height)
  }

  /// Detaches and releases the live swapchain surface on `@RenderActor`.
  public func detachSurface() async {
    await pipeline.detachSurface()
  }

  /// Advances animations and presents one frame on `@RenderActor`.
  public func renderAndPresentFrame(
    at timestamp: Double,
    recordTrace: Bool = false
  ) async throws(SerenaGPUError) -> (stats: FrameStats, status: SurfaceFrameStatus) {
    try await pipeline.renderAndPresentFrame(at: timestamp, recordTrace: recordTrace)
  }
}
