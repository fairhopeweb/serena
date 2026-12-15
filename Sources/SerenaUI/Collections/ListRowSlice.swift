internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

extension View {
  /// Reserves the final height of a folding row while its contents animate independently.
  public func reportedIntrinsicHeight(_ height: Float) -> StyledView {
    updatingStyle(forceBarrier: true) { patch in
      patch.layout.height = .points(height.isFinite ? max(0, height) : 0)
      patch.assigned.insert(.height)
    }
  }
}

extension LazyStackHelpers {
  internal static func finishRows(
    _ nodes: [LoweredNode],
    path: StructuralPath,
    controller: ListController,
    range: Range<Int>,
    data: ListRowSource?,
    flow: Bool,
    session: LoweringSession,
    horizontal: Bool = false
  ) -> [LoweredNode] {
    if session.isCommit {
      let bucket = session.scrollHost
      if !horizontal {
        let measured = flow ? zip(nodes, range).map { ($0.descriptor.id, $1) } : []
        bucket.autoMeasureLists[path.nodeID] = (controller, measured)
      }
      let provider: (@AppActor (Int) -> AnyHashable)?
      if let data {
        provider = { index in data.key(index) }
      } else {
        provider = nil
      }
      bucket.recordVirtualListIdentity(
        id: path.nodeID, count: controller.count, range: range,
        keyProvider: provider, children: nodes
      )
    }
    guard flow, !nodes.isEmpty else { return nodes }
    let origin = controller.index.offset(of: range.lowerBound) - controller.currentOffset
    let style = CompactStyle(
      direction: .column, position: .absolute,
      insets: PositionInsets(top: Float(origin + controller.contentOrigin), right: 0, left: 0),
      rowGap: Float(controller.index.spacing), flexShrink: 0
    )
    let slice = session.makeContainerNode(
      path: path.child(tag: 0x22, value: UInt64.max), patch: StylePatch(layout: style),
      provenance: SourceProvenance(), children: nodes
    )
    return [slice]
  }
}
