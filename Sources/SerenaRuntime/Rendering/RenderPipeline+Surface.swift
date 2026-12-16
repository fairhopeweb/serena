package import SerenaCore
import SerenaLayout
package import SerenaMotion
package import SerenaRender
private import SerenaText

/// Only the surface-specific metadata is retained. The encoder owns the sampled frame until
/// the next render, including animation values, live bindings and effect payloads.
internal enum FrameReadback {
  case offscreen
  case surface(globals: GlobalsUniform, clear: SIMD4<Float>, shaderRevision: SIMD2<UInt64>?)
  case unavailable

  mutating func invalidateSurface() {
    if case .surface = self { self = .unavailable }
  }
}

/// Retain versions only, never a producer or its GPU slots. Absent IDs stay transparent.
internal struct ReadbackTextures: ~Copyable {
  private var versions = UniqueArray<(ExternalTextureID, UInt64?)>()

  mutating func record(
    instances: borrowing UniqueArray<GPUInstance>, effects: EffectFrame
  ) throws(SerenaGPUError) {
    versions.removeAll()
    try effects.visitTextures(in: instances.span) { id in
      versions.append((id, ExternalTextureRegistry.shared.texture(id)?.revision))
    }
  }

  var unchanged: Bool {
    for index in 0..<versions.count {
      let (id, revision) = versions[index]
      if ExternalTextureRegistry.shared.texture(id)?.revision != revision { return false }
    }
    return true
  }
}

extension RenderPipeline {
  private var shaderRevision: SIMD2<UInt64> {
    SIMD2(EffectRegistry.shared.revision, backend.effectRegistry?.revision ?? 0)
  }

  internal var offscreenPixelSize: SIMD2<Float> {
    let maxDim = backend.adapterInfo.maxTextureDimension2D
    func pixels(_ points: Float) -> Float {
      let size = Float(min(Double(points) * Double(scale), Double(maxDim)))
      return Float(SceneCommit.clampedPixelDimension(size, maxDimension: maxDim))
    }
    return SIMD2(pixels(viewport.x), pixels(viewport.y))
  }

  /// Materialize a directly presented frame once, without ticking, sampling or profiling again.
  package func captureFramebuffer(
    matchingCommit: UInt64? = nil, matchingScale: Float? = nil, forStrip: Bool = false
  ) throws(SerenaGPUError) -> RGBA8Framebuffer {
    let unavailable = SerenaGPUError.surfaceError(
      "Frame resources changed; retry capture after the next presentation")
    if let matchingCommit, matchingCommit != renderedCommitID { throw unavailable }
    if let matchingScale, matchingScale != renderedScale { throw unavailable }
    switch readbackSource {
    case .offscreen: break
    case .unavailable: throw unavailable
    case .surface(let globals, let clear, let revision):
      if let revision, revision != shaderRevision { throw unavailable }
      guard readbackTextures.unchanged else { throw unavailable }
      let color = backend.clearColor
      backend.clearColor = clear
      backend.invalidateDamage()
      defer {
        backend.clearColor = color
        backend.invalidateDamage()
        backend.trimGPUResources(hidden: surfaceResourcesHidden)
      }
      try Self.readbackInstances(
        backend: backend, globals: globals, instances: encoder.instanceBuffer,
        effects: encoder.effects)
      if let revision, revision != shaderRevision { throw unavailable }
      guard readbackTextures.unchanged else { throw unavailable }
      readbackSource = .offscreen
    }
    let image = try backend.captureFramebuffer()
    if forStrip && offscreenPixelSize != SIMD2(Float(image.width), Float(image.height)) {
      throw .surfaceError("Surface and viewport sizes differ; retry capture after resize settles")
    }
    return image
  }

  private static func readbackInstances(
    backend: any RenderPipelineBackend, globals: GlobalsUniform,
    instances: borrowing UniqueArray<GPUInstance>, effects: EffectFrame
  ) throws(SerenaGPUError) {
    try backend.readbackSurfaceFrame(
      globals: globals, instances: instances.span, effects: effects)
  }

  /// Encodes the current rendered framebuffer into a valid RGBA8 PNG byte stream.
  package func capturePNG(
    compression: PNGCodec.Compression = .fixedHuffman
  ) throws -> [UInt8] {
    let fb = try captureFramebuffer()
    guard fb.width > 0 && fb.height > 0 else { throw PNGError.invalidIHDR }
    return PNGCodec.encode(fb, compression: compression)
  }

  /// Returns a snapshot of the current rendered `RGBA8Framebuffer`.
  package func framebuffer() -> RGBA8Framebuffer {
    backend.framebuffer
  }

  /// Joins this window's backend to the logical allocation gauges.
  package var gpuResourceOwnerID: UInt64? { backend.gpuResourceOwnerID }

