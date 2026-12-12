private import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime
internal import SerenaText

// MARK: - ProposedViewSize

/// Proposed container dimensions offered to a `Layout` or `LayoutSubview` during measurement.
@frozen
public struct ProposedViewSize: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var width: Float?
  public var height: Float?

  @inlinable
  public init(width: Float? = nil, height: Float? = nil) {
    self.width = width.flatMap { $0.isNaN ? nil : $0 }
    self.height = height.flatMap { $0.isNaN ? nil : $0 }
  }

  @inlinable
  public init(_ size: SIMD2<Float>) {
    self.init(width: size.x, height: size.y)
  }

  public static let zero = Self(width: 0, height: 0)
  public static let infinity = Self(width: .infinity, height: .infinity)
  public static let unspecified = Self(width: nil, height: nil)

  /// Replaces any `nil` dimension with the corresponding component of `size` (default `10 x 10`).
  @inlinable
  public func replacingUnspecifiedDimensions(
    by size: SIMD2<Float> = SIMD2(10, 10)
  ) -> SIMD2<Float> {
    let w = width ?? (size.x.isNaN ? 10 : size.x)
    let h = height ?? (size.y.isNaN ? 10 : size.y)
    return SIMD2(w, h)
  }
}

// MARK: - Candidate View Extraction

/// Single child view extracted from a `@ViewBuilder` container while preserving its deterministic
/// `StructuralPath`.
internal struct ExtractedViewCandidate {
  internal let path: StructuralPath
  internal let lower: @AppActor (inout LoweringSession, StylePatch?) -> [LoweredNode]
}

/// Internal protocol enabling static extraction of direct child views from structural containers
/// (`TupleView`, `ArrayView`, `OptionalView`, `ConditionalView`, `Group`, `ForEach`, `EmptyView`)
/// without runtime reflection.
internal protocol ViewCandidateContainer {
  @AppActor
  func collectCandidates(
    basePath: StructuralPath,
    into candidates: inout [ExtractedViewCandidate]
  )
}

@AppActor
internal enum ViewCandidateExtractor {
  internal static func extract<V: View>(
    from view: V,
    basePath: StructuralPath
  ) -> [ExtractedViewCandidate] {
    var result: [ExtractedViewCandidate] = []
    append(from: view, basePath: basePath, into: &result)
    return result
  }

  internal static func append<V: View>(
    from view: V,
    basePath: StructuralPath,
    into candidates: inout [ExtractedViewCandidate]
  ) {
    if let container = view as? any ViewCandidateContainer {
      container.collectCandidates(basePath: basePath, into: &candidates)
      return
    }
    candidates.append(
      ExtractedViewCandidate(path: basePath) { session, overlay in
        session.lowerView(view, path: basePath, overlayPatch: overlay)
      }
    )
  }
}

extension EmptyView: ViewCandidateContainer {
  @AppActor
  internal func collectCandidates(
    basePath: StructuralPath,
    into candidates: inout [ExtractedViewCandidate]
  ) {
    _ = basePath
    _ = candidates
  }
}

extension TupleView: ViewCandidateContainer {
  @AppActor
  internal func collectCandidates(
    basePath: StructuralPath,
    into candidates: inout [ExtractedViewCandidate]
  ) {
    var index = 0
    for child in repeat each children {
      ViewCandidateExtractor.append(
        from: child,
        basePath: basePath.child(index),
        into: &candidates
      )
      index += 1
    }
  }
}

extension OptionalView: ViewCandidateContainer {
  @AppActor
  internal func collectCandidates(
    basePath: StructuralPath,
    into candidates: inout [ExtractedViewCandidate]
  ) {
    guard let content else { return }
    ViewCandidateExtractor.append(
      from: content,
      basePath: basePath.child(tag: 0x10, value: 1),
      into: &candidates
    )
  }
}

extension ConditionalView: ViewCandidateContainer {
  @AppActor
  internal func collectCandidates(
    basePath: StructuralPath,
    into candidates: inout [ExtractedViewCandidate]
  ) {
    switch self {
    case .first(let view):
      ViewCandidateExtractor.append(
        from: view,
        basePath: basePath.child(tag: 0x11, value: 0),
        into: &candidates
      )
    case .second(let view):
      ViewCandidateExtractor.append(
        from: view,
        basePath: basePath.child(tag: 0x11, value: 1),
        into: &candidates
      )
    }
  }
}

