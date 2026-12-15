public import SerenaA11y
public import SerenaCore
public import SerenaHostSPI
internal import SerenaLayout
public import SerenaRuntime

/// Extensible escape hatch for hosting custom OS-provided child surfaces (maps, PDF viewers,
/// media players, or platform controls) inside a Serena layout rectangle without polluting
/// `SerenaUI` with platform UI toolkit imports.
public protocol NativeSurfaceRepresentable: View {
  associatedtype Coordinator = Void

  @AppActor
  var scrollPassthroughPolicy: NativeSurfaceScrollPassthroughPolicy { get }

  @AppActor
  func makeCoordinator() -> Coordinator

  @AppActor
  func makeSurface(
    context: NativeSurfaceContext
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle

  @AppActor
  func updateSurface(_ handle: EmbeddedSurfaceHandle, context: NativeSurfaceContext)

  @AppActor
  static func dismantleSurface(
    _ handle: EmbeddedSurfaceHandle,
    coordinator: Coordinator,
    driver: any NativeSurfaceDriver
  )

  @AppActor
  func surfaceDriver(in environment: EnvironmentValues) -> any NativeSurfaceDriver
}

extension NativeSurfaceRepresentable where Coordinator == Void {
  @AppActor
  public func makeCoordinator() {}
}

extension NativeSurfaceRepresentable {
  @AppActor
  public var scrollPassthroughPolicy: NativeSurfaceScrollPassthroughPolicy { .none }

  @AppActor
  public static func dismantleSurface(
    _ handle: EmbeddedSurfaceHandle,
    coordinator _: Coordinator,
    driver: any NativeSurfaceDriver
  ) {
    driver.destroySurface(handle)
  }

  @AppActor
  public var body: NativeSurfaceView {
    NativeSurfaceView(representable: self)
  }
}

// MARK: - NativeSurfaceView

internal enum NativeSurfaceSource {
  /// Capture explicit snapshot textures while leaving live surfaces and controllers untouched.
  var snapshotSource: Self {
    if case .placeholder = self { return self }
    return .placeholder(explicitID: nil, snapshot: nil)
  }

  case placeholder(
    explicitID: NativeSurfaceID?,
    snapshot: NativeSurfaceSnapshot?
  )
  case representable(
    mount:
      @AppActor (
        RepresentableSurfaceController,
        EnvironmentValues,
        NativeSurfaceHandle?,
        NativeSurfaceReconciler?,
        @escaping @Sendable () -> Void
      ) -> Void
  )
  case managedDelegate(
    resolve: @AppActor (StructuralPath, inout LoweringSession) -> ManagedNativeSurfaceRenderSpec
  )
}

/// Declarative primitive reserving a flexible layout rectangle in `SerenaLayout` for an embedded
/// OS child surface (`WebView` or custom `NativeSurfaceRepresentable`).
///
/// Emits a zero-fill placeholder node tagged with a stable `NativeSurfaceID` and semantic metadata.
/// While occluded by a Serena presentation overlay (`.sheet`, `.popover`, `Menu`, `.alert`), or
/// when supplied an explicit `NativeSurfaceSnapshot`, renders the RGBA8 snapshot texture inside
/// the reserved bounds.
public struct NativeSurfaceView: PrimitiveView, ViewLowerable {
  public let cornerRadius: Float
  public let semanticRole: SemanticRole
  public let semanticLabel: String
  public let semanticValue: String?
  public let onPlacementChange: (@AppActor (NativeSurfacePlacement) -> Void)?
  internal let provenance: SourceProvenance

  internal let source: NativeSurfaceSource

