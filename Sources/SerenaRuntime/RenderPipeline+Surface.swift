package import SerenaCore
import SerenaLayout
package import SerenaMotion
package import SerenaRender
private import SerenaText

extension RenderPipeline {
  /// Joins this window's backend to the logical allocation gauges.
  package var gpuResourceOwnerID: UInt64? { backend.gpuResourceOwnerID }

  /// Relinquishes transient layer resources at idle and all window targets when hidden.
  package func trimGPUResources(hidden: Bool) {
    backend.trimGPUResources(hidden: hidden)
  }

  /// Whether a live OS swapchain surface is currently attached to this pipeline.
  package var hasAttachedSurface: Bool { surfaceTarget != nil }

  /// Whether the underlying `RenderPipelineBackend` is executing on a hardware GPU device.
  package var isUsingHardwareGPU: Bool { backend.isUsingHardwareGPU }

  /// Whether CoreAnimation transaction-synchronized presentation is active for live resize.
  package var presentsWithTransaction: Bool { backend.presentsWithTransaction }

  /// Toggles CoreAnimation transaction-synchronized presentation (`presentsWithTransaction`) on
  /// the attached Metal swapchain surface for tear-free macOS interactive live resize.
  package func setPresentsWithTransaction(_ enabled: Bool) {
    if let surface = surfaceTarget.take() {
      backend.setPresentsWithTransaction(enabled, on: surface)
      surfaceTarget = consume surface
    } else {
      backend.setPresentsWithTransaction(enabled)
    }
  }

  /// Active hardware GPU adapter metadata, or `nil` when running on the software fallback.
  package var activeAdapterInfo: WebGPUAdapterInfo? { backend.activeAdapterInfo }

  /// Whether `MotionScene`, `ScrollCoordinator`, or animated effects require continuous pacing.
  package var hasActiveAnimations: Bool {
    motionScene.store.activeTrackCount > 0 || motionScene.exitingCount > 0
      || motionScene.hasActiveLoops || encoder.hasAnimatedEffects || scroll.hasActiveAnimations
  }

  /// Registers a thread-safe wake callback invoked whenever any `Live<T>` binding attached to a
  /// mounted node publishes a changed value. Passing `nil` unregisters all observers immediately.
  package func setLiveWakeHandler(_ handler: (@Sendable () -> Void)?) {
    sceneTree.setLiveWakeHandler(handler)
  }

  /// Creates and configures a live `GPUSurfaceTarget` bound to a native OS window/layer handle.
  package func attachSurface(
    _ descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false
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
      descriptor: descriptor, width: width, height: height,
      presentMode: presentMode, transparent: transparent
    )
    if backend.presentsWithTransaction {
      backend.setPresentsWithTransaction(true, on: target)
    }
    surfaceTarget = consume target
    backend.invalidateDamage()
  }

  /// Updates configured swapchain dimensions on the attached `GPUSurfaceTarget`.
  package func resizeSurface(width: Int, height: Int) throws(SerenaGPUError) {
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

  /// Permanent close also retires the renderer if tooling retains this pipeline after teardown.
  package func closeWindowResources() {
    detachSurface()
    backend.closeGPUResources()
  }

  /// Detaches and releases the attached `GPUSurfaceTarget` synchronously on `@RenderActor`.
  package func detachSurface() {
    guard surfaceTarget != nil else { return }
    trimGPUResources(hidden: true)
    surfaceTarget = nil
    backend.invalidateDamage()
  }

  /// Advances `MotionScene` and `ScrollCoordinator`, encodes `UniqueArray<GPUInstance>`, presents
  /// directly to the attached swapchain surface with zero CPU readback stall, and records a
  /// `FrameProfileSample` into `profilerRing`.
  package func renderAndPresentFrame(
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
        surface: &surface, backend: backend, globals: prepared.globals,
        instances: encoder.instanceBuffer, effectPayloads: encoder.effectPayloads
      )
      if status == .needsReconfigure {
        status = try retryPresentAfterReconfigure(surface: &surface, globals: prepared.globals)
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
      surface: &surface, backend: backend, globals: globals,
      instances: encoder.instanceBuffer, effectPayloads: encoder.effectPayloads
    )
  }

  private static func presentInstances(
    surface: inout GPUSurfaceTarget,
    backend: any RenderPipelineBackend,
    globals: GlobalsUniform,
    instances: borrowing UniqueArray<GPUInstance>,
    effectPayloads: [GPUEffectPayload]
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    try surface.renderAndPresent(
      using: backend, globals: globals, instances: instances.span, effectPayloads: effectPayloads
    )
  }
}

extension AppSession {
  /// Whether a live OS swapchain surface is currently attached to `pipeline`.
  package var hasAttachedSurface: Bool {
    get async { await pipeline.hasAttachedSurface }
  }

  /// Whether `pipeline` is executing on a real hardware GPU device.
  package var isUsingHardwareGPU: Bool {
    get async { await pipeline.isUsingHardwareGPU }
  }

  /// Active hardware GPU adapter metadata, or `nil` when running on the software fallback.
  package var activeAdapterInfo: WebGPUAdapterInfo? {
    get async { await pipeline.activeAdapterInfo }
  }

  /// Whether `pipeline` has active motion or scroll animations requiring continuous frame pacing.
  package var hasActiveAnimations: Bool {
    get async { await pipeline.hasActiveAnimations }
  }

  /// Drains completed `MotionCompletionEvent`s emitted by `@RenderActor`.
  package func drainMotionCompletions() async -> [MotionCompletionEvent] {
    await pipeline.drainMotionCompletions()
  }