extension ArrayView: ViewCandidateContainer {
  @AppActor
  internal func collectCandidates(
    basePath: StructuralPath,
    into candidates: inout [ExtractedViewCandidate]
  ) {
    for (index, item) in items.enumerated() {
      let itemPath = basePath.child(tag: 0x12, value: UInt64(bitPattern: Int64(index)))
      ViewCandidateExtractor.append(from: item, basePath: itemPath, into: &candidates)
    }
  }
}

extension Group: ViewCandidateContainer {
  @AppActor
  internal func collectCandidates(
    basePath: StructuralPath,
    into candidates: inout [ExtractedViewCandidate]
  ) {
    ViewCandidateExtractor.append(
      from: content,
      basePath: basePath.child(tag: 0x0D, value: 1),
      into: &candidates
    )
  }
}

extension ForEach: ViewCandidateContainer {
  @AppActor
  internal func collectCandidates(
    basePath: StructuralPath,
    into candidates: inout [ExtractedViewCandidate]
  ) {
    var seenOccurrences: [ID: Int] = [:]
    seenOccurrences.reserveCapacity(data.count)
    for element in data {
      let stableID = idExtractor(element)
      let occurrence = seenOccurrences[stableID, default: 0]
      seenOccurrences[stableID] = occurrence + 1
      let idPath = basePath.child(id: stableID)
      let elementPath =
        occurrence == 0 ? idPath : idPath.child(tag: 0x13, value: UInt64(occurrence))
      let built = contentBuilder(element)
      ViewCandidateExtractor.append(from: built, basePath: elementPath, into: &candidates)
    }
  }
}

// MARK: - Scoped Live CustomLayoutDriver Bridge & Flexibility Helpers

/// Scoped lexical bridge forwarding synchronous `LayoutSubview` probes and placements onto the
/// active live `SerenaLayout.CustomLayoutDriver` without heap-allocating ephemeral stores.
@AppActor
internal final class CustomDriverScope {
  internal static let infinityProbe: Float = 1_000_000

  private enum DriverAction {
    case measure(
      index: Int,
      availW: AvailableSpace,
      availH: AvailableSpace,
      knownW: Float?,
      knownH: Float?
    )
    case place(index: Int, x: Float, y: Float, width: Float, height: Float)
  }

  private var dispatch: ((DriverAction) -> LeafMeasurement)?
  private var activePerformingLayout: Bool = false
  private var activeLayoutDirection: LayoutDirection = .leftToRight

  internal func withDriver<R>(_ driver: inout CustomLayoutDriver, body: () -> R) -> R {
    let performing = driver.isPerformingLayout
    let direction = driver.layoutDirection
    return runScoped(
      performingLayout: performing,
      layoutDirection: direction,
      actionHandler: { action in
        switch action {
        case .measure(let index, let availW, let availH, let knownW, let knownH):
          guard let childID = driver.childID(at: index) else { return .zero }
          return driver.measureChild(
            childID,
            availableWidth: availW,
            availableHeight: availH,
            knownWidth: knownW,
            knownHeight: knownH
          )
        case .place(let index, let x, let y, let width, let height):
          guard let childID = driver.childID(at: index) else { return .zero }
          driver.placeChild(childID, x: x, y: y, width: width, height: height)
          return .zero
        }
      },
      body: body
    )
  }

  private func runScoped<R>(
    performingLayout: Bool,
    layoutDirection: LayoutDirection,
    actionHandler: (DriverAction) -> LeafMeasurement,
    body: () -> R
  ) -> R {
    withoutActuallyEscaping(actionHandler) { escaping in
      let previousDispatch = dispatch
      let previousPerforming = activePerformingLayout
      let previousDirection = activeLayoutDirection
      dispatch = escaping
      activePerformingLayout = performingLayout
      activeLayoutDirection = layoutDirection
      defer {
        dispatch = previousDispatch
        activePerformingLayout = previousPerforming
        activeLayoutDirection = previousDirection
      }
      return body()
    }
  }

  internal var isPerformingLayout: Bool {
    activePerformingLayout
  }

  internal var layoutDirection: LayoutDirection {
    activeLayoutDirection
  }

