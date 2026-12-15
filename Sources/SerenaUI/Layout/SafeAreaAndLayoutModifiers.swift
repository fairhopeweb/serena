private import SerenaA11y
package import SerenaCore
private import SerenaLayout
internal import SerenaRuntime

// MARK: - SafeAreaRegions, VerticalEdge, HorizontalEdge, & ContentMarginPlacement

/// Regions that can be excluded from safe-area inset handling via `.ignoresSafeArea(_:edges:)`.
@frozen
public struct SafeAreaRegions: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt8

  @inlinable
  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let container = Self(rawValue: 1 << 0)
  public static let keyboard = Self(rawValue: 1 << 1)
  public static let all: Self = [.container, .keyboard]
}

/// Top or bottom vertical edge for `.safeAreaInset(edge:alignment:spacing:content:)`.
@frozen
public enum VerticalEdge: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case top = 0
  case bottom = 1
}

// MARK: - SafeAreaInsetView

/// Frame-0 `DisplayMode.custom` container placing an inset bar along a vertical or horizontal edge.
package struct SafeAreaInsetView<Content: View, InsetContent: View>: PrimitiveView, ViewLowerable {
  internal enum Placement {
    case vertical(VerticalEdge, HorizontalAlignment)
    case horizontal(HorizontalEdge, VerticalAlignment)
  }

  internal let placement: Placement
  package let spacing: Float?
  package let content: Content
  package let insetContent: InsetContent
  package let provenance: SourceProvenance

  internal init(
    placement: Placement,
    spacing: Float?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    content: Content,
    @ViewBuilder insetContent: () -> InsetContent
  ) {
    self.placement = placement
    self.spacing = spacing.flatMap { $0.isFinite ? max($0, 0) : nil }
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
    self.insetContent = insetContent()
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
    let isRoot = session.containerDepth == 0
    let hasDefiniteH = merged.layout.height != .auto

    let (mainContent, insetChild) = session.withParentStackAxis(nil) {
      s -> (LoweredNode, LoweredNode) in
      s.withContainerDepth { s in
        let mainNodes = s.lowerView(
          content, path: nodePath.child(tag: 0x36, value: 0), overlayPatch: nil)
        let insetNodes = s.lowerView(
          insetContent, path: nodePath.child(tag: 0x36, value: 1), overlayPatch: nil)
        return (
          Self.singleNode(
            from: mainNodes, path: nodePath.child(tag: 0x36, value: 2), provenance: provenance,
            session: s),
          Self.singleNode(
            from: insetNodes, path: nodePath.child(tag: 0x36, value: 3), provenance: provenance,
            session: s)
        )
      }
    }

    var mainChild = mainContent
    let overlaysScroll = overlayScrollView(
      in: &mainChild, insetID: insetChild.descriptor.id, wrapper: nodePath.nodeID, session: session
    )
    let gap = spacing ?? 0
    let solver = Self.makeSolver(
      placement: placement,
      gap: gap, overlaysScroll: overlaysScroll,
      isRoot: isRoot,
      hasDefiniteH: hasDefiniteH
    )
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        customLayout: solver,
        provenance: provenance,
        children: [mainChild, insetChild]
      )
    ]
  }

  @AppActor
  private static func singleNode(
    from nodes: [LoweredNode],
    path: StructuralPath,
    provenance: SourceProvenance,
    session: LoweringSession
  ) -> LoweredNode {
    if nodes.count == 1 { return nodes[0] }
    var p = StylePatch()
    p.layout.display = .flex
    p.layout.direction = .column
    p.role = .group
    return session.makeContainerNode(path: path, patch: p, provenance: provenance, children: nodes)
  }

  private static func makeSolver(
    placement: Placement,
    gap: Float, overlaysScroll: Bool,
    isRoot: Bool,
    hasDefiniteH: Bool
  ) -> CustomLayoutBox {
    var key: UInt64 = 0x5AFE_1E57_0000_0000 ^ UInt64(gap.bitPattern)
    switch placement {
    case .vertical(let e, let a): key ^= (UInt64(e.rawValue) << 33) | (UInt64(a.rawValue) << 36)
    case .horizontal(let e, let a):
      key ^= (1 << 32) | (UInt64(e.rawValue) << 33) | (UInt64(a.rawValue) << 36)
    }
    if overlaysScroll { key ^= 1 << 42 }
    if isRoot { key ^= 1 << 40 }
    if hasDefiniteH { key ^= 1 << 41 }
    return CustomLayoutBox(cacheKey: key) { _, availW, availH, driver in
      guard let mainID = driver.childID(at: 0), let insetID = driver.childID(at: 1) else {
        return .zero
      }
      switch placement {
      case .vertical(let edge, let hAlign):
        return solveVertical(
          edge: edge, hAlign: hAlign, gap: gap, overlaysScroll: overlaysScroll, isRoot: isRoot,
          hasDefiniteH: hasDefiniteH,
          mainID: mainID, insetID: insetID, availW: availW, availH: availH, driver: &driver
        )
      case .horizontal(let edge, let vAlign):
        return solveHorizontal(
          edge: edge, vAlign: vAlign, gap: gap, overlaysScroll: overlaysScroll, isRoot: isRoot,
          hasDefiniteH: hasDefiniteH,
          mainID: mainID, insetID: insetID, availW: availW, availH: availH, driver: &driver
        )
      }
    }
  }

  private static func solveVertical(
    edge: VerticalEdge,
    hAlign: HorizontalAlignment,
    gap: Float, overlaysScroll: Bool,
    isRoot: Bool,
    hasDefiniteH: Bool,
    mainID: LayoutNodeID,
    insetID: LayoutNodeID,
    availW: AvailableSpace,
    availH: AvailableSpace,
    driver: inout CustomLayoutDriver
  ) -> LeafMeasurement {
    let insetM = driver.measureChild(insetID, availableWidth: availW, availableHeight: .maxContent)
    let insetH = insetM.size.y
    let effectiveGap = insetH > 0 ? gap : 0
    let consumed = overlaysScroll ? 0 : insetH + effectiveGap
    let mainAvailH = availH.subtracting(consumed)
    let mainM = driver.measureChild(mainID, availableWidth: availW, availableHeight: mainAvailH)
    let naturalW = max(mainM.size.x, insetM.size.x)
    let naturalH = (overlaysScroll ? availH.definiteValue : nil) ?? (mainM.size.y + consumed)

    if driver.isPerformingLayout {
      let boxW = availW.definiteValue ?? naturalW
      let boxH =
        (isRoot && !hasDefiniteH && !overlaysScroll) ? naturalH : (availH.definiteValue ?? naturalH)
      let mainH = max(0, boxH - consumed)
      let isRTL = driver.layoutDirection.isRTL
      let insetLogicalX: Float =
        switch hAlign {
        case .leading: 0
        case .center: (boxW - insetM.size.x) * 0.5
        case .trailing: boxW - insetM.size.x
        }
      let insetX = isRTL ? (boxW - insetLogicalX - insetM.size.x) : insetLogicalX
      if edge == .top {
        driver.placeChild(insetID, x: insetX, y: 0, width: insetM.size.x, height: insetH)
        driver.placeChild(mainID, x: 0, y: consumed, width: boxW, height: mainH)
      } else {
        driver.placeChild(mainID, x: 0, y: 0, width: boxW, height: mainH)
        driver.placeChild(
          insetID, x: insetX, y: boxH - insetH, width: insetM.size.x, height: insetH
        )
      }
    }
    return LeafMeasurement(size: SIMD2(naturalW, naturalH))
  }

  private static func solveHorizontal(
    edge: HorizontalEdge,
    vAlign: VerticalAlignment,
    gap: Float, overlaysScroll: Bool,
    isRoot: Bool,
    hasDefiniteH: Bool,
    mainID: LayoutNodeID,
    insetID: LayoutNodeID,
    availW: AvailableSpace,
    availH: AvailableSpace,
    driver: inout CustomLayoutDriver
  ) -> LeafMeasurement {
    let insetM = driver.measureChild(insetID, availableWidth: .maxContent, availableHeight: availH)
    let insetW = insetM.size.x
    let effectiveGap = insetW > 0 ? gap : 0
    let consumed = overlaysScroll ? 0 : insetW + effectiveGap
    let mainAvailW = availW.subtracting(consumed)
    let mainM = driver.measureChild(mainID, availableWidth: mainAvailW, availableHeight: availH)
    let naturalW = (overlaysScroll ? availW.definiteValue : nil) ?? (mainM.size.x + consumed)
    let naturalH = max(mainM.size.y, insetM.size.y)

    if driver.isPerformingLayout {
      let boxW = availW.definiteValue ?? naturalW
      let boxH =
        (isRoot && !hasDefiniteH && !overlaysScroll) ? naturalH : (availH.definiteValue ?? naturalH)
      let mainW = max(0, boxW - consumed)
      let insetY: Float =
        switch vAlign {
        case .top, .firstTextBaseline: 0
        case .center: (boxH - insetM.size.y) * 0.5
        case .bottom, .lastTextBaseline: boxH - insetM.size.y
        }
      let placeLeft =
        driver.layoutDirection.isRTL ? (edge == .trailing) : (edge == .leading)
      if placeLeft {
        driver.placeChild(insetID, x: 0, y: insetY, width: insetW, height: insetM.size.y)
        driver.placeChild(mainID, x: consumed, y: 0, width: mainW, height: boxH)
      } else {
        driver.placeChild(mainID, x: 0, y: 0, width: mainW, height: boxH)
        driver.placeChild(
          insetID, x: boxW - insetW, y: insetY, width: insetW, height: insetM.size.y
        )
      }
    }
    return LeafMeasurement(size: SIMD2(naturalW, naturalH))
  }
}