  /// Creates a standalone native surface layout slot reserving a flexible rectangle.
  public init(
    id surfaceID: NativeSurfaceID? = nil,
    cornerRadius: Float = 0,
    semanticRole: SemanticRole = .generic,
    semanticLabel: String = "Native Surface",
    semanticValue: String? = nil,
    snapshot: NativeSurfaceSnapshot? = nil,
    onPlacementChange: (@AppActor (NativeSurfacePlacement) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.cornerRadius = (cornerRadius.isFinite && cornerRadius > 0) ? cornerRadius : 0
    self.semanticRole = semanticRole
    self.semanticLabel = semanticLabel
    self.semanticValue = semanticValue
    self.onPlacementChange = onPlacementChange
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.source = .placeholder(explicitID: surfaceID, snapshot: snapshot)
  }

  /// Creates a `NativeSurfaceView` backed by a custom `NativeSurfaceRepresentable`.
  @AppActor
  public init<R: NativeSurfaceRepresentable>(
    representable: R,
    cornerRadius: Float = 0,
    semanticRole: SemanticRole = .generic,
    semanticLabel: String = "Native Surface",
    semanticValue: String? = nil,
    onPlacementChange: (@AppActor (NativeSurfacePlacement) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.cornerRadius = (cornerRadius.isFinite && cornerRadius > 0) ? cornerRadius : 0
    self.semanticRole = semanticRole
    self.semanticLabel = semanticLabel
    self.semanticValue = semanticValue
    self.onPlacementChange = onPlacementChange
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.source = .representable { controller, env, parentWindow, reconciler, wake in
      controller.mount(
        representable,
        environment: env,
        parentWindow: parentWindow,
        reconciler: reconciler, wake: wake
      )
    }
  }

  /// Package-scoped initializer allowing sibling modules (such as `SerenaWebView`) to retain a
  /// `PrunableNativeSurfaceController` and produce either a live native surface or a diagnostic
  /// error card through `NativeSurfaceView`.
  @AppActor
  package init<Controller: PrunableNativeSurfaceController>(
    makeController: @escaping @AppActor () -> Controller,
    syncAndDescribe:
      @escaping @AppActor (
        Controller,
        inout ManagedNativeSurfaceCommitContext?
      ) -> ManagedNativeSurfaceRenderSpec,
    cornerRadius: Float = 0,
    onPlacementChange: (@AppActor (NativeSurfacePlacement) -> Void)? = nil,
    provenance: SourceProvenance
  ) {
    self.cornerRadius = (cornerRadius.isFinite && cornerRadius > 0) ? cornerRadius : 0
    self.semanticRole = .generic
    self.semanticLabel = "Native Surface"
    self.semanticValue = nil
    self.onPlacementChange = onPlacementChange
    self.provenance = provenance
    self.source = .managedDelegate { statePath, session in
      let controller = NativeSurfaceLifecycleHelpers.retainStateObject(
        at: statePath, in: &session, create: makeController
      )
      var commitContext: ManagedNativeSurfaceCommitContext?
      if session.isCommit {
        let wake = session.nativeSurfaceWake()
        let cache = session.cache
        commitContext = ManagedNativeSurfaceCommitContext(
          environment: session.environment,
          parentWindow: cache.nativeSurfaceParentWindow,
          reconciler: cache.nativeSurfaceReconciler,
          makeWakeClosure: { wake },
          resolveHostService: { key, create in
            cache.resolveHostService(for: key, create: create)
          }
        )
      }
      let spec = syncAndDescribe(controller, &commitContext)
      if let callbacks = commitContext?.postCommitCallbacks {
        session.effects.recordNative(callbacks, at: statePath)
      }
      return spec
    }
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let nodePath = session.resolvePath(path, key: overlayPatch?.id)
    let statePath = nodePath.child(tag: 0x5E, value: 0)
    let resolved = resolveSource(at: statePath, in: &session)

    var base = Self.makeBasePatch(
      overlay: overlayPatch,
      depth: session.containerDepth,
      parentAxis: session.parentStackAxis,
      cornerRadius: cornerRadius,
      role: resolved.semanticRole,
      label: resolved.semanticLabel,
      value: resolved.semanticValue
    )
    let resolvedMerged = overlayPatch.map { base.merged(with: $0) } ?? base
    if let diagnostic = resolved.diagnosticError {
      return NativeSurfaceLifecycleHelpers.lowerDiagnosticErrorCard(
        title: resolved.diagnosticTitle,
        message: diagnostic,
        role: resolved.semanticRole,
        semanticLabel: resolved.diagnosticLabel,
        nodePath: nodePath,
        mergedPatch: resolvedMerged,
        provenance: provenance,
        onDisappear: resolved.onDisappear,
        in: &session
      )
    }

    if let occlusionImage = session.cache.nativeSurfaceSnapshots[resolved.surfaceID] {
      base.visual.image = occlusionImage
    } else if let explicitSnapshot = resolved.snapshot,
      let img = NativeSurfaceLifecycleHelpers.makeSnapshotNodeImage(from: explicitSnapshot)
    {
      base.visual.image = img
    }

    let finalPatch = overlayPatch.map { base.merged(with: $0) } ?? base
    let effectiveCornerRadius = max(cornerRadius, finalPatch.visual.cornerRadii.x)
    var node = session.makeLeafNode(
      path: nodePath,
      patch: finalPatch,
      text: nil,
      provenance: provenance
    )
    node.nativeSurface = NativeSurfaceMountEntry(
      surfaceID: resolved.surfaceID,
      nodeID: node.descriptor.id,
      cornerRadius: effectiveCornerRadius,
      resolveDriverAndHandle: resolved.resolveDriverAndHandle,
      onPlacementChange: onPlacementChange,
      onPollEvents: resolved.onPollEvents,
      scrollPolicy: resolved.scrollPolicy
    )
    if let onDisappear = resolved.onDisappear {
      var lifecycle = node.lifecycle ?? NodeLifecycleSpec()
      lifecycle.onDisappearHandlers.append(onDisappear)
      node.lifecycle = lifecycle
    }
    return [node]
  }
}

extension NativeSurfaceView {
  private struct ResolvedSource {
    let surfaceID: NativeSurfaceID
    let semanticRole: SemanticRole
    let semanticLabel: String
    let semanticValue: String?
    let diagnosticTitle: String
    let diagnosticLabel: String
    let resolveDriverAndHandle:
      @AppActor () -> (driver: any NativeSurfaceDriver, handle: EmbeddedSurfaceHandle)?
    let snapshot: NativeSurfaceSnapshot?
    let diagnosticError: String?
    let onPollEvents: (@AppActor () -> Void)?
    let onDisappear: (@AppActor () -> Void)?
    var scrollPolicy: NativeSurfaceScrollPassthroughPolicy = .none
  }

  @AppActor
  private func resolveSource(
    at statePath: StructuralPath,
    in session: inout LoweringSession
  ) -> ResolvedSource {
    let defaultDiagnostic = semanticLabel.isEmpty ? "Native Surface Unavailable" : semanticLabel
    switch session.isSnapshot ? source.snapshotSource : source {
    case .placeholder(let explicitID, let snapshot):
      let id: NativeSurfaceID
      if let explicitID {
        id = explicitID
      } else {
        let box = NativeSurfaceLifecycleHelpers.retainStateObject(
          at: statePath, in: &session
        ) { NativeSurfaceIdentityBox() }
        id = box.surfaceID
      }
      return ResolvedSource(
        surfaceID: id,
        semanticRole: semanticRole,
        semanticLabel: semanticLabel,
        semanticValue: semanticValue,
        diagnosticTitle: defaultDiagnostic,
        diagnosticLabel: defaultDiagnostic,
        resolveDriverAndHandle: { nil },
        snapshot: snapshot,
        diagnosticError: nil,
        onPollEvents: nil,
        onDisappear: nil
      )

    case .representable(let mount):
      let controller = NativeSurfaceLifecycleHelpers.retainStateObject(
        at: statePath, in: &session
      ) { RepresentableSurfaceController() }
      if session.isCommit {
        mount(
          controller, session.environment, session.cache.nativeSurfaceParentWindow,
          session.cache.nativeSurfaceReconciler, session.nativeSurfaceWake()
        )
      }
      return ResolvedSource(
        surfaceID: controller.surfaceID,
        semanticRole: semanticRole,
        semanticLabel: semanticLabel,
        semanticValue: semanticValue,
        diagnosticTitle: defaultDiagnostic,
        diagnosticLabel: defaultDiagnostic,
        resolveDriverAndHandle: { [weak controller] in
          guard let controller, let driver = controller.driver, controller.handle.isValid else {
            return nil
          }
          return (driver, controller.handle)
        },
        snapshot: nil,
        diagnosticError: controller.lastError?.description,
        onPollEvents: nil,
        onDisappear: { [weak controller] in
          controller?.dismantleIfNeeded()
        }, scrollPolicy: controller.scrollPolicy
      )

    case .managedDelegate(let resolve):
      let spec = resolve(statePath, &session)
      return ResolvedSource(
        surfaceID: spec.surfaceID,
        semanticRole: spec.semanticRole,
        semanticLabel: spec.semanticLabel,
        semanticValue: spec.semanticValue,
        diagnosticTitle: spec.diagnosticTitle,
        diagnosticLabel: spec.diagnosticLabel,
        resolveDriverAndHandle: spec.resolveDriverAndHandle,
        snapshot: nil,
        diagnosticError: spec.diagnosticError,
        onPollEvents: spec.onPollEvents,
        onDisappear: spec.onDisappear
      )
    }
  }

  private static func makeBasePatch(
    overlay: StylePatch?,
    depth: Int,
    parentAxis: Axis?,
    cornerRadius: Float,
    role: SemanticRole,
    label: String,
    value: String?
  ) -> StylePatch {
    var base = ShapeLayoutHelper.basePatch(overlay: overlay, depth: depth)
    let hasW = overlay?.assigned.contains(.width) == true
    let hasH = overlay?.assigned.contains(.height) == true
    if depth > 0 {
      if !hasW && hasH && parentAxis != .horizontal {
        base.layout.width = .percent(1.0)
        base.layout.alignSelf = .stretch
      } else if hasW && !hasH && parentAxis == .horizontal {
        base.layout.height = .percent(1.0)
        base.layout.alignSelf = .stretch
      }
    }
    base.visual.background = .clear
    if cornerRadius > 0 {
      base.visual.cornerRadii = SIMD4(repeating: cornerRadius)
      base.visual.clipToBounds = true
    }
    base.role = role
    if !label.isEmpty { base.label = label }
    if let value { base.value = value }
    return base
  }
}

extension LoweringSession {
  @AppActor
  fileprivate func nativeSurfaceWake() -> @Sendable () -> Void {
    let tracker = cache.tracker
    let ownerSlot = activeSubtreeSlotStack.last
    return { [weak tracker] in
      if let ownerSlot { tracker?.markSlotDirtyUnchecked(ownerSlot) }
      tracker?.markRootDirty()
    }
  }
}