  internal func measureChild(
    at index: Int,
    proposal: ProposedViewSize,
    flexHorizontal: Bool,
    flexVertical: Bool
  ) -> LeafMeasurement {
    let resolvedW = Self.resolveProposedAxis(proposal.width)
    let resolvedH = Self.resolveProposedAxis(proposal.height)
    let availW: AvailableSpace = resolvedW.map { .definite($0) } ?? .maxContent
    let availH: AvailableSpace = resolvedH.map { .definite($0) } ?? .maxContent
    let knownW: Float? = flexHorizontal ? resolvedW : nil
    let knownH: Float? = flexVertical ? resolvedH : nil
    return dispatch?(
      .measure(index: index, availW: availW, availH: availH, knownW: knownW, knownH: knownH)
    ) ?? .zero
  }

  internal func placeChild(
    at index: Int,
    x: Float,
    y: Float,
    width: Float,
    height: Float
  ) {
    _ = dispatch?(.place(index: index, x: x, y: y, width: width, height: height))
  }

  private static func resolveProposedAxis(_ value: Float?) -> Float? {
    guard let value, !value.isNaN else { return nil }
    if !value.isFinite {
      return value > 0 ? infinityProbe : 0
    }
    return max(0, value)
  }
}

/// Static flexibility predicates used by `LayoutSubview` and `DeclarativeGrid` solvers.
internal enum LayoutFlexibility {
  internal static func isHorizontallyFlexible(_ node: LoweredNode) -> Bool {
    let style = node.descriptor.style
    if case .points = style.width { return false }
    if case .percent = style.width { return true }
    if style.alignSelf == .stretch { return true }
    return isPureSpacer(node)
  }

  internal static func isVerticallyFlexible(_ node: LoweredNode) -> Bool {
    let style = node.descriptor.style
    if case .points = style.height { return false }
    if case .percent = style.height { return true }
    return style.flexGrow > 0
  }

  internal static func isPureSpacer(_ node: LoweredNode) -> Bool {
    let descriptor = node.descriptor
    let style = descriptor.style
    return style.flexGrow > 0
      && style.alignSelf == nil
      && style.width == .auto
      && style.height == .auto
      && node.children.isEmpty
      && descriptor.text == nil
      && descriptor.visual.image == nil
  }
}

// MARK: - LoweredNode, SubtreeCacheStore, & StyledView Hooks

extension LoweredNode {
  internal var layoutPriority: Double {
    get { extras?.layoutPriority ?? 0 }
    set { ensureExtras().layoutPriority = newValue }
  }

  internal var hasExplicitLayoutPriority: Bool {
    extras?.layoutPriority != nil
  }

  internal var gridRow: CollectedGridRow? {
    get { extras?.gridRow }
    set { ensureExtras().gridRow = newValue }
  }

  internal var gridCell: GridCellMetadata? {
    get { extras?.gridCell }
    set { ensureExtras().gridCell = newValue }
  }

  internal var alignmentGuides: AlignmentGuideSpec? {
    get { extras?.alignmentGuides }
    set { ensureExtras().alignmentGuides = newValue }
  }
}

extension SubtreeCacheStore {
  internal func measureLayoutText(
    _ text: String,
    style: TextStyle,
    maxWidth: Float?,
    spans: [TextSpan] = []
  ) -> SIMD2<Float> {
    if canvasTextSystem == nil {
      canvasTextSystem = TextSystem()
    }
    return canvasTextSystem?.measure(
      text: text,
      style: style,
      maxWidth: maxWidth,
      spans: spans
    ) ?? .zero
  }
}

extension StyledView {
  @AppActor
  internal static func propagateSingleChildExtras(into container: inout LoweredNode) {
    guard container.children.count == 1 else { return }
    if let cellMeta = container.children[0].gridCell {
      container.gridCell = container.gridCell.map { $0.merged(with: cellMeta) } ?? cellMeta
      container.children[0].gridCell = nil
    }
    if let childGuides = container.children[0].alignmentGuides {
      container.alignmentGuides =
        container.alignmentGuides.map { $0.merged(with: childGuides) } ?? childGuides
      container.children[0].alignmentGuides = nil
    }
    if !container.hasExplicitLayoutPriority && container.children[0].hasExplicitLayoutPriority {
      container.layoutPriority = container.children[0].layoutPriority
      container.descriptor.style.layoutPriority = Float(container.children[0].layoutPriority)
    }
  }
}