// MARK: - IgnoresSafeAreaView

/// Clears specified `EnvironmentValues.safeAreaInsets` edges and expands back into consumed
/// ancestor safe-area padding when nested inside `.safeAreaPadding(...)`.
package struct IgnoresSafeAreaView<Content: View>: PrimitiveView, ViewLowerable {
  package let regions: SafeAreaRegions
  package let edges: Edge.Set
  package let content: Content
  package let provenance: SourceProvenance

  package init(
    regions: SafeAreaRegions,
    edges: Edge.Set,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.regions = regions
    self.edges = edges
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    guard !regions.isEmpty && !edges.isEmpty && regions.contains(.container) else {
      return session.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    let currentSafe = EnvironmentValues.sanitizeInsets(session.environment.safeAreaInsets)
    let nextSafe = EdgeInsets(
      top: edges.contains(.top) ? 0 : currentSafe.top,
      leading: edges.contains(.leading) ? 0 : currentSafe.leading,
      bottom: edges.contains(.bottom) ? 0 : currentSafe.bottom,
      trailing: edges.contains(.trailing) ? 0 : currentSafe.trailing
    )
    let consumed = session.consumedSafeAreaInsets
    let expandTop = edges.contains(.top) ? consumed.top : 0
    let expandLeading = edges.contains(.leading) ? consumed.leading : 0
    let expandBottom = edges.contains(.bottom) ? consumed.bottom : 0
    let expandTrailing = edges.contains(.trailing) ? consumed.trailing : 0

    let savedConsumed = session.consumedSafeAreaInsets
    session.consumedSafeAreaInsets = EdgeInsets(
      top: edges.contains(.top) ? 0 : consumed.top,
      leading: edges.contains(.leading) ? 0 : consumed.leading,
      bottom: edges.contains(.bottom) ? 0 : consumed.bottom,
      trailing: edges.contains(.trailing) ? 0 : consumed.trailing
    )
    defer { session.consumedSafeAreaInsets = savedConsumed }

    var scopedEnv = session.environment
    scopedEnv.safeAreaInsets = nextSafe
    var nodes = session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [.safeAreaInsets],
      apply: { $0.safeAreaInsets = nextSafe },
      body: { s in
        s.lowerView(content, path: path, overlayPatch: overlayPatch)
      }
    )
    if expandTop > 0 || expandLeading > 0 || expandBottom > 0 || expandTrailing > 0 {
      for idx in nodes.indices {
        let m = nodes[idx].descriptor.style.margin
        nodes[idx].descriptor.style.margin = EdgeInsets(
          top: (m.top.isFinite ? m.top : 0) - expandTop,
          leading: (m.leading.isFinite ? m.leading : 0) - expandLeading,
          bottom: (m.bottom.isFinite ? m.bottom : 0) - expandBottom,
          trailing: (m.trailing.isFinite ? m.trailing : 0) - expandTrailing
        )
      }
    }
    return nodes
  }
}