  /// Relinquishes transient layer resources at idle and all window targets when hidden.
  @discardableResult
  package func trimGPUResources(hidden: Bool) -> Bool {
    // A native drag waits for the next input packet without scheduling idle frames.
    // Draining GPU submissions here would make each sample wait for the preceding frame.
    if !hidden && scroll.hasNativeContact { return false }
    if hidden { caretBlink.didEncode(hasCaret: false) }
    if hidden && hasAttachedSurface { surfaceResourcesHidden = true }
    backend.trimGPUResources(hidden: hidden)
    return true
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

  /// Whether motion or a gesture deadline requires clock advancement without new input.
  package var hasActiveAnimations: Bool { frameDemand.requiresTick }

  package var frameDemand: RenderFrameDemand {
    if motionScene.store.activeTrackCount > 0 || motionScene.exitingCount > 0
      || motionScene.hasActiveLoops || encoder.hasAnimatedEffects
    {
      return .animation
    }
    return scroll.frameDemand
  }

  /// Reset the caret to solid on input. Only a focused desktop editor installs a wake.
  package func resetCaretBlink(wake: (@Sendable () -> Void)?) {
    caretBlink.configure(wake: wake)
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

  internal func applyDisplayPreferences(_ commit: borrowing SceneCommit) {
    if let reducedMotion = commit.reducedMotion { motionScene.reducedMotion = reducedMotion }
    if let transparent = commit.surfaceTransparent { setSurfaceTransparent(transparent) }
    clearColor = commit.clearColor
    encoder.chrome.hasChildren = commit.hasNativeChildren
  }

  /// Applied with the scene clear color on the render actor, before any frame can present.
  package func setSurfaceTransparent(_ enabled: Bool) {
    guard surfaceTarget?.transparent != enabled, var surface = surfaceTarget.take() else { return }
    do {
      try surface.setTransparent(enabled)
      backend.invalidateDamage()
    } catch {
      // Keep the configured mode. A later commit can retry after a lost surface recovers.
      surface.handle.lifecycle.send(.invalidate)
    }
    surfaceTarget = consume surface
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
    caretBlink.configure(wake: nil)
    setLiveWakeHandler(nil)
    detachSurface()
    encoder.chrome.publish = nil
    encoder.chrome.layer = nil
    readbackSource = .unavailable
    backend.closeGPUResources()
  }

  /// Detaches and releases the attached `GPUSurfaceTarget` synchronously on `@RenderActor`.
  package func detachSurface() {
    encoder.chrome.clear()
    guard surfaceTarget != nil else { return }
    readbackSource.invalidateSurface()
    backend.trimGPUResources(hidden: true)
    surfaceResourcesHidden = false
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
      scroll.awaitingScrollPresentation = false
      return (stats, .presented)
    }
    encoder.chrome.presenting = true
    let prepared = prepareRenderFrame(at: timestamp, recordTrace: recordTrace)
    encoder.chrome.presenting = false
    do {
      let revision =
        encoder.effects.hasCustomShaders
        ? shaderRevision : nil
      try readbackTextures.record(instances: encoder.instanceBuffer, effects: encoder.effects)
      var status = try Self.presentInstances(
        surface: &surface, backend: backend, globals: prepared.globals,
        instances: encoder.instanceBuffer, effects: encoder.effects
      )
      if status == .needsReconfigure {
        status = try retryPresentAfterReconfigure(surface: &surface, globals: prepared.globals)
      }
      surfaceResourcesHidden = status == .skippedOccluded || status == .needsReconfigure
      if status == .presented || status == .suboptimalPresented {
        let size =
          status == .suboptimalPresented
          ? surface.handle.suboptimalPresentedSize : SIMD2(surface.width, surface.height)
        var globals = prepared.globals
        globals.viewport = SIMD2(Float(size.x), Float(size.y))
        var clear = backend.clearColor
        if surface.transparent {
          for index in 0..<4 where !clear[index].isFinite { clear[index] = 0 }
          let alpha = min(max(clear.w, 0), 1)
          clear = clear.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: alpha))
        }
        readbackSource = .surface(globals: globals, clear: clear, shaderRevision: revision)
        let front = try encoder.chrome.present(
          backend: backend, globals: globals, effects: encoder.effects,
          width: size.x, height: size.y, mode: surface.presentMode
        )
        if front != .presented { status = front }
      }
      if status == .presented || status == .suboptimalPresented {
        scroll.awaitingScrollPresentation = false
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
      instances: encoder.instanceBuffer, effects: encoder.effects
    )
  }

  private static func presentInstances(
    surface: inout GPUSurfaceTarget,
    backend: any RenderPipelineBackend,
    globals: GlobalsUniform,
    instances: borrowing UniqueArray<GPUInstance>,
    effects: EffectFrame
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    try surface.renderAndPresent(
      using: backend, globals: globals, instances: instances.span, effects: effects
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
    let viewport = SIMD2(viewW, viewH)
    if let override = node.scrollContentSizeOverride {
      return ScrollSpec(node: node, contentSize: override, viewportSize: viewport)
    }
    var editingHead: LayoutRect?
    var maxRight = 0.0
    var maxBottom = 0.0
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
      node: node, contentSize: SIMD2(maxRight, maxBottom), viewportSize: viewport
    )
    // The editor resolves its primary head to a specific leaf, at any depth. Never scan an
    // unrelated scroll subtree or pick a secondary selection from an earlier paragraph.
    if let head = node.editingHead, let origin = textContentOrigin(for: head.leaf),
      let caret = textLayout(for: head.leaf)?.caretRect(for: head.caret)
    {
      let top = node.style.padding.top + node.style.border.top
      editingHead = LayoutRect(
        x: origin.x - rect.x + caret.x, y: origin.y - rect.y + caret.y - top,
        width: caret.width, height: caret.height + top + Float(padBottom))
    }
    spec.editingHead = editingHead
    return spec
  }
}
