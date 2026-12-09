private import SerenaA11y
package import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - ContentMarginPlacement

/// Placement target for `.contentMargins(_:_:for:)` inside `ScrollView` and `List`.
@frozen
public enum ContentMarginPlacement:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case automatic = 0
  case scrollContent = 1
  case scrollIndicators = 2
}

internal struct ContentMarginsState: Sendable, Equatable {
  var content: EdgeInsets = .zero
  var indicators: EdgeInsets = .zero
  var hasContent: Bool = false
  var hasIndicators: Bool = false

  internal func applyContentPadding(to patch: inout StylePatch) {
    guard hasContent else { return }
    let cur = patch.layout.padding
    patch.layout.padding = EdgeInsets(
      top: (cur.top.isFinite ? cur.top : 0) + content.top,
      leading: (cur.leading.isFinite ? cur.leading : 0) + content.leading,
      bottom: (cur.bottom.isFinite ? cur.bottom : 0) + content.bottom,
      trailing: (cur.trailing.isFinite ? cur.trailing : 0) + content.trailing
    )
    patch.assigned.insert(.padding)
  }
}

internal struct ContentMarginsEnvironmentKey: EnvironmentKey {
  internal static let defaultValue = ContentMarginsState()
}

extension EnvironmentValues {
  internal var contentMarginsState: ContentMarginsState {
    get { self[ContentMarginsEnvironmentKey.self] }
    set { self[ContentMarginsEnvironmentKey.self] = newValue }
  }
}

// MARK: - ContainerRelativeFrameView

