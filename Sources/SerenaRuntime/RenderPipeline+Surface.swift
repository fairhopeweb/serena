public import SerenaCore
public import SerenaGPU
import SerenaLayout
public import SerenaMotion
import SerenaRender
private import Synchronization

/// Thread-safe registry tracking active `Live<T>` wake observers bound to mounted nodes in
/// `RenderPipeline`. Retains only weak references and invokes `Live` registration methods
/// strictly outside its internal mutex.
internal final class LiveWakeRegistry: Sendable {
  private struct WeakBinding<Value: LiveValue>: Sendable {
    weak var live: Live<Value>?
    let token: LiveWakeToken
  }

  private struct State: Sendable {
    var handler: (@Sendable () -> Void)?
    var colors: [ObjectIdentifier: WeakBinding<Color>] = [:]
    var floats: [ObjectIdentifier: WeakBinding<Float>] = [:]
    var vec2s: [ObjectIdentifier: WeakBinding<SIMD2<Float>>] = [:]
  }

  private let hasHandlerFlag = Atomic<Bool>(false)
  private let state = Mutex(State())

  internal var hasHandler: Bool {
    hasHandlerFlag.load(ordering: .relaxed)
  }

  deinit {
    clearAll()
  }

  internal func setHandler(
    _ handler: (@Sendable () -> Void)?,
    payloads: Dictionary<NodeID, PresentedNodePayload>.Values
  ) {
    clearAll()
    guard let handler else { return }
    state.withLock { current in
      current.handler = handler
    }
    hasHandlerFlag.store(true, ordering: .releasing)
    sync(payloads: payloads)
  }

  internal func clearAll() {
    hasHandlerFlag.store(false, ordering: .releasing)
    let (oldColors, oldFloats, oldVec2s) = state.withLock {
      current -> ([WeakBinding<Color>], [WeakBinding<Float>], [WeakBinding<SIMD2<Float>>]) in
      current.handler = nil
      let colors = Array(current.colors.values)
      let floats = Array(current.floats.values)
      let vec2s = Array(current.vec2s.values)
      current.colors.removeAll(keepingCapacity: false)
      current.floats.removeAll(keepingCapacity: false)
      current.vec2s.removeAll(keepingCapacity: false)
      return (colors, floats, vec2s)
    }
    for entry in oldColors { entry.live?.removeWakeObserver(entry.token) }
    for entry in oldFloats { entry.live?.removeWakeObserver(entry.token) }
    for entry in oldVec2s { entry.live?.removeWakeObserver(entry.token) }
  }

  internal func sync(payloads: Dictionary<NodeID, PresentedNodePayload>.Values) {
    guard hasHandlerFlag.load(ordering: .acquiring) else { return }
    var activeColors: [ObjectIdentifier: Live<Color>] = [:]
    var activeFloats: [ObjectIdentifier: Live<Float>] = [:]
    var activeVec2s: [ObjectIdentifier: Live<SIMD2<Float>>] = [:]
    for payload in payloads {
      if let liveColor = payload.visual.liveBackground {
        activeColors[ObjectIdentifier(liveColor)] = liveColor
      }
      if let liveFloat = payload.visual.liveOpacity {
        activeFloats[ObjectIdentifier(liveFloat)] = liveFloat
      }
      if let liveVec2 = payload.visual.liveOffset {
        activeVec2s[ObjectIdentifier(liveVec2)] = liveVec2
      }
    }
    let handler: (@Sendable () -> Void)? = state.withLock { current in
      guard let activeHandler = current.handler else { return nil }
      if activeColors.isEmpty && activeFloats.isEmpty && activeVec2s.isEmpty
        && current.colors.isEmpty && current.floats.isEmpty && current.vec2s.isEmpty
      {
        return nil
      }
      return activeHandler
    }
    guard let handler else { return }

    syncKind(active: activeColors, handler: handler, keyPath: \.colors)
    syncKind(active: activeFloats, handler: handler, keyPath: \.floats)
    syncKind(active: activeVec2s, handler: handler, keyPath: \.vec2s)
  }

