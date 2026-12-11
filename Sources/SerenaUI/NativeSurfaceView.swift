public import SerenaA11y
public import SerenaCore
public import SerenaGPU
public import SerenaHost
internal import SerenaLayout
public import SerenaRuntime

/// Contextual parameters passed to `NativeSurfaceRepresentable` lifecycle callbacks.
public struct NativeSurfaceContext: Sendable {
  public let surfaceID: NativeSurfaceID
  public let parentWindow: NativeSurfaceHandle?
  public let environment: EnvironmentValues
  public let driver: any NativeSurfaceDriver

  public init(
    surfaceID: NativeSurfaceID,
    parentWindow: NativeSurfaceHandle?,
    environment: EnvironmentValues,
    driver: any NativeSurfaceDriver
  ) {
    self.surfaceID = surfaceID
    self.parentWindow = parentWindow
    self.environment = environment
    self.driver = driver
  }
}

/// Extensible escape hatch for hosting custom OS-provided child surfaces (maps, PDF viewers,
/// media players, or platform controls) inside a Serena layout rectangle without polluting
/// `SerenaUI` with platform UI toolkit imports.
public protocol NativeSurfaceRepresentable: View {
  associatedtype Coordinator = Void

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
        NativeSurfaceReconciler?
      ) -> Void
  )
  case managed(
    surfaceID: NativeSurfaceID,
    resolveDriverAndHandle:
      @AppActor () -> (driver: any NativeSurfaceDriver, handle: EmbeddedSurfaceHandle)?,
    snapshot: NativeSurfaceSnapshot?,
    onPollEvents: (@AppActor () -> Void)?,
    onDisappear: (@AppActor () -> Void)?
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
  public let provenance: SourceProvenance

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
    self.source = .representable { controller, env, parentWindow, reconciler in
      controller.mount(
        representable,
        environment: env,
        parentWindow: parentWindow,
        reconciler: reconciler
      )
    }
  }

  internal init(
    managedSurfaceID: NativeSurfaceID,
    cornerRadius: Float = 0,
    semanticRole: SemanticRole,
    semanticLabel: String,
    semanticValue: String?,
    snapshot: NativeSurfaceSnapshot? = nil,
    resolveDriverAndHandle:
      @escaping @AppActor () -> (driver: any NativeSurfaceDriver, handle: EmbeddedSurfaceHandle)?,
    onPlacementChange: (@AppActor (NativeSurfacePlacement) -> Void)? = nil,
    onPollEvents: (@AppActor () -> Void)? = nil,
    onDisappear: (@AppActor () -> Void)? = nil,
    provenance: SourceProvenance
  ) {
    self.cornerRadius = (cornerRadius.isFinite && cornerRadius > 0) ? cornerRadius : 0
    self.semanticRole = semanticRole
    self.semanticLabel = semanticLabel
    self.semanticValue = semanticValue
    self.onPlacementChange = onPlacementChange
    self.provenance = provenance
    self.source = .managed(
      surfaceID: managedSurfaceID,
      resolveDriverAndHandle: resolveDriverAndHandle,
      snapshot: snapshot,
      onPollEvents: onPollEvents,
      onDisappear: onDisappear
    )
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = Self.makeBasePatch(
      overlay: overlayPatch,
      depth: session.containerDepth,
      parentAxis: session.parentStackAxis,
      cornerRadius: cornerRadius,
      role: semanticRole,
      label: semanticLabel,
      value: semanticValue
    )
    let resolvedMerged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: resolvedMerged.id)
    let statePath = nodePath.child(tag: 0x5E, value: 0)

    let resolved = resolveSource(at: statePath, in: &session)
    if let diagnostic = resolved.diagnosticError {
      return NativeSurfaceLifecycleHelpers.lowerDiagnosticErrorCard(
        title: semanticLabel.isEmpty ? "Native Surface Unavailable" : semanticLabel,
        message: diagnostic,
        role: semanticRole,
        semanticLabel: semanticLabel.isEmpty ? "Native Surface Unavailable" : semanticLabel,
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
      onPollEvents: resolved.onPollEvents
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
    let resolveDriverAndHandle:
      @AppActor () -> (driver: any NativeSurfaceDriver, handle: EmbeddedSurfaceHandle)?
    let snapshot: NativeSurfaceSnapshot?
    let diagnosticError: String?
    let onPollEvents: (@AppActor () -> Void)?
    let onDisappear: (@AppActor () -> Void)?
  }

  @AppActor
  private func resolveSource(
    at statePath: StructuralPath,
    in session: inout LoweringSession
  ) -> ResolvedSource {
    switch source {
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
          controller,
          session.environment,
          session.cache.nativeSurfaceParentWindow,
          session.cache.nativeSurfaceReconciler
        )
      }
      return ResolvedSource(
        surfaceID: controller.surfaceID,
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
        }
      )

    case .managed(
      let surfaceID, let resolveDriverAndHandle, let snapshot, let onPollEvents, let onDisappear
    ):
      return ResolvedSource(
        surfaceID: surfaceID,
        resolveDriverAndHandle: resolveDriverAndHandle,
        snapshot: snapshot,
        diagnosticError: nil,
        onPollEvents: onPollEvents,
        onDisappear: onDisappear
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