/// Frame-0 `DisplayMode.custom` container sizing its child relative to its enclosing container.
package struct ContainerRelativeFrameView<Content: View>: PrimitiveView, ViewLowerable {
  internal enum SizingRule: Sendable {
    case grid(count: Int, span: Int, spacing: Float)
    case closure(@Sendable (Float, Axis) -> Float)

    func resolve(containerLength: Float, axis: Axis) -> Float {
      let safeLen = containerLength.isFinite ? max(0, containerLength) : 0
      switch self {
      case .grid(let count, let span, let spacing):
        let c = max(1, count)
        let s = max(1, span)
        let gap = spacing.isFinite ? max(0, spacing) : 0
        let avail = max(0, safeLen - gap * Float(c - 1))
        let unit = avail / Float(c)
        return max(0, unit * Float(s) + gap * Float(s - 1))
      case .closure(let fn):
        let val = fn(safeLen, axis)
        return val.isFinite ? max(0, val) : 0
      }
    }
  }

  package let axes: Axis.Set
  package let alignment: Alignment
  internal let rule: SizingRule
  package let content: Content
  package let provenance: SourceProvenance

  internal init(
    axes: Axis.Set,
    alignment: Alignment,
    rule: SizingRule,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.axes = axes
    self.alignment = alignment
    switch rule {
    case .grid(let count, let span, let spacing):
      self.rule = .grid(
        count: max(1, count),
        span: max(1, span),
        spacing: spacing.isFinite ? max(0, spacing) : 0
      )
    case .closure(let fn):
      self.rule = .closure(fn)
    }
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    guard !axes.isEmpty else {
      return session.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    var base = StylePatch()
    base.layout.display = .custom
    if axes.contains(.horizontal) {
      if session.parentStackAxis == .horizontal {
        base.layout.maxWidth = .percent(1.0)
        base.layout.flexShrink = 0
      } else if session.parentStackAxis == nil {
        base.layout.alignSelf = .start
      }
    }
    if axes.contains(.vertical) && session.parentStackAxis == .vertical {
      base.layout.maxHeight = .percent(1.0)
      base.layout.flexShrink = 0
    }
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let isRoot = session.containerDepth == 0
    let fallbackViewport = session.environment.viewportSize

    let lowered = session.withParentStackAxis(nil) { s in
      s.withContainerDepth { s in
        s.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
      }
    }
    let childNodes = Self.wrapSingleChild(
      lowered, path: nodePath.child(tag: 0x37, value: 0), provenance: provenance, session: session
    )
    let solver = Self.makeSolver(
      axes: axes,
      alignment: alignment,
      rule: rule,
      isRoot: isRoot,
      fallbackViewport: fallbackViewport
    )
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        customLayout: solver,
        provenance: provenance,
        children: childNodes
      )
    ]
  }

  @AppActor
  private static func wrapSingleChild(
    _ lowered: [LoweredNode],
    path: StructuralPath,
    provenance: SourceProvenance,
    session: LoweringSession
  ) -> [LoweredNode] {
    if lowered.count <= 1 { return lowered }
    var gp = StylePatch()
    gp.layout.display = .flex
    gp.layout.direction = .column
    gp.role = .group
    return [
      session.makeContainerNode(path: path, patch: gp, provenance: provenance, children: lowered)
    ]
  }

  private static func makeSolver(
    axes: Axis.Set,
    alignment: Alignment,
    rule: SizingRule,
    isRoot: Bool,
    fallbackViewport: SIMD2<Float>
  ) -> CustomLayoutBox {
    let cacheKey: UInt64
    switch rule {
    case .grid(let c, let s, let g):
      var hash: UInt64 = 0xC047_AE00_9E37_79B9
      let mix: (UInt64) -> Void = { word in
        hash ^= word
        hash &*= 1_099_511_628_211
      }
      mix(UInt64(axes.rawValue))
      mix(UInt64(bitPattern: Int64(max(1, c))))
      mix(UInt64(bitPattern: Int64(max(1, s))))
      mix(UInt64((g.isFinite ? max(0, g) : 0).bitPattern))
      mix(UInt64(alignment.horizontal.rawValue))
      mix(UInt64(alignment.vertical.rawValue))
      mix(isRoot ? 1 : 0)
      mix(UInt64(fallbackViewport.x.bitPattern))
      mix(UInt64(fallbackViewport.y.bitPattern))
      cacheKey = hash == 0 ? 1 : hash
    case .closure:
      cacheKey = 0
    }
    return CustomLayoutBox(cacheKey: cacheKey) { _, availW, availH, driver in
      solveFrame(
        axes: axes, alignment: alignment, rule: rule, isRoot: isRoot,
        fallbackViewport: fallbackViewport, availW: availW, availH: availH, driver: &driver
      )
    }
  }

  private static func solveFrame(
    axes: Axis.Set,
    alignment: Alignment,
    rule: SizingRule,
    isRoot: Bool,
    fallbackViewport: SIMD2<Float>,
    availW: AvailableSpace,
    availH: AvailableSpace,
    driver: inout CustomLayoutDriver
  ) -> LeafMeasurement {
    guard let childID = driver.childID(at: 0) else { return .zero }
    let computeFromContainer = !driver.isPerformingLayout || isRoot
    let targetW: Float? =
      axes.contains(.horizontal)
      ? (computeFromContainer
        ? rule.resolve(
          containerLength: availW.definiteValue ?? fallbackViewport.x, axis: .horizontal)
        : availW.definiteValue)
      : nil
    let targetH: Float? =
      axes.contains(.vertical)
      ? (computeFromContainer
        ? rule.resolve(containerLength: availH.definiteValue ?? fallbackViewport.y, axis: .vertical)
        : availH.definiteValue)
      : nil

    let measured = driver.measureChild(
      childID,
      availableWidth: targetW.map { .definite($0) } ?? availW,
      availableHeight: targetH.map { .definite($0) } ?? availH
    )
    let frameW = targetW ?? measured.size.x
    let frameH = targetH ?? measured.size.y

    if driver.isPerformingLayout {
      let style = driver.style(of: childID)
      let placeW = (targetW != nil && isChildFlexibleHorizontal(style)) ? frameW : measured.size.x
      let placeH = (targetH != nil && isChildFlexibleVertical(style)) ? frameH : measured.size.y
      let logicalX: Float =
        switch alignment.horizontal {
        case .leading: 0
        case .center: (frameW - placeW) * 0.5
        case .trailing: frameW - placeW
        }
      let placeX = driver.layoutDirection.isRTL ? (frameW - logicalX - placeW) : logicalX
      let placeY: Float =
        switch alignment.vertical {
        case .top, .firstTextBaseline: 0
        case .center: (frameH - placeH) * 0.5
        case .bottom, .lastTextBaseline: frameH - placeH
        }
      driver.placeChild(childID, x: placeX, y: placeY, width: placeW, height: placeH)
    }
    return LeafMeasurement(
      size: SIMD2(frameW, frameH),
      firstBaseline: measured.firstBaseline,
      lastBaseline: measured.lastBaseline
    )
  }

  private static func isChildFlexibleHorizontal(_ style: CompactStyle?) -> Bool {
    guard let style else { return false }
    if case .points = style.width { return false }
    if case .percent = style.width { return true }
    return style.alignSelf == .stretch || style.flexGrow > 0
  }

  private static func isChildFlexibleVertical(_ style: CompactStyle?) -> Bool {
    guard let style else { return false }
    if case .points = style.height { return false }
    if case .percent = style.height { return true }
    return style.flexGrow > 0
  }
}

