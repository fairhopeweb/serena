package import SerenaA11y
package import SerenaCore
package import SerenaHostSPI
internal import SerenaImage
internal import SerenaLayout
internal import SerenaRender
package import SerenaRuntime
private import Synchronization

private struct IsHeadlessSessionKey: EnvironmentKey {
  static let defaultValue: Bool = true
}

extension EnvironmentValues {
  /// Whether this environment belongs to a headless or non-live test session.
  ///
  /// Defaults to `true` so unit tests and `HeadlessSession` run without OS browser dependencies;
  /// live desktop runs (`DesktopShellServicesRuntime(useLiveOSDrivers: true)`) set this to `false`.
  package var isHeadlessSession: Bool {
    get { self[IsHeadlessSessionKey.self] }
    set { self[IsHeadlessSessionKey.self] = newValue }
  }
}

/// Package-scoped commit context passed by `NativeSurfaceView` to sibling native surface modules
/// (such as `SerenaWebView`) without exposing internal lowering types.
@AppActor
package struct ManagedNativeSurfaceCommitContext {
  package let environment: EnvironmentValues
  package let parentWindow: NativeSurfaceHandle?
  package let reconciler: NativeSurfaceReconciler?
  package let makeWakeClosure: () -> (@Sendable () -> Void)
  package let resolveHostService: (ObjectIdentifier, () -> any Sendable) -> any Sendable
  package var postCommitCallbacks: [@AppActor () -> Void] = []
}

/// Render and semantic metadata produced by a sibling native surface module for
/// `NativeSurfaceView`.
package struct ManagedNativeSurfaceRenderSpec {
  package let surfaceID: NativeSurfaceID
  package let semanticRole: SemanticRole
  package let semanticLabel: String
  package let semanticValue: String?
  package let diagnosticTitle: String
  package let diagnosticLabel: String
  package let diagnosticError: String?
  package let resolveDriverAndHandle:
    @AppActor () -> (driver: any NativeSurfaceDriver, handle: EmbeddedSurfaceHandle)?
  package let onPollEvents: (@AppActor () -> Void)?
  package let onDisappear: (@AppActor () -> Void)?

  package init(
    surfaceID: NativeSurfaceID,
    semanticRole: SemanticRole,
    semanticLabel: String,
    semanticValue: String?,
    diagnosticTitle: String,
    diagnosticLabel: String,
    diagnosticError: String?,
    resolveDriverAndHandle:
      @escaping @AppActor () -> (driver: any NativeSurfaceDriver, handle: EmbeddedSurfaceHandle)?,
    onPollEvents: (@AppActor () -> Void)?,
    onDisappear: (@AppActor () -> Void)?
  ) {
    self.surfaceID = surfaceID
    self.semanticRole = semanticRole
    self.semanticLabel = semanticLabel
    self.semanticValue = semanticValue
    self.diagnosticTitle = diagnosticTitle
    self.diagnosticLabel = diagnosticLabel
    self.diagnosticError = diagnosticError
    self.resolveDriverAndHandle = resolveDriverAndHandle
    self.onPollEvents = onPollEvents
    self.onDisappear = onDisappear
  }
}

extension SubtreeCacheStore {
  internal func resolveHostService(
    for key: ObjectIdentifier,
    create: () -> any Sendable
  ) -> any Sendable {
    if let existing = hostServices[key] {
      return existing
    }
    let created = create()
    hostServices[key] = created
    return created
  }
}

/// Lightweight lowering entry attached to `LoweredNodeExtras` strictly for `NativeSurfaceView`
/// nodes so `SerenaAppHost` reconciles placements, scroll clipping, and overlay occlusion with
/// zero overhead on trees without native surfaces.
internal struct NativeSurfaceMountEntry {
  let surfaceID: NativeSurfaceID
  let nodeID: NodeID
  let cornerRadius: Float
  let resolveDriverAndHandle:
    @AppActor () -> (driver: any NativeSurfaceDriver, handle: EmbeddedSurfaceHandle)?
  let onPlacementChange: (@AppActor (NativeSurfacePlacement) -> Void)?
  let onPollEvents: (@AppActor () -> Void)?
  var scrollPolicy: NativeSurfaceScrollPassthroughPolicy = .none
}

/// Protocol adopted by `ViewStateStore`-retained native surface controllers so unmounted entries
/// dismantle cleanly on prune.
package protocol PrunableNativeSurfaceController: AnyObject {
  @AppActor
  func dismantleOnPrune(reconciler: NativeSurfaceReconciler?)
}