  private func syncKind<Value: LiveValue>(
    active: [ObjectIdentifier: Live<Value>],
    handler: @escaping @Sendable () -> Void,
    keyPath: WritableKeyPath<State, [ObjectIdentifier: WeakBinding<Value>]>
  ) {
    let (toRemove, toAdd) = state.withLock { current -> ([WeakBinding<Value>], [Live<Value>]) in
      guard current.handler != nil else { return ([], []) }
      var removeList: [WeakBinding<Value>] = []
      let existingKeys = Array(current[keyPath: keyPath].keys)
      for id in existingKeys where active[id] == nil {
        if let old = current[keyPath: keyPath].removeValue(forKey: id) {
          removeList.append(old)
        }
      }
      var addList: [Live<Value>] = []
      for (id, live) in active where current[keyPath: keyPath][id]?.live !== live {
        if let stale = current[keyPath: keyPath].removeValue(forKey: id) {
          removeList.append(stale)
        }
        addList.append(live)
      }
      return (removeList, addList)
    }

    for old in toRemove {
      old.live?.removeWakeObserver(old.token)
    }
    guard !toAdd.isEmpty else { return }

    var added: [(ObjectIdentifier, WeakBinding<Value>)] = []
    added.reserveCapacity(toAdd.count)
    for live in toAdd {
      let token = live.addWakeObserver(handler)
      added.append((ObjectIdentifier(live), WeakBinding(live: live, token: token)))
    }

    let orphaned = state.withLock { current -> [WeakBinding<Value>] in
      guard current.handler != nil else {
        return added.map(\.1)
      }
      var replaced: [WeakBinding<Value>] = []
      for (id, binding) in added {
        if let existing = current[keyPath: keyPath][id] {
          replaced.append(existing)
        }
        current[keyPath: keyPath][id] = binding
      }
      return replaced
    }
    for orphan in orphaned {
      orphan.live?.removeWakeObserver(orphan.token)
    }
  }
}

extension RenderPipeline {
  /// Whether a live OS swapchain surface is currently attached to this pipeline.
  public var hasAttachedSurface: Bool { surfaceTarget != nil }

  /// Whether the underlying `SerenaGPUBackend` is executing on a real `wgpu-native` GPU device.
  public var isUsingHardwareGPU: Bool { backend.isUsingHardwareGPU }

  /// Whether CoreAnimation transaction-synchronized presentation is active for live resize.
  public var presentsWithTransaction: Bool { backend.presentsWithTransaction }

  /// Toggles CoreAnimation transaction-synchronized presentation (`presentsWithTransaction`) on
  /// the attached Metal swapchain surface for tear-free macOS interactive live resize.
  public func setPresentsWithTransaction(_ enabled: Bool) {
    if let surface = surfaceTarget.take() {
      backend.setPresentsWithTransaction(enabled, on: surface)
      surfaceTarget = consume surface
    } else {
      backend.setPresentsWithTransaction(enabled)
    }
  }

  /// Active hardware WebGPU adapter metadata, or `nil` when running on `SerenaRef` fallback.
  public var activeAdapterInfo: WebGPUAdapterInfo? { backend.activeAdapterInfo }