  /// Creates and configures a live `GPUSurfaceTarget` on `@RenderActor`.
  package func attachSurface(
    _ descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false
  ) async throws(SerenaGPUError) {
    try await pipeline.attachSurface(
      descriptor, width: width, height: height, presentMode: presentMode, transparent: transparent
    )
  }

  /// Reconfigures the attached swapchain surface dimensions on `@RenderActor`.
  package func resizeSurface(width: Int, height: Int) async throws(SerenaGPUError) {
    try await pipeline.resizeSurface(width: width, height: height)
  }

  /// Detaches and releases the live swapchain surface on `@RenderActor`.
  package func detachSurface() async {
    await pipeline.detachSurface()
  }

  /// Advances animations and presents one frame on `@RenderActor`.
  package func renderAndPresentFrame(
    at timestamp: Double,
    recordTrace: Bool = false
  ) async throws(SerenaGPUError) -> (stats: FrameStats, status: SurfaceFrameStatus) {
    try await pipeline.renderAndPresentFrame(at: timestamp, recordTrace: recordTrace)
  }

  /// Registers or clears the render-side `Live<T>` wake callback on `@RenderActor`.
  package func setLiveWakeHandler(_ handler: (@Sendable () -> Void)?) async {
    await pipeline.setLiveWakeHandler(handler)
  }

  /// Whether CoreAnimation transaction-synchronized presentation is currently enabled.
  package var presentsWithTransaction: Bool {
    get async { await pipeline.presentsWithTransaction }
  }

  /// Toggles transaction-synchronized presentation on `@RenderActor` for tear-free live resize.
  package func setPresentsWithTransaction(_ enabled: Bool) async {
    await pipeline.setPresentsWithTransaction(enabled)
  }

  /// Returns live `ScrollGeometry` for `nodeID` sampled on `@RenderActor`.
  package func scrollGeometry(for nodeID: NodeID) async -> ScrollGeometry? {
    await pipeline.scrollGeometry(for: nodeID)
  }

  /// Programmatically updates `nodeID`'s scroll offset on `@RenderActor`.
  package func setScrollOffset(
    for nodeID: NodeID,
    offset: SIMD2<Float>,
    animated: Bool = false
  ) async {
    await pipeline.setScrollOffset(for: nodeID, offset: offset, animated: animated)
  }

  /// Snaps `nodeID`'s scroll offset toward `targetOffset` on `@RenderActor`.
  package func applyScrollSnap(for nodeID: NodeID, targetOffset: SIMD2<Float>) async {
    await pipeline.applyScrollSnap(for: nodeID, targetOffset: targetOffset)
  }

  /// Returns live `ScrollGeometry` snapshots for all mounted scroll containers on `@RenderActor`.
  package func allScrollGeometries() async -> [NodeID: ScrollGeometry] {
    await pipeline.allScrollGeometries()
  }

  internal func makeScrollSpec(for node: NodeDescriptor, rect: LayoutRect) -> ScrollSpec? {
    guard node.scrollEnabled else { return nil }
    let viewW = Double(Self.finiteNonNegative(rect.width))
    let viewH = Double(Self.finiteNonNegative(rect.height))
    if let override = node.scrollContentSizeOverride {
      let contentW = max(override.x.isFinite ? max(override.x, 0.0) : 0.0, viewW)
      let contentH = max(override.y.isFinite ? max(override.y, 0.0) : 0.0, viewH)
      return ScrollSpec(
        contentSize: SIMD2(contentW, contentH), viewportSize: SIMD2(viewW, viewH),
        axisLock: node.scrollAxisLock, virtualScrollBaseOffset: node.virtualScrollBaseOffset,
        isVirtualScroll: true, scrollShowsIndicators: node.scrollShowsIndicators
      )
    }
    var editingHead: LayoutRect?
    var maxRight = viewW
    var maxBottom = viewH
    let padTrailing = Double(
      Self.finiteNonNegative(node.style.padding.trailing)
        + Self.finiteNonNegative(node.style.border.trailing)
    )
    let padBottom = Double(
      Self.finiteNonNegative(node.style.padding.bottom)
        + Self.finiteNonNegative(node.style.border.bottom)
    )
    for child in node.children
    where child.style.display != .none && child.label != "scroll-indicator" {
      guard let childLayoutID = layoutNodeID(for: child.id) else { continue }
      let childRect = layoutStore.absoluteLayout(of: childLayoutID)
      if let selection = child.editingSelections.first,
        let caret = textLayout(for: child.id)?.caretRect(for: selection.head)
      {
        let top = childRect.y - rect.y
        editingHead = LayoutRect(
          x: caret.x, y: caret.y, width: caret.width, height: caret.height + top + Float(padBottom))
      }
      let relRight =
        Double(childRect.x + childRect.width - rect.x)
        + Double(Self.finiteNonNegative(child.style.margin.trailing)) + padTrailing
      let relBottom =
        Double(childRect.y + childRect.height - rect.y)
        + Double(Self.finiteNonNegative(child.style.margin.bottom)) + padBottom
      if relRight.isFinite { maxRight = max(maxRight, relRight) }
      if relBottom.isFinite { maxBottom = max(maxBottom, relBottom) }
    }
    var spec = ScrollSpec(
      contentSize: SIMD2(max(maxRight, 0.0), max(maxBottom, 0.0)),
      viewportSize: SIMD2(viewW, viewH), axisLock: node.scrollAxisLock,
      virtualScrollBaseOffset: node.virtualScrollBaseOffset,
      scrollShowsIndicators: node.scrollShowsIndicators
    )
    spec.editingHead = editingHead
    return spec
  }
}
