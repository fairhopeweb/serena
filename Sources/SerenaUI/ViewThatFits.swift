private import SerenaA11y
public import SerenaCore
private import SerenaLayout
internal import SerenaRuntime

/// Adaptive layout container that probes candidate child views directly inside `LayoutStore` on
/// Frame 0 and renders the first candidate whose intrinsic size fits within the container's
/// available bounds along `axes` (falling back to the last candidate when none fits).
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
    var base = StylePatch()
    base.layout.display = .custom
    base.role = .group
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

    var candidateNodes: [LoweredNode] = []
    candidateNodes.reserveCapacity(candidates.count)
    session.withParentStackAxis(nil) { s in
      s.withContainerDepth { s in
        for (idx, candidate) in candidates.enumerated() {
          let lowered = candidate.lower(&s, nil)
          guard !lowered.isEmpty else { continue }
          if lowered.count == 1 {
            candidateNodes.append(lowered[0])
          } else {
            var gp = StylePatch()
            gp.layout.display = .flex
            gp.layout.direction = .column
            gp.role = .group
            candidateNodes.append(
              s.makeContainerNode(
                path: nodePath.child(tag: 0x38, value: UInt64(idx)),
                patch: gp,
                provenance: provenance,
                children: lowered
              )
            )
          }
        }
      }
    }

    let checkAxes = axes
    let cacheKey: UInt64 = 0xF175_0000_0000_0000 ^ UInt64(checkAxes.rawValue)
    let customBox = CustomLayoutBox(cacheKey: cacheKey) { containerID, availW, availH, driver in
      Self.solve(
        containerID: containerID,
        axes: checkAxes,
        availW: availW,
        availH: availH,
        driver: &driver
      )
    }

    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        customLayout: customBox,
        provenance: provenance,
        children: candidateNodes
      )
    ]
  }

  private static func fitLimit(for space: AvailableSpace) -> Float? {
    switch space {
    case .definite(let value): value
    case .minContent: 0
    case .maxContent: nil
    }
  }

  @AppActor
  private static func selectCandidate(
    from flowChildren: [LayoutNodeID],
    axes: Axis.Set,
    availW: AvailableSpace,
    availH: AvailableSpace,
    driver: inout CustomLayoutDriver
  ) -> (index: Int, measurement: LeafMeasurement) {
    if axes.isEmpty {
      let m = driver.measureChild(flowChildren[0], availableWidth: availW, availableHeight: availH)
      return (0, m)
    }
    let probeW: AvailableSpace = axes.contains(.horizontal) ? .maxContent : availW
    let probeH: AvailableSpace = axes.contains(.vertical) ? .maxContent : availH
    let limitW = fitLimit(for: availW)
    let limitH = fitLimit(for: availH)
    let epsilon: Float = 1e-3

    for idx in flowChildren.indices {
      let measured = driver.measureChild(
        flowChildren[idx], availableWidth: probeW, availableHeight: probeH
      )
      let fitsH =
        !axes.contains(.horizontal) || (limitW.map { measured.size.x <= $0 + epsilon } ?? true)
      let fitsV =
        !axes.contains(.vertical) || (limitH.map { measured.size.y <= $0 + epsilon } ?? true)
      if fitsH && fitsV {
        return (idx, measured)
      }
    }
    let fallbackIndex = flowChildren.count - 1
    let fallback = driver.measureChild(
      flowChildren[fallbackIndex], availableWidth: availW, availableHeight: availH
    )
    return (fallbackIndex, fallback)
  }

  @AppActor
  private static func solve(
    containerID: NodeID,
    axes: Axis.Set,
    availW: AvailableSpace,
    availH: AvailableSpace,
    driver: inout CustomLayoutDriver
  ) -> LeafMeasurement {
    let totalCount = driver.childCount
    guard totalCount > 0 else { return .zero }

    var flowChildren: [LayoutNodeID] = []
    flowChildren.reserveCapacity(totalCount)
    for idx in 0..<totalCount {
      guard let childID = driver.childID(at: idx),
        let style = driver.style(of: childID),
        style.position != .absolute && style.display != .none
      else { continue }
      flowChildren.append(childID)
    }
    guard !flowChildren.isEmpty else { return .zero }

    let (winnerIndex, winnerMeasurement) = selectCandidate(
      from: flowChildren, axes: axes, availW: availW, availH: availH, driver: &driver
    )
    if driver.isPerformingLayout {
      for idx in flowChildren.indices {
        let childID = flowChildren[idx]
        if idx == winnerIndex {
          driver.placeChild(
            childID, x: 0, y: 0, width: winnerMeasurement.size.x, height: winnerMeasurement.size.y
          )
        } else {
          AppSession.markCustomChildHidden(childID, in: containerID)
        }
      }
    }
    return winnerMeasurement
  }
}
