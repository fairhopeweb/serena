private import SerenaA11y
public import SerenaCore
private import SerenaLayout
internal import SerenaRuntime

/// Adaptive layout container that measures candidate child views in declaration order and renders
/// the first candidate whose intrinsic size fits within the container's available bounds along
/// `axes` (falling back to the last candidate when none fits).
public struct ViewThatFits<Content: View>: PrimitiveView, ViewLowerable {
  public let axes: Axis.Set
  public let content: Content
  public let provenance: SourceProvenance

  public init(
    in axes: Axis.Set = [.horizontal, .vertical],
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.axes = axes
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let base = makeBasePatch(overlayPatch: overlayPatch, session: session)
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)

    let candidates = ViewCandidateExtractor.extract(from: content, basePath: nodePath.child(0))
    guard !candidates.isEmpty else {
      return [
        session.makeContainerNode(
          path: nodePath,
          patch: merged,
          provenance: provenance,
          children: []
        )
      ]
    }

    let bounds = resolveAvailableBounds(
      merged: merged,
      nodeID: nodePath.nodeID,
      session: session
    )
    let winnerIndex = selectFittingCandidateIndex(
      candidates: candidates,
      availableWidth: bounds.innerW,
      availableHeight: bounds.innerH,
      session: session
    )
    let chosenChildren = session.withParentStackAxis(nil) { session in
      session.withContainerDepth { session in
        candidates[winnerIndex].lower(&session, nil)
      }
    }

    var node = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: chosenChildren
    )
    if !axes.isEmpty && bounds.needsConvergenceReport {
      node.geometryReaderReport = GeometryReaderReport(
        reportedRect: LayoutRect(x: 0, y: 0, width: bounds.outerW, height: bounds.outerH),
        coordinateSpaces: [],
        checkedAxes: axes
      )
    }
    return [node]
  }

  @AppActor
  private func makeBasePatch(
    overlayPatch: StylePatch?,
    session: LoweringSession
  ) -> StylePatch {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.alignItems = .start
    base.layout.justifyContent = .start
    base.role = .group

    let hasExplicitW =
      overlayPatch?.assigned.contains(.width) == true && overlayPatch?.layout.width != .auto
    let hasExplicitH =
      overlayPatch?.assigned.contains(.height) == true && overlayPatch?.layout.height != .auto

    if axes.contains(.horizontal) && !hasExplicitW {
      if session.containerDepth == 0 {
        base.layout.width = .percent(1.0)
      } else if session.parentStackAxis == .horizontal {
        base.layout.flexGrow = 1
        base.layout.flexShrink = 1
      } else {
        base.layout.alignSelf = .stretch
      }
    }
    if axes.contains(.vertical) && !hasExplicitH {
      if session.containerDepth == 0 {
        base.layout.height = .percent(1.0)
      } else if session.parentStackAxis == .horizontal {
        base.layout.alignSelf = .stretch
      } else {
        base.layout.flexGrow = 1
        base.layout.flexShrink = 1
      }
    }
    return base
  }

  @AppActor
  private func resolveAvailableBounds(
    merged: StylePatch,
    nodeID: NodeID,
    session: LoweringSession
  ) -> (
    outerW: Float,
    outerH: Float,
    innerW: Float,
    innerH: Float,
    needsConvergenceReport: Bool
  ) {
    let viewport = session.environment.viewportSize
    let prevRect = session.previousLayoutRect(for: nodeID)

    let explicitW: Float?
    if case .points(let pts) = merged.layout.width, pts.isFinite {
      explicitW = max(0, pts)
    } else {
      explicitW = nil
    }
    let explicitH: Float?
    if case .points(let pts) = merged.layout.height, pts.isFinite {
      explicitH = max(0, pts)
    } else {
      explicitH = nil
    }

    let outerW =
      explicitW ?? prevRect?.width ?? merged.layout.width.resolve(against: viewport.x) ?? viewport.x
    let outerH =
      explicitH ?? prevRect?.height ?? merged.layout.height.resolve(against: viewport.y)
      ?? viewport.y

    let style = merged.layout
    let insetH =
      max(0, style.padding.leading) + max(0, style.padding.trailing)
      + max(0, style.border.leading) + max(0, style.border.trailing)
    let insetV =
      max(0, style.padding.top) + max(0, style.padding.bottom)
      + max(0, style.border.top) + max(0, style.border.bottom)

    let needsWReport = axes.contains(.horizontal) && explicitW == nil
    let needsHReport = axes.contains(.vertical) && explicitH == nil
    return (
      outerW: max(0, outerW),
      outerH: max(0, outerH),
      innerW: max(0, outerW - insetH),
      innerH: max(0, outerH - insetV),
      needsConvergenceReport: needsWReport || needsHReport
    )
  }

  @AppActor
  private func selectFittingCandidateIndex(
    candidates: [ExtractedViewCandidate],
    availableWidth: Float,
    availableHeight: Float,
    session: LoweringSession
  ) -> Int {
    guard candidates.count > 1 else { return 0 }
    if axes.isEmpty { return 0 }

    let probeProposal = ProposedViewSize(
      width: axes.contains(.horizontal) ? nil : availableWidth,
      height: axes.contains(.vertical) ? nil : availableHeight
    )
    let epsilon: Float = 1e-3

    for (idx, candidate) in candidates.enumerated() {
      var probeSession = LoweringSession(
        environment: session.environment,
        focusedNodeID: session.focusedNodeID,
        pressedNodeID: session.pressedNodeID,
        cache: session.cache,
        isCommit: false,
        accessRecorder: nil,
        layoutRectLookup: session.layoutRectLookup
      )
      probeSession.containerDepth = session.containerDepth + 1
      probeSession.parentStackAxis = nil

      let probedNodes = candidate.lower(&probeSession, nil)
      let size = SubtreeLayoutMeasurer.measure(
        nodes: probedNodes,
        proposal: probeProposal,
        cache: session.cache
      )
      let fitsH = !axes.contains(.horizontal) || size.x <= availableWidth + epsilon
      let fitsV = !axes.contains(.vertical) || size.y <= availableHeight + epsilon
      if fitsH && fitsV {
        return idx
      }
    }
    return candidates.count - 1
  }
}
