private import Observation
private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - NavigationSplitViewStyle & SplitColumnWidthSpec

/// Layout and prominence policy for `NavigationSplitView`, read via
/// `@Environment(\.navigationSplitViewStyle)`.
@frozen
public enum NavigationSplitViewStyle:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case automatic = 0
  case balanced = 1
  case prominentDetail = 2
}

internal struct NavigationSplitViewStyleKey: EnvironmentKey {
  internal static let defaultValue: NavigationSplitViewStyle = .automatic
}

extension EnvironmentValues {
  /// Presentation style applied to descendant `NavigationSplitView` containers.
  public var navigationSplitViewStyle: NavigationSplitViewStyle {
    get { self[NavigationSplitViewStyleKey.self] }
    set { self[NavigationSplitViewStyleKey.self] = newValue }
  }
}

/// Point-based width constraints (`min`, `ideal`, `max`) for a `NavigationSplitView` column.
@frozen
public struct SplitColumnWidthSpec: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var min: Float?
  public var ideal: Float
  public var max: Float?

  public init(min: Float? = nil, ideal: Float, max: Float? = nil) {
    let safeIdeal = ideal.isFinite ? Swift.max(ideal, 0) : 220
    let safeMin = min.flatMap { $0.isFinite ? Swift.max($0, 0) : nil }
    let safeMax = max.flatMap { $0.isFinite ? Swift.max($0, 0) : nil }
    if let lo = safeMin, let hi = safeMax, hi < lo {
      self.min = lo
      self.max = lo
      self.ideal = lo
    } else {
      self.min = safeMin
      self.max = safeMax
      var clampedIdeal = safeIdeal
      if let lo = safeMin { clampedIdeal = Swift.max(clampedIdeal, lo) }
      if let hi = safeMax { clampedIdeal = Swift.min(clampedIdeal, hi) }
      self.ideal = clampedIdeal
    }
  }

  internal func resolvedBounds(defaultMin: Float, defaultMax: Float) -> (
    min: Float, ideal: Float, max: Float
  ) {
    let lo: Float
    let hi: Float
    switch (min, max) {
    case (let explicitMin?, let explicitMax?):
      lo = explicitMin
      hi = Swift.max(explicitMin, explicitMax)
    case (let explicitMin?, nil):
      lo = explicitMin
      hi = Swift.max(defaultMax, explicitMin, ideal)
    case (nil, let explicitMax?):
      hi = explicitMax
      lo = Swift.min(defaultMin, explicitMax, ideal)
    case (nil, nil):
      lo = Swift.min(defaultMin, ideal)
      hi = Swift.max(defaultMax, ideal)
    }
    let clampedIdeal = Swift.min(Swift.max(ideal, lo), hi)
    return (lo, clampedIdeal, hi)
  }
}

internal struct SplitColumnWidthPreferenceKey: PreferenceKey {
  internal static let defaultValue: SplitColumnWidthSpec? = nil

  internal static func reduce(
    value: inout SplitColumnWidthSpec?,
    nextValue: () -> SplitColumnWidthSpec?
  ) {
    if let next = nextValue() {
      value = next
    }
  }
}

internal struct SplitColumnWidthModifierView<Content: View>: PrimitiveView, ViewLowerable {
  let content: Content
  let spec: SplitColumnWidthSpec

  @AppActor
  func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    session.collectedPreferences.replace(SplitColumnWidthPreferenceKey.self, value: spec)
    return nodes
  }
}

extension View {
  /// Configures the column presentation style for descendant `NavigationSplitView` containers.
  public func navigationSplitViewStyle(_ style: NavigationSplitViewStyle) -> some View {
    environment(\.navigationSplitViewStyle, style)
  }

  /// Constrains an enclosing `NavigationSplitView` column to a fixed width in logical points.
  public func navigationSplitViewColumnWidth(_ width: Float) -> some View {
    let safe = width.isFinite ? Swift.max(width, 0) : 220
    return SplitColumnWidthModifierView(
      content: self,
      spec: SplitColumnWidthSpec(min: safe, ideal: safe, max: safe)
    )
  }

  /// Constrains an enclosing `NavigationSplitView` column to point-based `[min, max]` drag bounds
  /// starting at `ideal` points.
  public func navigationSplitViewColumnWidth(
    min: Float? = nil,
    ideal: Float,
    max: Float? = nil
  ) -> some View {
    SplitColumnWidthModifierView(
      content: self,
      spec: SplitColumnWidthSpec(min: min, ideal: ideal, max: max)
    )
  }
}

