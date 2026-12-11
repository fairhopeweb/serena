private import SerenaA11y
internal import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

/// Marker for leaf views that paint their own fill, gradient, image, vector primitives, or rule,
/// so outer `.padding(...)` or `.background(...)` modifiers wrap them in a barrier container.
internal protocol PaintedLeafView: View {}

/// Marker for interactive controls that directly read `.foregroundStyle` / `.fontWeight` from
/// their own `overlayPatch` without inheriting container-level foreground colors by default.
internal protocol DirectTextStyleControl: View {}

/// Concrete, non-generic styled view holding one flat `StylePatch` and an optional order barrier.
///
/// Chaining commutative modifiers merges into `stylePatch` in place with zero extra nodes.
/// Order-sensitive boundaries wrap the inner `StyledView` behind `isLayerBarrier = true` while
/// preserving constant `O(1)` static type depth (`StyledView`) and `O(1)` lowering stack depth via
/// iterative barrier unrolling.
public struct StyledView: PrimitiveView, ViewLowerable {
  package var stylePatch: StylePatch
  internal let provenance: SourceProvenance
  internal let wrapped: any View
  internal let isLayerBarrier: Bool

  package init<Content: View>(
    _ content: Content,
    patch: StylePatch = StylePatch(),
    isLayerBarrier: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    if !isLayerBarrier, var existing = content as? StyledView {
      existing.stylePatch.formMerge(with: patch)
      self.stylePatch = existing.stylePatch
      self.provenance = existing.provenance
      self.wrapped = existing.wrapped
      self.isLayerBarrier = existing.isLayerBarrier
    } else {
      self.stylePatch = patch
      self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
      self.wrapped = content
      self.isLayerBarrier = isLayerBarrier
    }
  }

  /// Returns `true` when `view` is a `PaintedLeafView` (or a non-barrier `StyledView` wrapping one)
  /// so outer `.padding`/`.background`/`.gradient` wraps it in a container rather than overwriting
  /// its own painted surface or intrinsic bounds.
  internal static func isUnwrappedPaintedLeaf(_ view: any View) -> Bool {
    var cursor: any View = view
    while let styled = cursor as? StyledView {
      if styled.isLayerBarrier { return false }
      cursor = styled.wrapped
    }
    return cursor is any PaintedLeafView
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    if !(wrapped is StyledView) && !isLayerBarrier {
      return lowerFastSingle(in: &session, path: path, overlayPatch: overlayPatch)
    }
    return lowerChainIteratively(in: &session, path: path, overlayPatch: overlayPatch)
  }

  /// Zero-allocation fast path for a single non-barrier `StyledView` without chained wrappers.
  @AppActor
  private func lowerFastSingle(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let resolvedSelf = Self.resolveDynamicFields(of: stylePatch, in: session)
    let scopedPatch = session.wrapStylePatchCallbacks(
      resolvedSelf,
      with: session.environmentLayer
    )
    let effective = overlayPatch.map { scopedPatch.merged(with: $0) } ?? scopedPatch
    let f = effective.assigned
    let wrapFrame = f.contains(.frameAlignment) && !(wrapped is EmptyView)
    let needsCornerEnv =
      f.contains(.cornerRadii)
      || (f.contains(.padding) && !session.environment.storage.custom.isEmpty
        && session.environment.containerCornerStyle.radii != .zero)
    let needsEnv =
      (f.contains(.disabled) && effective.disabled)
      || f.contains(.focusEffectDisabled)
      || !f.isDisjoint(with: .textEnvironmentGroup)
      || needsCornerEnv
    if !wrapFrame && !needsEnv {
      return session.lowerView(wrapped, path: path, overlayPatch: effective)
    }
    return lowerChainIteratively(in: &session, path: path, overlayPatch: overlayPatch)
  }

  /// Unrolls arbitrarily deep `StyledView` barrier chains in one flat loop using O(1) stack frames.
  @AppActor
  @inline(never)
  private func lowerChainIteratively(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let (chain, cursor) = unrollChain()
    let savedEnv = session.environment
    let savedLayer = session.environmentLayer
    let savedDepth = session.containerDepth
    let savedAxis = session.parentStackAxis
    var state = ChainLoweringState(currentPath: path, pendingOverlay: overlayPatch)
    let isDirectControl = cursor is any DirectTextStyleControl

    for idx in chain.indices {
      processChainItem(
        chain[idx],
        isLast: idx == chain.count - 1,
        cursor: cursor,
        isDirectControl: isDirectControl,
        state: &state,
        session: &session
      )
    }

    let finalOverlay = Self.finalizeCursorOverlay(
      state.pendingOverlay,
      directStyle: state.directControlStyle,
      isDirectControl: isDirectControl
    )
    var lowered: [LoweredNode]
    if state.didScopeEnv {
      lowered = EnvironmentValues.$current.withValue(session.environment) {
        session.lowerView(cursor, path: state.currentPath, overlayPatch: finalOverlay)
      }
    } else {
      lowered = session.lowerView(cursor, path: state.currentPath, overlayPatch: finalOverlay)
    }

    session.containerDepth = savedDepth
    session.parentStackAxis = savedAxis
    if state.didScopeEnv {
      session.accessRecorder?.popShadowedKeys(state.allShadowedKeys)
      session.environment = savedEnv
      session.environmentLayer = savedLayer
    }

    return Self.wrapBarrierFrames(state.barrierFrames, around: &lowered, in: &session)
  }
}
