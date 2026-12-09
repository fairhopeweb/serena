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

// MARK: - Lightweight Subtree Layout Measurer

/// Pure-Swift ephemeral `LayoutStore` + `TextSystem` measurement pass for lowered view subtrees.
@AppActor
internal enum SubtreeLayoutMeasurer {
  internal static let infinityProbe: Float = 1_000_000

  private struct TextMeasureEntry {
    let text: String
    let style: TextStyle
    let spans: [TextSpan]
  }

  /// Measures `nodes` under `proposal` using a temporary `SerenaLayout.LayoutStore` and the host's
  /// retained `TextSystem` cache.
  internal static func measure(
    nodes: [LoweredNode],
    proposal: ProposedViewSize,
    cache: SubtreeCacheStore
  ) -> SIMD2<Float> {
    guard !nodes.isEmpty else { return .zero }

    let resolvedW = resolveProposedAxis(proposal.width)
    let resolvedH = resolveProposedAxis(proposal.height)

    var store = LayoutStore(capacity: max(8, countNodes(nodes) + 2))
    var textEntries: [LayoutNodeID: TextMeasureEntry] = [:]

    var wrapperStyle = CompactStyle(
      display: .flex,
      direction: .column,
      alignItems: .start,
      justifyContent: .start
    )
    if let resolvedW {
      wrapperStyle.width = .points(resolvedW)
    }
    if let resolvedH {
      wrapperStyle.height = .points(resolvedH)
    }
    let wrapperID = store.addNode(style: wrapperStyle)

    let targetID: LayoutNodeID
    if nodes.count == 1 {
      targetID = insertSubtree(
        nodes[0].descriptor,
        isDirectRoot: true,
        into: &store,
        textEntries: &textEntries
      )
    } else {
      let groupStyle = CompactStyle(
        display: .flex,
        direction: .column,
        alignItems: .start,
        justifyContent: .start,
        flexShrink: 0
      )
      targetID = store.addNode(style: groupStyle)
      var childIDs: [LayoutNodeID] = []
      childIDs.reserveCapacity(nodes.count)
      for node in nodes {
        childIDs.append(
          insertSubtree(
            node.descriptor,
            isDirectRoot: false,
            into: &store,
            textEntries: &textEntries
          )
        )
      }
      store.setChildren(childIDs, for: targetID)
    }
    store.setChildren([targetID], for: wrapperID)

    store.computeLayout(
      root: wrapperID,
      availableWidth: resolvedW ?? .infinity,
      availableHeight: resolvedH ?? .infinity
    ) { layoutID, availW, _ in
      guard let entry = textEntries[layoutID] else { return .zero }
      let maxWidth: Float? =
        switch availW {
        case .definite(let width): width
        case .minContent: 0
        case .maxContent: nil
        }
      let size = cache.measureLayoutText(
        entry.text,
        style: entry.style,
        maxWidth: maxWidth,
        spans: entry.spans
      )
      return LeafMeasurement(size: size)
    }

    let rect = store.layout(of: targetID)
    let w = rect.width.isFinite ? max(rect.width, 0) : 0
    let h = rect.height.isFinite ? max(rect.height, 0) : 0
    return SIMD2(w, h)
  }

  /// Returns `true` when `node` requests flexible horizontal expansion (e.g. `Color`, `Divider`,
  /// `Spacer`, or `.frame(maxWidth: .infinity)`).
  internal static func isHorizontallyFlexible(_ node: LoweredNode) -> Bool {
    let style = node.descriptor.style
    if case .points = style.width { return false }
    if case .percent = style.width { return true }
    if style.alignSelf == .stretch { return true }
    return isPureSpacer(node.descriptor)
  }

  /// Returns `true` when `node` requests flexible vertical expansion (e.g. `Color`, `Spacer`,
  /// or `.frame(maxHeight: .infinity)`).
  internal static func isVerticallyFlexible(_ node: LoweredNode) -> Bool {
    let style = node.descriptor.style
    if case .points = style.height { return false }
    if case .percent = style.height { return true }
    return style.flexGrow > 0
  }

  private static func resolveProposedAxis(_ value: Float?) -> Float? {
    guard let value else { return nil }
    if value.isNaN { return nil }
    if !value.isFinite {
      return value > 0 ? infinityProbe : 0
    }
    return max(0, value)
  }

  private static func isPureSpacer(_ descriptor: NodeDescriptor) -> Bool {
    let style = descriptor.style
    return style.flexGrow > 0
      && style.alignSelf == nil
      && style.width == .auto
      && style.height == .auto
      && descriptor.children.isEmpty
      && descriptor.text == nil
      && descriptor.visual.image == nil
  }

  private static func insertSubtree(
    _ descriptor: NodeDescriptor,
    isDirectRoot: Bool,
    into store: inout LayoutStore,
    textEntries: inout [LayoutNodeID: TextMeasureEntry]
  ) -> LayoutNodeID {
    var style = descriptor.style
    if isDirectRoot {
      style.position = .relative
      style.flexShrink = 0
      if isPureSpacer(descriptor) {
        style.alignSelf = .stretch
      }
    }
    let id = store.addNode(style: style)
    if !descriptor.gridColumns.isEmpty || !descriptor.gridRows.isEmpty {
      store.setGridTemplate(
        columns: descriptor.gridColumns,
        rows: descriptor.gridRows,
        for: id
      )
    }
    if let (text, textStyle) = descriptor.text {
      textEntries[id] = TextMeasureEntry(
        text: text,
        style: textStyle,
        spans: descriptor.textSpans
      )
    }
    if !descriptor.children.isEmpty {
      var childIDs: [LayoutNodeID] = []
      childIDs.reserveCapacity(descriptor.children.count)
      for child in descriptor.children {
        childIDs.append(
          insertSubtree(child, isDirectRoot: false, into: &store, textEntries: &textEntries)
        )
      }
      store.setChildren(childIDs, for: id)
    }
    return id
  }

  private static func countNodes(_ nodes: [LoweredNode]) -> Int {
    var total = 0
    var stack = nodes.map(\.descriptor)
    while let desc = stack.popLast() {
      total += 1
      for child in desc.children {
        stack.append(child)
      }
    }
    return total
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
  internal static func propagateSingleChildExtras(into container: inout LoweredNode) {
    guard container.children.count == 1 else { return }
    if let cellMeta = container.children[0].gridCell {
      container.gridCell = container.gridCell.map { $0.merged(with: cellMeta) } ?? cellMeta
      container.children[0].gridCell = nil
    }
    if !container.hasExplicitLayoutPriority && container.children[0].hasExplicitLayoutPriority {
      container.layoutPriority = container.children[0].layoutPriority
    }
  }
}