// MARK: - Viewport Clamping Math

internal struct ResolvedSplitColumnMetrics {
  let sidebarWidth: Float
  let contentWidth: Float
  let sidebarDragMin: Float
  let sidebarDragMax: Float
  let contentDragMin: Float
  let contentDragMax: Float
}

internal enum SplitColumnViewportMath {
  private static let preferredMinDetailWidth: Float = 120.0

  internal static func resolve(
    viewportWidth: Float,
    sidebar: (min: Float, max: Float, desired: Float)?,
    content: (min: Float, max: Float, desired: Float)?
  ) -> ResolvedSplitColumnMetrics {
    let safeViewport = viewportWidth.isFinite ? max(viewportWidth, 0) : 800
    let dividerCount = (sidebar != nil ? 1 : 0) + (content != nil ? 1 : 0)
    let usable = max(safeViewport - Float(dividerCount), 0)
    let detailFloor = min(preferredMinDetailWidth, usable * 0.25)
    let columnsBudget = max(usable - detailFloor, 0)

    let (sbRendered, ctRendered) = fitColumns(
      budget: columnsBudget,
      sidebar: sidebar,
      content: content
    )

    let sbDragMax: Float
    let sbDragMin: Float
    if let sb = sidebar {
      let availForSB = max(usable - ctRendered - detailFloor, 0)
      let rawMax = min(sb.max, availForSB)
      sbDragMax = max(rawMax, 0)
      sbDragMin = min(sb.min, sbDragMax)
    } else {
      sbDragMin = 0
      sbDragMax = 0
    }

    let ctDragMax: Float
    let ctDragMin: Float
    if let ct = content {
      let availForCT = max(usable - sbRendered - detailFloor, 0)
      let rawMax = min(ct.max, availForCT)
      ctDragMax = max(rawMax, 0)
      ctDragMin = min(ct.min, ctDragMax)
    } else {
      ctDragMin = 0
      ctDragMax = 0
    }

    return ResolvedSplitColumnMetrics(
      sidebarWidth: sbRendered,
      contentWidth: ctRendered,
      sidebarDragMin: sbDragMin,
      sidebarDragMax: sbDragMax,
      contentDragMin: ctDragMin,
      contentDragMax: ctDragMax
    )
  }

  private static func fitColumns(
    budget: Float,
    sidebar: (min: Float, max: Float, desired: Float)?,
    content: (min: Float, max: Float, desired: Float)?
  ) -> (Float, Float) {
    let sbDesired = sidebar.map { max($0.desired, 0) } ?? 0
    let ctDesired = content.map { max($0.desired, 0) } ?? 0
    let totalDesired = sbDesired + ctDesired
    guard totalDesired > budget else {
      return (sbDesired, ctDesired)
    }
    let sbMin = sidebar.map { min(max($0.min, 0), sbDesired) } ?? 0
    let ctMin = content.map { min(max($0.min, 0), ctDesired) } ?? 0
    let totalMin = sbMin + ctMin
    if totalMin <= budget {
      let excessBudget = max(budget - totalMin, 0)
      let totalSlack = max(totalDesired - totalMin, 1e-6)
      let scale = min(max(excessBudget / totalSlack, 0), 1)
      let sbOut = sidebar != nil ? (sbMin + (sbDesired - sbMin) * scale) : 0
      let ctOut = content != nil ? (ctMin + (ctDesired - ctMin) * scale) : 0
      return (sbOut, ctOut)
    }
    guard totalMin > 0 else { return (0, 0) }
    let scale = max(budget, 0) / totalMin
    return (
      sidebar != nil ? sbMin * scale : 0,
      content != nil ? ctMin * scale : 0
    )
  }
}

// MARK: - Retained Split Column Width State & Interactive Divider

@AppActor
@Observable
internal final class SplitViewColumnState {
  var internalVisibility: NavigationSplitViewVisibility = .automatic
  var draggedSidebarWidth: Float?
  var draggedContentWidth: Float?
  @ObservationIgnored var sidebarDragStartX: Float?
  @ObservationIgnored var sidebarDragOriginWidth: Float = 0
  @ObservationIgnored var contentDragStartX: Float?
  @ObservationIgnored var contentDragOriginWidth: Float = 0

  func resetDrag() {
    sidebarDragStartX = nil
    contentDragStartX = nil
  }
}

/// Interactive 1 pt visual hairline centered inside an 8 pt invisible hit slop with
/// `.cursor(.colResize)` and point-clamped drag tracking.
internal enum SplitColumnDivider {
  internal static let hitSlopWidth: Float = 8.0
  internal static let hitSlopLeadingOffset: Float = -3.5

