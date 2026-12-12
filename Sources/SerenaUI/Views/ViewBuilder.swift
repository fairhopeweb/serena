private import SerenaCore
internal import SerenaRuntime

/// Result builder powering Serena's declarative View DSL using Swift 6 parameter packs.
///
/// Static child positions produce a single concrete `TupleView<repeat each Child>` so structural
/// identity is inferred statically without mandatory `.key(...)` strings.
@resultBuilder
public enum ViewBuilder {
  public static func buildBlock() -> EmptyView {
    EmptyView()
  }

  public static func buildBlock<Content: View>(_ content: Content) -> Content {
    content
  }

  public static func buildBlock<First: View, Second: View, each Rest: View>(
    _ first: First,
    _ second: Second,
    _ rest: repeat each Rest
  ) -> TupleView<First, Second, repeat each Rest> {
    TupleView(first, second, repeat each rest)
  }

  public static func buildExpression<Content: View>(_ expression: Content) -> Content {
    expression
  }

  public static func buildOptional<Content: View>(_ component: Content?) -> OptionalView<Content> {
    OptionalView(component)
  }

  public static func buildEither<TrueContent: View, FalseContent: View>(
    first component: TrueContent
  ) -> ConditionalView<TrueContent, FalseContent> {
    .first(component)
  }

  public static func buildEither<TrueContent: View, FalseContent: View>(
    second component: FalseContent
  ) -> ConditionalView<TrueContent, FalseContent> {
    .second(component)
  }

  public static func buildArray<Content: View>(_ components: [Content]) -> ArrayView<Content> {
    ArrayView(components)
  }

  public static func buildLimitedAvailability<Content: View>(_ component: Content) -> Content {
    component
  }
}

/// Structural empty view producing zero nodes.
@frozen
public struct EmptyView: PrimitiveView, Sendable, Equatable, ViewLowerable {
  @inlinable
  public init() {}

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    guard let overlayPatch else {
      return []
    }
    return [
      session.makeContainerNode(
        path: path,
        patch: overlayPatch,
        provenance: SourceProvenance(),
        children: []
      )
    ]
  }
}

/// Variadic parameter-pack container preserving static structural identity for every child slot.
public struct TupleView<each Child: View>: PrimitiveView, ViewLowerable {
  public var children: (repeat each Child)

  public init(_ children: repeat each Child) {
    self.children = (repeat each children)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var result: [LoweredNode] = []
    var index = 0
    for child in repeat each children {
      let childPath = path.child(index)
      let lowered = session.lowerView(child, path: childPath, overlayPatch: nil)
      result.append(contentsOf: lowered)
      index += 1
    }
    guard let overlayPatch else {
      return result
    }
    return session.applyOverlayPatch(
      overlayPatch,
      to: result,
      path: path,
      fallbackProvenance: SourceProvenance()
    )
  }
}

/// Structural wrapper for `if` statements without an `else` branch.
public struct OptionalView<Content: View>: PrimitiveView, ViewLowerable {
  public let content: Content?

  public init(_ content: Content?) {
    self.content = content
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    guard let content else {
      guard let overlayPatch else {
        return []
      }
      return [
        session.makeContainerNode(
          path: path.child(tag: 0x10, value: 0),
          patch: overlayPatch,
          provenance: SourceProvenance(),
          children: []
        )
      ]
    }
    return session.lowerView(
      content,
      path: path.child(tag: 0x10, value: 1),
      overlayPatch: overlayPatch
    )
  }
}

/// Structural wrapper for `if / else` and `switch` conditional branches.
public enum ConditionalView<TrueContent: View, FalseContent: View>: PrimitiveView, ViewLowerable {
  case first(TrueContent)
  case second(FalseContent)

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    switch self {
    case .first(let view):
      return session.lowerView(
        view,
        path: path.child(tag: 0x11, value: 0),
        overlayPatch: overlayPatch
      )
    case .second(let view):
      return session.lowerView(
        view,
        path: path.child(tag: 0x11, value: 1),
        overlayPatch: overlayPatch
      )
    }
  }
}

/// Structural wrapper produced by `for ... in` loops inside `@ViewBuilder`.
public struct ArrayView<Content: View>: PrimitiveView, ViewLowerable {
  public let items: [Content]

  public init(_ items: [Content]) {
    self.items = items
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var result: [LoweredNode] = []
    result.reserveCapacity(items.count)
    for (index, item) in items.enumerated() {
      let itemPath = path.child(tag: 0x12, value: UInt64(bitPattern: Int64(index)))
      result.append(contentsOf: session.lowerView(item, path: itemPath, overlayPatch: nil))
    }
    guard let overlayPatch else {
      return result
    }
    return session.applyOverlayPatch(
      overlayPatch,
      to: result,
      path: path,
      fallbackProvenance: SourceProvenance()
    )
  }
}

/// Keyed dynamic collection view requiring explicit stable element identifiers.
public struct ForEach<
  Data: RandomAccessCollection,
  ID: Hashable,
  Content: View
>: PrimitiveView, ViewLowerable {
  public let data: Data
  internal let idExtractor: (Data.Element) -> ID
  internal let contentBuilder: @AppActor (Data.Element) -> Content

  public init(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> Content
  ) {
    self.data = data
    self.idExtractor = { $0[keyPath: id] }
    self.contentBuilder = content
  }

  public init(
    _ data: Data,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> Content
  ) where Data.Element: Identifiable, ID == Data.Element.ID {
    self.data = data
    self.idExtractor = { $0.id }
    self.contentBuilder = content
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var result: [LoweredNode] = []
    result.reserveCapacity(data.count)
    var seenOccurrences: [ID: Int] = [:]
    seenOccurrences.reserveCapacity(data.count)
    for element in data {
      let stableID = idExtractor(element)
      let occurrence = seenOccurrences[stableID, default: 0]
      seenOccurrences[stableID] = occurrence + 1
      var itemPath = path.child(id: stableID)
      if occurrence > 0 {
        itemPath = itemPath.child(tag: 0x13, value: UInt64(bitPattern: Int64(occurrence)))
      }
      let itemView = contentBuilder(element)
      var lowered = session.lowerView(itemView, path: itemPath, overlayPatch: nil)
      let boxed = AnyHashable(stableID)
      for idx in lowered.indices where lowered[idx].selectionTag == nil {
        lowered[idx].selectionTag = boxed
      }
      result.append(contentsOf: lowered)
    }
    guard let overlayPatch else {
      return result
    }
    return session.applyOverlayPatch(
      overlayPatch,
      to: result,
      path: path,
      fallbackProvenance: SourceProvenance()
    )
  }
}