  /// Whether `MotionScene` or any active `ScrollPhysics` still require continuous frame pacing,
  /// allowing live window loops to park idle once animations settle.
  public var hasActiveAnimations: Bool {
    if motionScene.store.activeTrackCount > 0 || motionScene.exitingCount > 0
      || motionScene.hasActiveLoops || !scrollAnimations.isEmpty || hasActiveScrollBars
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

  /// Registers a thread-safe wake callback invoked whenever any `Live<T>` binding attached to a
  /// mounted node publishes a changed value. Passing `nil` unregisters all observers immediately.
  public func setLiveWakeHandler(_ handler: (@Sendable () -> Void)?) {
    liveWakeRegistry.setHandler(handler, payloads: payloadsByID.values)
  }

  /// Synchronizes `Live<T>` wake observer registrations with currently mounted payloads when a
  /// wake handler is installed.
  internal func syncLiveWakeBindingsIfNeeded() {
    guard liveWakeRegistry.hasHandler else { return }
    liveWakeRegistry.sync(payloads: payloadsByID.values)
  }

  /// Whether any mounted virtualized `List` scroll container has drifted far enough from its last
  /// synced row window (or settled with residual drift) to require an asynchronous `@AppActor`
  /// row-window sync.
  public var hasPendingVirtualScrollSync: Bool {
    hasPendingVirtualScrollSync(thresholds: [:])
  }

  /// Returns live `(offset, projectedOffset, velocity)` from `ScrollPhysics` for `nodeID`, or `nil`
  /// when `nodeID` is not a mounted scroll container.
  public func scrollSnapKinematics(
    for nodeID: NodeID
  ) -> (offset: SIMD2<Double>, projectedOffset: SIMD2<Double>, velocity: SIMD2<Double>)? {
    guard let physics = scrollStates[nodeID] else { return nil }
    let projected = scrollAnimations[nodeID]?.target ?? physics.projectedOffset()
    return (physics.offset, projected, physics.velocity)
  }

  /// Evaluates virtual-scroll row-window drift using explicit per-node thresholds
  /// (`max(rowHeight, 16.0)`) when provided, falling back to the committed row child height.
  public func hasPendingVirtualScrollSync(thresholds: [NodeID: Double]) -> Bool {
    guard !virtualScrollBaseOffsets.isEmpty else { return false }
    for (nodeID, baseY) in virtualScrollBaseOffsets {
      guard let physics = scrollStates[nodeID] else { continue }
      let clampedMax = physics.maxOffset.y.isFinite ? max(physics.maxOffset.y, 0.0) : 0.0
      let rawY = physics.offset.y.isFinite ? physics.offset.y : 0.0
      let targetY = min(max(rawY, 0.0), clampedMax)
      let referenceY = lastSyncedVirtualOffsets[nodeID] ?? baseY
      let delta = abs(targetY - referenceY)
      let threshold = virtualScrollSyncThreshold(for: nodeID, explicitThresholds: thresholds)
      let gesture = scrollGestures[nodeID]
      let gestureNeedsTick =
        (gesture?.isActive == true && gesture?.hasNativePhases == false)
        && ((gesture?.hasExplicitPhase == false) || physics.isCurrentlyDragging)
      let isActive =
        physics.isAnimating || physics.isCurrentlyDragging || gestureNeedsTick
        || (gesture?.isOSMomentumActive == true) || scrollAnimations[nodeID] != nil
      if delta >= threshold || (!isActive && delta > 0.25) {
        return true
      }
    }
    return false
  }

  private func virtualScrollSyncThreshold(
    for nodeID: NodeID,
    explicitThresholds: [NodeID: Double]
  ) -> Double {
    if let explicit = explicitThresholds[nodeID], explicit.isFinite, explicit > 0.0 {
      return max(explicit, 16.0)
    }
    if let firstChildID = payloadsByID[nodeID]?.childIDs.first,
      let rowHeight = payloadsByID[firstChildID]?.layoutRect.height,
      rowHeight.isFinite, rowHeight > 0.0
    {
      return max(Double(rowHeight), 16.0)
    }
    return 16.0
  }

  /// Creates and configures a live `GPUSurfaceTarget` bound to a native OS window/layer handle.
  ///
  /// Rejects overlapping attachments, out-of-range dimensions, or null native handles cleanly
  /// without mutating existing pipeline state.
  public func attachSurface(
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
      descriptor: descriptor,
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: transparent
    )
    if backend.presentsWithTransaction {
      backend.setPresentsWithTransaction(true, on: target)
    }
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

  /// Drains completed `MotionCompletionEvent`s emitted by `@RenderActor`.
  public func drainMotionCompletions() async -> [MotionCompletionEvent] {
    await pipeline.drainMotionCompletions()
  }

  /// Creates and configures a live `GPUSurfaceTarget` on `@RenderActor`.
  public func attachSurface(
    _ descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false
  ) async throws(SerenaGPUError) {
    try await pipeline.attachSurface(
      descriptor,
      width: width,
      height: height,
      presentMode: presentMode,
      transparent: transparent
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

  /// Registers or clears the render-side `Live<T>` wake callback on `@RenderActor`.
  public func setLiveWakeHandler(_ handler: (@Sendable () -> Void)?) async {
    await pipeline.setLiveWakeHandler(handler)
  }

  /// Whether CoreAnimation transaction-synchronized presentation is currently enabled.
  public var presentsWithTransaction: Bool {
    get async {
      await pipeline.presentsWithTransaction
    }
  }

  /// Toggles transaction-synchronized presentation on `@RenderActor` for tear-free live resize.
  public func setPresentsWithTransaction(_ enabled: Bool) async {
    await pipeline.setPresentsWithTransaction(enabled)
  }
}