  @AppActor
  internal static func lower(
    id: String,
    currentWidth: Float,
    minWidth: Float,
    maxWidth: Float,
    layoutDirection: LayoutDirection,
    onDragStart: @escaping @AppActor (Float, Float) -> Void,
    onDragMove: @escaping @AppActor (Float, Float, Float, LayoutDirection) -> Void,
    onDragEnd: @escaping @AppActor () -> Void,
    theme: Theme,
    path: StructuralPath,
    provenance: SourceProvenance,
    in session: LoweringSession
  ) -> LoweredNode {
    var hairlinePatch = StylePatch(role: .generic)
    hairlinePatch.layout.width = .points(1)
    hairlinePatch.layout.height = .percent(1.0)
    hairlinePatch.layout.flexShrink = 0
    hairlinePatch.visual.background = theme.palette.border
    hairlinePatch.visual.allowsHitTesting = false
    hairlinePatch.assigned.formUnion([.width, .height, .flexShrink, .background, .allowsHitTesting])
    let hairlineNode = session.makeLeafNode(
      path: path.child(tag: 0x62, value: 0), patch: hairlinePatch,
      text: nil, provenance: provenance
    )
    let isResizable = maxWidth.isFinite && minWidth.isFinite && maxWidth > minWidth + 0.5
    var children = [hairlineNode]
    if isResizable {
      children.append(
        makeHitSlopNode(
          id: id, currentWidth: currentWidth, minWidth: minWidth, maxWidth: maxWidth,
          layoutDirection: layoutDirection, onDragStart: onDragStart, onDragMove: onDragMove,
          onDragEnd: onDragEnd, path: path.child(tag: 0x62, value: 1),
          provenance: provenance, in: session
        )
      )
    }
    var wrapperPatch = StylePatch(role: .generic)
    wrapperPatch.layout.display = .flex
    wrapperPatch.layout.direction = .column
    wrapperPatch.layout.width = .points(1)
    wrapperPatch.layout.height = .percent(1.0)
    wrapperPatch.layout.alignSelf = .stretch
    wrapperPatch.layout.flexShrink = 0
    wrapperPatch.visual.zIndex = 20
    wrapperPatch.assigned.formUnion([
      .display, .direction, .width, .height, .alignSelf, .flexShrink, .zIndex,
    ])
    return session.makeContainerNode(
      path: path, patch: wrapperPatch, provenance: provenance, children: children
    )
  }

  @AppActor
  private static func makeHitSlopNode(
    id: String,
    currentWidth: Float,
    minWidth: Float,
    maxWidth: Float,
    layoutDirection: LayoutDirection,
    onDragStart: @escaping @AppActor (Float, Float) -> Void,
    onDragMove: @escaping @AppActor (Float, Float, Float, LayoutDirection) -> Void,
    onDragEnd: @escaping @AppActor () -> Void,
    path: StructuralPath,
    provenance: SourceProvenance,
    in session: LoweringSession
  ) -> LoweredNode {
    var hitPatch = StylePatch(role: .separator)
    hitPatch.id = id
    hitPatch.label = "Resize Column"
    hitPatch.layout.position = .absolute
    hitPatch.layout.insets = PositionInsets(top: 0, bottom: 0, left: hitSlopLeadingOffset)
    hitPatch.layout.width = .points(hitSlopWidth)
    hitPatch.visual.contentShapeRect = true
    hitPatch.visual.allowsHitTesting = true
    hitPatch.cursorStyle = .colResize
    hitPatch.focusable = false
    hitPatch.onPointer = { event, _ in
      switch event.phase {
      case .down:
        guard (event.button ?? .primary) == .primary, event.position.x.isFinite else { return }
        onDragStart(event.position.x, currentWidth)
      case .moved:
        if let btn = event.button, btn != .primary { return }
        guard event.position.x.isFinite else { return }
        onDragMove(event.position.x, minWidth, maxWidth, layoutDirection)
      case .up, .cancelled:
        if event.phase == .up, let btn = event.button, btn != .primary { return }
        onDragEnd()
      case .entered, .exited:
        break
      }
    }
    hitPatch.assigned.formUnion([
      .id, .label, .position, .insets, .width, .contentShapeRect, .allowsHitTesting,
      .cursorStyle, .focusable, .onPointer,
    ])
    return session.makeLeafNode(path: path, patch: hitPatch, text: nil, provenance: provenance)
  }
}