extension LoweredNode {
  internal var nativeSurface: NativeSurfaceMountEntry? {
    get { extras?.nativeSurface }
    set {
      if extras == nil && newValue == nil { return }
      ensureExtras().nativeSurface = newValue
    }
  }
}

@AppActor
internal final class NativeSurfaceIdentityBox {
  let surfaceID: NativeSurfaceID
  init() { self.surfaceID = NativeSurfaceID.next() }
}

package final class NativeSurfaceFallbackTeardown: Sendable {
  private struct Record: Sendable {
    var driver: (any NativeSurfaceDriver)?
    var handle: EmbeddedSurfaceHandle = .invalid
    var reconciler: NativeSurfaceReconciler?
    var surfaceID: NativeSurfaceID = NativeSurfaceID(rawValue: 0)
  }

  private let state = Mutex(Record())

  package init() {}

  package func set(
    surfaceID: NativeSurfaceID,
    driver: any NativeSurfaceDriver,
    handle: EmbeddedSurfaceHandle,
    reconciler: NativeSurfaceReconciler?
  ) {
    state.withLock { current in
      current.surfaceID = surfaceID
      current.driver = driver
      current.handle = handle
      current.reconciler = reconciler
    }
  }

  package func clear() {
    state.withLock { current in
      current.driver = nil
      current.handle = .invalid
      current.reconciler = nil
    }
  }

  package func destroyIfNeeded() {
    let record = state.withLock { current -> Record in
      let copy = current
      current.driver = nil
      current.handle = .invalid
      current.reconciler = nil
      return copy
    }
    guard record.handle.isValid, let driver = record.driver else { return }
    if let reconciler = record.reconciler {
      reconciler.unbind(id: record.surfaceID, destroy: true)
    } else {
      driver.destroySurface(record.handle)
    }
  }
}

@AppActor
internal final class RepresentableSurfaceController: PrunableNativeSurfaceController {
  let surfaceID: NativeSurfaceID
  var driver: (any NativeSurfaceDriver)?
  var handle: EmbeddedSurfaceHandle = .invalid
  var coordinator: Any?
  var dismantleAction: (@AppActor (EmbeddedSurfaceHandle, Any, any NativeSurfaceDriver) -> Void)?
  var lastError: NativeSurfaceError?
  var scrollPolicy: NativeSurfaceScrollPassthroughPolicy = .none
  private var mountToken: NativeSurfaceMount?
  private var parent: NativeSurfaceHandle?
  var isDismantled: Bool = false
  weak var reconciler: NativeSurfaceReconciler?
  private let fallbackTeardown = NativeSurfaceFallbackTeardown()

  init(surfaceID: NativeSurfaceID? = nil) {
    self.surfaceID = surfaceID ?? NativeSurfaceID.next()
  }

  deinit {
    fallbackTeardown.destroyIfNeeded()
  }

  func mount<R: NativeSurfaceRepresentable>(
    _ representable: R,
    environment: EnvironmentValues,
    parentWindow: NativeSurfaceHandle?,
    reconciler: NativeSurfaceReconciler?,
    wake: @escaping @Sendable () -> Void
  ) {
    isDismantled = false
    let resolvedDriver = representable.surfaceDriver(in: environment)
    if driver !== resolvedDriver || self.reconciler !== reconciler || parent != parentWindow {
      if handle.isValid { dismantleActiveHandle() }
      lastError = nil
    }
    self.reconciler = reconciler
    self.parent = parentWindow
    scrollPolicy = representable.scrollPassthroughPolicy
    if !handle.isValid && lastError == nil {
      mountToken = NativeSurfaceMount(
        reconciler: reconciler, id: surfaceID, driver: resolvedDriver, invalidate: wake
      )
      if let reconciler, mountToken == nil {
        if reconciler.isClosed { lastError = .unavailable("Window closed") }
        return
      }
    }
    let context = NativeSurfaceContext(
      surfaceID: surfaceID,
      parentWindow: parentWindow,
      environment: environment,
      driver: resolvedDriver, scrollPassthroughPolicy: scrollPolicy, mount: mountToken
    )
    if !handle.isValid && lastError == nil {
      let coord: R.Coordinator =
        (coordinator as? R.Coordinator) ?? representable.makeCoordinator()
      coordinator = coord
      driver = resolvedDriver
      dismantleAction = { activeHandle, boxedCoord, activeDriver in
        if let typedCoord = boxedCoord as? R.Coordinator {
          R.dismantleSurface(activeHandle, coordinator: typedCoord, driver: activeDriver)
        } else {
          activeDriver.destroySurface(activeHandle)
        }
      }
      do throws(NativeSurfaceError) {
        let created = try representable.makeSurface(context: context)
        guard created.isValid else { throw NativeSurfaceError.invalidHandle }
        handle = created
        lastError = nil
        fallbackTeardown.set(
          surfaceID: surfaceID,
          driver: resolvedDriver,
          handle: created,
          reconciler: reconciler
        )
        reconciler?.bind(id: surfaceID, driver: resolvedDriver, handle: created)
        if mountToken?.isCurrent != false {
          representable.updateSurface(created, context: context)
        } else {
          dismantleActiveHandle()
          lastError = .unavailable("Window closed")
        }
      } catch let error {
        handle = .invalid
        lastError = error
        reconciler?.unbind(id: surfaceID)
        mountToken = nil
        fallbackTeardown.clear()
      }
      return
    }
    if handle.isValid {
      representable.updateSurface(handle, context: context)
    }
  }