// MARK: - View Modifiers

extension View {
  /// Places `content` along `edge` (`.top` or `.bottom`) while reducing this view's available
  /// height accordingly on Frame 0.
  public func safeAreaInset<InsetContent: View>(
    edge: VerticalEdge,
    alignment: HorizontalAlignment = .center,
    spacing: Float? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> InsetContent
  ) -> some View {
    SafeAreaInsetView(
      placement: .vertical(edge, alignment),
      spacing: spacing,
      fileID: fileID,
      line: line,
      column: column,
      content: self,
      insetContent: content
    )
  }

  /// Places `content` along `edge` (`.leading` or `.trailing`, RTL-aware) while reducing this
  /// view's available width accordingly on Frame 0.
  public func safeAreaInset<InsetContent: View>(
    edge: HorizontalEdge,
    alignment: VerticalAlignment = .center,
    spacing: Float? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> InsetContent
  ) -> some View {
    SafeAreaInsetView(
      placement: .horizontal(edge, alignment),
      spacing: spacing,
      fileID: fileID,
      line: line,
      column: column,
      content: self,
      insetContent: content
    )
  }

  /// Excludes `edges` from active safe-area insets for `regions` in this subtree.
  public func ignoresSafeArea(
    _ regions: SafeAreaRegions = .all,
    edges: Edge.Set = .all,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    IgnoresSafeAreaView(
      regions: regions,
      edges: edges,
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }
}
