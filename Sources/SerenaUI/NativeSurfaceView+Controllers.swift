internal import SerenaA11y
internal import SerenaCore
internal import SerenaGPU
internal import SerenaHost
internal import SerenaImage
internal import SerenaLayout
internal import SerenaRef
internal import SerenaRuntime
private import Synchronization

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
}

/// Protocol adopted by `ViewStateStore`-retained native surface controllers so unmounted entries
/// dismantle cleanly on prune.
internal protocol PrunableNativeSurfaceController: AnyObject {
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

internal final class NativeSurfaceFallbackTeardown: Sendable {
  private struct Record: Sendable {
    var driver: (any NativeSurfaceDriver)?
    var handle: EmbeddedSurfaceHandle = .invalid
    var reconciler: NativeSurfaceReconciler?
    var surfaceID: NativeSurfaceID = NativeSurfaceID(rawValue: 0)
  }

  private let state = Mutex(Record())

  func set(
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

  func clear() {
    state.withLock { current in
      current.driver = nil
      current.handle = .invalid
      current.reconciler = nil
    }
  }

  func destroyIfNeeded() {
    let record = state.withLock { current -> Record in
      let copy = current
      current.driver = nil
      current.handle = .invalid
      current.reconciler = nil
      return copy
    }
    guard record.handle.isValid, let driver = record.driver else { return }
    record.reconciler?.unbind(id: record.surfaceID, destroy: false)
    driver.destroySurface(record.handle)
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
    reconciler: NativeSurfaceReconciler?
  ) {
    isDismantled = false
    self.reconciler = reconciler
    let resolvedDriver = representable.surfaceDriver(in: environment)
    if let existingDriver = driver, existingDriver !== resolvedDriver, handle.isValid {
      dismantleActiveHandle()
    }
    let context = NativeSurfaceContext(
      surfaceID: surfaceID,
      parentWindow: parentWindow,
      environment: environment,
      driver: resolvedDriver
    )
    if !handle.isValid && (lastError == nil || driver !== resolvedDriver) {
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
      do {
        let created = try representable.makeSurface(context: context)
        handle = created
        lastError = nil
        if created.isValid {
          fallbackTeardown.set(
            surfaceID: surfaceID,
            driver: resolvedDriver,
            handle: created,
            reconciler: reconciler
          )
          reconciler?.bind(id: surfaceID, driver: resolvedDriver, handle: created)
          representable.updateSurface(created, context: context)
        }
      } catch let error {
        handle = .invalid
        lastError = error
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
    fallbackTeardown.clear()
    reconciler?.unbind(id: surfaceID, destroy: false)
    guard activeHandle.isValid, let activeDriver else { return }
    if let activeDismantle, let activeCoord {
      activeDismantle(activeHandle, activeCoord, activeDriver)
    } else {
      activeDriver.destroySurface(activeHandle)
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