  func dismantleIfNeeded() {
    guard !isDismantled else { return }
    isDismantled = true
    dismantleActiveHandle()
  }

  func dismantleOnPrune(reconciler: NativeSurfaceReconciler?) {
    if let reconciler { self.reconciler = reconciler }
    dismantleIfNeeded()
  }

  private func dismantleActiveHandle() {
    let activeHandle = handle
    let activeDriver = driver
    let activeCoord = coordinator
    let activeDismantle = dismantleAction
    handle = .invalid
    mountToken = nil
    fallbackTeardown.clear()
    guard activeHandle.isValid, let activeDriver else { return }
    let action: @AppActor @Sendable () -> Void = {
      if let activeDismantle, let activeCoord {
        activeDismantle(activeHandle, activeCoord, activeDriver)
      } else {
        activeDriver.destroySurface(activeHandle)
      }
    }
    if let reconciler {
      reconciler.dismantle(id: surfaceID, action: action)
    } else {
      action()
    }
  }
}

internal enum NativeSurfaceLifecycleHelpers {
  @AppActor
  internal static func dismantlePrunedEntryIfNeeded(
    _ entry: AnyObject,
    reconciler: NativeSurfaceReconciler?
  ) {
    if let controller = entry as? any PrunableNativeSurfaceController {
      controller.dismantleOnPrune(reconciler: reconciler)
    }
  }

  @AppActor
  internal static func retainStateObject<T: AnyObject>(
    at statePath: StructuralPath,
    in session: inout LoweringSession,
    create: () -> T
  ) -> T {
    if !session.isCommit {
      return session.cache.viewStateStore.existingEntry(as: T.self, at: statePath, slot: 0)
        ?? create()
    }
    session.visitedStatePaths.insert(statePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: T.self, at: statePath, slot: 0
    ) {
      return existing
    }
    let created = create()
    session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }

  /// Converts a validated `NativeSurfaceSnapshot` into a content-addressed `NodeImage` for GPU
  /// rendering inside the surface's placeholder rectangle.
  internal static func makeSnapshotNodeImage(from snapshot: NativeSurfaceSnapshot) -> NodeImage? {
    let expectedBytes = snapshot.width * snapshot.height * 4
    guard snapshot.width > 0, snapshot.height > 0, snapshot.rgba.count == expectedBytes else {
      return nil
    }
    let fb = RGBA8Framebuffer(width: snapshot.width, height: snapshot.height, bytes: snapshot.rgba)
    let key = ImageKey.from(
      bytes: snapshot.rgba,
      targetWidth: snapshot.width,
      targetHeight: snapshot.height
    )
    return NodeImage(
      key: key,
      framebuffer: fb,
      contentMode: .stretch,
      tint: nil,
      nearest: false
    )
  }