// MARK: - View Modifiers

internal struct ContentMarginsModifierView<Content: View>: PrimitiveView, ViewLowerable {
  let insets: EdgeInsets
  let hasValue: Bool
  let placement: ContentMarginPlacement
  let content: Content

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var nextState = session.environment.contentMarginsState
    switch placement {
    case .automatic:
      nextState.content = hasValue ? insets : .zero
      nextState.indicators = hasValue ? insets : .zero
      nextState.hasContent = hasValue
      nextState.hasIndicators = hasValue
    case .scrollContent:
      nextState.content = hasValue ? insets : .zero
      nextState.hasContent = hasValue
    case .scrollIndicators:
      nextState.indicators = hasValue ? insets : .zero
      nextState.hasIndicators = hasValue
    }
    var scopedEnv = session.environment
    scopedEnv.contentMarginsState = nextState
    return session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [],
      apply: { $0.contentMarginsState = nextState },
      body: { s in
        s.lowerView(content, path: path, overlayPatch: overlayPatch)
      }
    )
  }
}

extension View {
  /// Sizes this view along `axes` to occupy `span` columns/rows out of `count` with `spacing`
  /// relative to its enclosing container on Frame 0.
  public func containerRelativeFrame(
    _ axes: Axis.Set,
    count: Int = 1,
    span: Int = 1,
    spacing: Float = 0,
    alignment: Alignment = .center,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    ContainerRelativeFrameView(
      axes: axes,
      alignment: alignment,
      rule: .grid(count: count, span: span, spacing: spacing),
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Sizes this view along `axes` by computing each target length from the enclosing container's
  /// available dimension on Frame 0.
  public func containerRelativeFrame(
    _ axes: Axis.Set,
    alignment: Alignment = .center,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ length: @escaping @Sendable (Float, Axis) -> Float
  ) -> some View {
    ContainerRelativeFrameView(
      axes: axes,
      alignment: alignment,
      rule: .closure(length),
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Applies content margins on `edges` for scrollable containers (`ScrollView` and `List`),
  /// merging per `placement` so chained `.scrollContent` and `.scrollIndicators` calls compose.
  public func contentMargins(
    _ edges: Edge.Set = .all,
    _ length: Float?,
    for placement: ContentMarginPlacement = .automatic
  ) -> some View {
    let safeLength = length.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil } ?? 0
    let hasValue = length != nil
    let insets = EdgeInsets(
      top: edges.contains(.top) ? safeLength : 0,
      leading: edges.contains(.leading) ? safeLength : 0,
      bottom: edges.contains(.bottom) ? safeLength : 0,
      trailing: edges.contains(.trailing) ? safeLength : 0
    )
    return ContentMarginsModifierView(
      insets: insets,
      hasValue: hasValue,
      placement: placement,
      content: self
    )
  }

  /// Applies uniform content margins on all edges for scrollable containers (`ScrollView`/`List`).
  public func contentMargins(
    _ length: Float,
    for placement: ContentMarginPlacement = .automatic
  ) -> some View {
    contentMargins(.all, length, for: placement)
  }
}
