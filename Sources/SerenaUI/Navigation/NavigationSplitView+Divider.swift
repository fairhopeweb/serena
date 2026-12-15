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
  let sidebar = SplitPaneState()
  let content = SplitPaneState()
}

/// The pointer origin and the rendered size at press time stay fixed across drag commits.
@AppActor
@Observable
internal final class SplitPaneState {
  var size: Float?
  @ObservationIgnored private var origin: (position: Float, size: Float)?

  func cancelDrag() { origin = nil }

  func handle(
    _ event: PointerEvent, axis: Axis, reversed: Bool, size: Float, limits: ClosedRange<Float>
  ) {
    let position = axis == .horizontal ? event.position.x : event.position.y
    guard event.phase == .cancelled || (event.button ?? .primary) == .primary else { return }
    switch event.phase {
    case .down:
      guard origin == nil, position.isFinite else { return }
      origin = (position, size)
    case .moved:
      guard let origin else { return }
      let delta = reversed ? origin.position - position : position - origin.position
      guard delta.isFinite else { return }
      self.size = min(max(origin.size + delta, limits.lowerBound), limits.upperBound)
    case .up, .cancelled:
      origin = nil
    case .entered, .exited:
      break
    }
  }
}

/// A one-point separator centered inside an eight-point drag target.
internal enum SplitDivider {
  @AppActor
  internal static func lower(
    id: String, axis: Axis, trailing: Bool = false,
    state: SplitPaneState, size: Float, limits: ClosedRange<Float>,
    path: StructuralPath, provenance: SourceProvenance, in session: LoweringSession
  ) -> LoweredNode {
    let horizontal = axis == .horizontal
    var wrapper = StylePatch(role: .generic)
    wrapper.layout.display = .flex
    wrapper.layout.width = horizontal ? .points(1) : .percent(1)
    wrapper.layout.height = horizontal ? .percent(1) : .points(1)
    wrapper.layout.alignSelf = .stretch
    wrapper.layout.flexShrink = 0
    wrapper.visual.zIndex = 20
    wrapper.visual.background = session.environment.theme.palette.border
    var children: [LoweredNode] = []
    if limits.upperBound > limits.lowerBound {
      var hit = StylePatch(role: .separator, label: horizontal ? "Resize Column" : "Resize Row")
      hit.id = id
      hit.layout.position = .absolute
      if horizontal {
        hit.layout.insets = PositionInsets(top: 0, bottom: 0, left: -3.5)
        hit.layout.width = .points(8)
      } else {
        hit.layout.insets = PositionInsets(top: -3.5, right: 0, left: 0)
        hit.layout.height = .points(8)
      }
      hit.visual.contentShapeRect = true
      hit.cursorStyle = horizontal ? .colResize : .rowResize
      hit.focusable = false
      let reversed =
        horizontal && ((session.environment.layoutDirection == .rightToLeft) != trailing)
      hit.onPointer = { event, _ in
        state.handle(event, axis: axis, reversed: reversed, size: size, limits: limits)
      }
      hit.assigned.formUnion([
        .id, .label, .position, .insets, .width, .height, .contentShapeRect,
        .cursorStyle, .focusable, .onPointer,
      ])
      children.append(
        session.makeLeafNode(path: path.child(0), patch: hit, text: nil, provenance: provenance)
      )
    } else if session.isCommit {
      state.cancelDrag()
    }
    return session.makeContainerNode(
      path: path, patch: wrapper, provenance: provenance, children: children
    )
  }
}