  @AppActor
  internal static func lowerDiagnosticErrorCard(
    title: String,
    message: String,
    role: SemanticRole,
    semanticLabel: String,
    nodePath: StructuralPath,
    mergedPatch: StylePatch,
    provenance: SourceProvenance,
    onDisappear: (@AppActor () -> Void)?,
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    var containerPatch = mergedPatch
    containerPatch.layout.display = .flex
    containerPatch.layout.direction = .column
    containerPatch.layout.justifyContent = .center
    containerPatch.layout.alignItems = .center
    containerPatch.layout.padding = .all(theme.spacing.lg)
    containerPatch.layout.rowGap = theme.spacing.sm
    containerPatch.visual.background = theme.palette.surface
    containerPatch.visual.borderColor = theme.palette.danger
    containerPatch.visual.borderWidth = 1
    if containerPatch.visual.cornerRadii == .zero {
      containerPatch.visual.cornerRadii = SIMD4(repeating: theme.radii.md)
    }
    containerPatch.role = role
    containerPatch.label = semanticLabel
    containerPatch.value = message

    let titleNodes = session.lowerView(
      Text(title).font(.headline).foregroundStyle(theme.palette.danger),
      path: nodePath.child(tag: 0x5E, value: 1),
      overlayPatch: nil
    )
    let detailNodes = session.lowerView(
      Text(message).font(.caption).foregroundStyle(theme.palette.foregroundMuted),
      path: nodePath.child(tag: 0x5E, value: 2),
      overlayPatch: nil
    )
    var node = session.makeContainerNode(
      path: nodePath,
      patch: containerPatch,
      provenance: provenance,
      children: titleNodes + detailNodes
    )
    if let onDisappear {
      var lifecycle = node.lifecycle ?? NodeLifecycleSpec()
      lifecycle.onDisappearHandlers.append(onDisappear)
      node.lifecycle = lifecycle
    }
    return [node]
  }
}

/// Compact per-host state backing `NativeSurfaceView` post-layout placement computation,
/// scroll-clipping synchronization, and overlay-occlusion snapshot fallback.
///
/// Remains completely inert (zero allocations, zero tree walks) whenever a view tree mounts
/// no `NativeSurfaceView` nodes.
@AppActor
internal final class NativeSurfaceHostState {
  internal struct PendingSnapshotCapture {
    let surfaceID: NativeSurfaceID
    let nodeID: NodeID
    let driver: any NativeSurfaceDriver
    let handle: EmbeddedSurfaceHandle
    let epoch: UInt64
    let width: Int
    let height: Int
  }

  internal var mountedSurfaces: [NativeSurfaceMountEntry] = []
  internal var placements: [NativeSurfacePlacement] = []
  internal var onPlacementsChanged: (@Sendable ([NativeSurfacePlacement]) -> Void)?
  internal var lastLoweredRoot: LoweredNode?
  internal var lastPresentationOverlays: [PresentationOverlayEntry] = []
  internal var activeScrollAncestorIDs: [NodeID] = []
  internal var cachedScrollOffsetsByNodeID: [NodeID: SIMD2<Float>] = [:]
  internal var lastAppliedPlacementByID: [NativeSurfaceID: NativeSurfacePlacement] = [:]
  internal var lastNotifiedPlacementByID: [NativeSurfaceID: NativeSurfacePlacement] = [:]
  internal var occludedSurfaceIDs: Set<NativeSurfaceID> = []
  internal var attemptedOcclusionSnapshotIDs: Set<NativeSurfaceID> = []
  internal var occlusionEpochByID: [NativeSurfaceID: UInt64] = [:]
  internal var pendingSnapshotCaptures: [PendingSnapshotCapture] = []
  internal var pendingSnapshotCommit: Bool = false

  @discardableResult
  internal func bumpOcclusionEpoch(for id: NativeSurfaceID) -> UInt64 {
    let next = (occlusionEpochByID[id] ?? 0) &+ 1
    occlusionEpochByID[id] = next
    return next
  }

  internal func resetForCommit() {
    if !mountedSurfaces.isEmpty { mountedSurfaces.removeAll(keepingCapacity: true) }
  }

  internal func clearTracking(keepingCapacity: Bool) {
    lastLoweredRoot = nil
    lastPresentationOverlays.removeAll(keepingCapacity: keepingCapacity)
    activeScrollAncestorIDs.removeAll(keepingCapacity: keepingCapacity)
    cachedScrollOffsetsByNodeID.removeAll(keepingCapacity: keepingCapacity)
    lastAppliedPlacementByID.removeAll(keepingCapacity: keepingCapacity)
    lastNotifiedPlacementByID.removeAll(keepingCapacity: keepingCapacity)
    occludedSurfaceIDs.removeAll(keepingCapacity: keepingCapacity)
    attemptedOcclusionSnapshotIDs.removeAll(keepingCapacity: keepingCapacity)
    occlusionEpochByID.removeAll(keepingCapacity: keepingCapacity)
    pendingSnapshotCaptures.removeAll(keepingCapacity: keepingCapacity)
    pendingSnapshotCommit = false
  }
}
