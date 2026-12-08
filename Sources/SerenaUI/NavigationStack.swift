private import Observation
private import SerenaA11y
public import SerenaCore
private import SerenaLayout
public import SerenaRuntime

// MARK: - NavigationPath

internal struct NavigationPathElement: Sendable, Equatable, Hashable {
  internal let typeID: ObjectIdentifier
  internal let value: any Hashable & Sendable
  private let isEqual: @Sendable (any Hashable & Sendable) -> Bool
  private let hashInto: @Sendable (inout Hasher) -> Void

  internal init<V: Hashable & Sendable>(_ value: V) {
    self.typeID = ObjectIdentifier(V.self)
    self.value = value
    self.isEqual = { other in (other as? V) == value }
    self.hashInto = { hasher in
      ObjectIdentifier(V.self).hash(into: &hasher)
      value.hash(into: &hasher)
    }
  }

  internal static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.typeID == rhs.typeID && lhs.isEqual(rhs.value)
  }

  internal func hash(into hasher: inout Hasher) {
    hashInto(&hasher)
  }
}

/// Type-erased, value-semantic navigation route stack for `NavigationStack(path:)`.
public struct NavigationPath: Sendable, Equatable {
  internal var elements: [NavigationPathElement]

  public init() {
    self.elements = []
  }

  public init<S: Sequence>(_ elements: S) where S.Element: Hashable & Sendable {
    self.elements = elements.map(NavigationPathElement.init)
  }

  public var count: Int { elements.count }
  public var isEmpty: Bool { elements.isEmpty }

  public mutating func append<V: Hashable & Sendable>(_ value: V) {
    elements.append(NavigationPathElement(value))
  }

  public mutating func removeLast(_ k: Int = 1) {
    guard k > 0 && !elements.isEmpty else { return }
    let drop = min(k, elements.count)
    elements.removeLast(drop)
  }
}

// MARK: - Navigation Preference Keys & Wave 24B Bar Hooks

/// Preference key propagating `.navigationTitle(_:)` upward to the enclosing `NavigationStack`.
public struct NavigationTitlePreferenceKey: PreferenceKey {
  public static let defaultValue: String? = nil

  public static func reduce(value: inout String?, nextValue: () -> String?) {
    if value == nil, let next = nextValue() {
      value = next
    }
  }
}

/// Preference key propagating `.navigationSubtitle(_:)` upward to the enclosing `NavigationStack`.
public struct NavigationSubtitlePreferenceKey: PreferenceKey {
  public static let defaultValue: String? = nil

  public static func reduce(value: inout String?, nextValue: () -> String?) {
    if value == nil, let next = nextValue() {
      value = next
    }
  }
}

internal struct NavigationDestinationEntry: Sendable, Equatable {
  internal let typeID: ObjectIdentifier
  internal let build: @AppActor (NavigationPathElement) -> AnyView?

  internal static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.typeID == rhs.typeID
  }
}

internal struct NavigationDestinationTable: Sendable, Equatable {
  internal var entriesByType: [ObjectIdentifier: NavigationDestinationEntry] = [:]

  internal mutating func merge(_ other: Self) {
    for (id, entry) in other.entriesByType {
      entriesByType[id] = entry
    }
  }

  @AppActor
  internal func resolve(_ element: NavigationPathElement) -> AnyView? {
    entriesByType[element.typeID]?.build(element)
  }
}

internal struct NavigationDestinationPreferenceKey: PreferenceKey {
  internal static let defaultValue = NavigationDestinationTable()

  internal static func reduce(
    value: inout NavigationDestinationTable,
    nextValue: () -> NavigationDestinationTable
  ) {
    value.merge(nextValue())
  }
}

/// Package-visible toolbar item descriptor rendered by `NavigationStack`'s navigation bar.
package struct NavigationBarToolbarItem: Sendable, Equatable {
  package enum Placement: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
    case automatic = 0
    case navigation = 1
    case principal = 2
    case primaryAction = 3
    case cancellationAction = 4
    case confirmationAction = 5
    case destructiveAction = 6
    case status = 7
  }

  package let id: String
  package let placement: Placement
  package let content: @AppActor () -> AnyView

  package init(
    id: String,
    placement: Placement = .automatic,
    content: @escaping @AppActor () -> AnyView
  ) {
    self.id = id
    self.placement = placement
    self.content = content
  }

  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id && lhs.placement == rhs.placement
  }
}

package struct NavigationBarToolbarPreferenceKey: PreferenceKey {
  package static let defaultValue: [NavigationBarToolbarItem] = []

  package static func reduce(
    value: inout [NavigationBarToolbarItem],
    nextValue: () -> [NavigationBarToolbarItem]
  ) {
    value.append(contentsOf: nextValue())
  }
}

/// Package-visible search bar slot rendered inside `NavigationStack`'s navigation bar header.
package struct NavigationBarSearchSlot: Sendable, Equatable {
  package let id: String
  package let content: @AppActor () -> AnyView

  package init(id: String, content: @escaping @AppActor () -> AnyView) {
    self.id = id
    self.content = content
  }

  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id
  }
}

package struct NavigationBarSearchPreferenceKey: PreferenceKey {
  package static let defaultValue: NavigationBarSearchSlot? = nil

  package static func reduce(
    value: inout NavigationBarSearchSlot?,
    nextValue: () -> NavigationBarSearchSlot?
  ) {
    if value == nil, let next = nextValue() {
      value = next
    }
  }
}

// MARK: - Navigation Context & Retained Store

internal struct NavigationStackContext: Sendable {
  internal let pushValue: @AppActor (NavigationPathElement) -> Void
  internal let pushDestination: @AppActor (AnyView) -> Void
  internal let pop: @AppActor () -> Void
}

internal struct NavigationStackContextKey: EnvironmentKey {
  internal static let defaultValue: NavigationStackContext? = nil
}

extension EnvironmentValues {
  internal var navigationStackContext: NavigationStackContext? {
    get { self[NavigationStackContextKey.self] }
    set { self[NavigationStackContextKey.self] = newValue }
  }
}

internal enum NavigationStackEntry {
  case value(NavigationPathElement)
  case inline(id: UInt64, view: AnyView)

  internal var identityHash: AnyHashable {
    switch self {
    case .value(let element): AnyHashable(element)
    case .inline(let id, _): AnyHashable(id)
    }
  }
}

@AppActor
@Observable
internal final class NavigationStackStore {
  internal var internalEntries: [NavigationStackEntry] = []
  internal var inlineEntries: [(id: UInt64, view: AnyView)] = []
  @ObservationIgnored private var nextInlineID: UInt64 = 1
  @ObservationIgnored internal var retainedStatePathsByDepth: [Int: [StructuralPath]] = [:]

  internal func allocateInlineID() -> UInt64 {
    let id = nextInlineID
    nextInlineID &+= 1
    return id
  }

  internal func pushInternalValue(_ element: NavigationPathElement) {
    internalEntries.append(.value(element))
  }

  internal func pushInternalDestination(_ view: AnyView) {
    internalEntries.append(.inline(id: allocateInlineID(), view: view))
  }

  internal func popInternal() {
    if !internalEntries.isEmpty {
      internalEntries.removeLast()
    }
  }

  internal func pushInlineDestination(_ view: AnyView) {
    inlineEntries.append((id: allocateInlineID(), view: view))
  }

  internal func popInlineIfPresent() -> Bool {
    guard !inlineEntries.isEmpty else { return false }
    inlineEntries.removeLast()
    return true
  }
}

// MARK: - NavigationStack

/// Push/pop stack navigation container supporting implicit internal paths,
/// `Binding<NavigationPath>`, and typed `Binding<[Element]>` paths, with automatic navigation
/// chrome and `@Environment(\.dismiss)`.
public struct NavigationStack<Data, Root: View>: PrimitiveView, ViewLowerable {
  internal enum PathSource {
    case implicit
    case erasedPath(Binding<NavigationPath>)
    case typedArray(
      read: @AppActor () -> [NavigationPathElement],
      append: @AppActor (NavigationPathElement) -> Void,
      pop: @AppActor () -> Void
    )
  }

  public let root: Root
  public let provenance: SourceProvenance
  internal let pathSource: PathSource

  public init(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder root: () -> Root
  ) where Data == NavigationPath {
    self.root = root()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.pathSource = .implicit
  }

  public init(
    path: Binding<NavigationPath>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder root: () -> Root
  ) where Data == NavigationPath {
    self.root = root()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.pathSource = .erasedPath(path)
  }

  public init<Element: Hashable & Sendable>(
    path: Binding<[Element]>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder root: () -> Root
  ) where Data == [Element] {
    self.root = root()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.pathSource = .typedArray(
      read: { path.wrappedValue.map(NavigationPathElement.init) },
      append: { element in
        guard let typed = element.value as? Element else { return }
        var copy = path.wrappedValue
        copy.append(typed)
        path.wrappedValue = copy
      },
      pop: {
        var copy = path.wrappedValue
        guard !copy.isEmpty else { return }
        copy.removeLast()
        path.wrappedValue = copy
      }
    )
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.alignItems = .stretch
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let storePath = nodePath.child(tag: 0x40, value: 0)
    let store = retainStore(at: storePath, in: &session)
    let entries = resolvedEntries(store: store)
    let context = makeContext(store: store)

    let (headerNodes, contentNodes, activePrefs) = lowerActiveLevelAndBar(
      entries: entries,
      store: store,
      context: context,
      nodePath: nodePath,
      in: &session
    )
    var forwardedPrefs = activePrefs
    forwardedPrefs.remove(NavigationTitlePreferenceKey.self)
    forwardedPrefs.remove(NavigationSubtitlePreferenceKey.self)
    forwardedPrefs.remove(NavigationDestinationPreferenceKey.self)
    forwardedPrefs.remove(NavigationBarToolbarPreferenceKey.self)
    forwardedPrefs.remove(NavigationBarSearchPreferenceKey.self)
    session.collectedPreferences.merge(forwardedPrefs)
    var children: [LoweredNode] = []
    children.reserveCapacity(headerNodes.count + contentNodes.count)
    children.append(contentsOf: headerNodes)
    children.append(contentsOf: contentNodes)
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: children
      )
    ]
  }
}

// MARK: - NavigationLink & Modifiers

/// Interactive link pushing a value or direct destination view onto the enclosing
/// `NavigationStack`.
public struct NavigationLink<Label: View, Destination: View>: View {
  private enum ActionKind {
    case value(NavigationPathElement?)
    case destination(Destination)
  }

  public let labelView: Label
  private let inferredTitle: String?
  private let actionKind: ActionKind
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.navigationStackContext) private var navContext

  public init<V: Hashable & Sendable>(
    _ title: String,
    value: V?
  ) where Label == Text, Destination == Never {
    self.labelView = Text(title)
    self.inferredTitle = title
    self.actionKind = .value(value.map(NavigationPathElement.init))
  }

  public init<V: Hashable & Sendable>(
    value: V?,
    @ViewBuilder label: () -> Label
  ) where Destination == Never {
    let built = label()
    self.labelView = built
    self.inferredTitle = (built as? Text)?.content
    self.actionKind = .value(value.map(NavigationPathElement.init))
  }

  public init(
    _ title: String,
    @ViewBuilder destination: () -> Destination
  ) where Label == Text {
    self.labelView = Text(title)
    self.inferredTitle = title
    self.actionKind = .destination(destination())
  }

  public init(
    @ViewBuilder destination: () -> Destination,
    @ViewBuilder label: () -> Label
  ) {
    let built = label()
    self.labelView = built
    self.inferredTitle = (built as? Text)?.content
    self.actionKind = .destination(destination())
  }

  @AppActor
  public var body: some View {
    let isActionable: Bool
    let pressAction: (@AppActor () -> Void)?
    switch actionKind {
    case .value(let element):
      if isEnabled, let element, let nav = navContext {
        isActionable = true
        pressAction = { nav.pushValue(element) }
      } else {
        isActionable = false
        pressAction = nil
      }
    case .destination(let dest):
      if isEnabled, let nav = navContext {
        isActionable = true
        let wrapped = AnyView(dest)
        pressAction = { nav.pushDestination(wrapped) }
      } else {
        isActionable = false
        pressAction = nil
      }
    }

    let fg = isActionable ? theme.palette.foreground : theme.palette.foregroundSubtle
    return HStack(alignment: .center, spacing: theme.spacing.sm, justify: .spaceBetween) {
      labelView.foregroundStyle(fg)
      Image(icon: .chevronRight, size: 12)
        .foregroundStyle(theme.palette.foregroundSubtle)
    }
    .padding(horizontal: theme.spacing.sm, vertical: 6)
    .cornerRadius(theme.radii.sm)
    .controlSemantics(
      role: .button,
      label: inferredTitle,
      disabled: !isActionable,
      focusable: isActionable,
      onPress: pressAction
    )
  }
}

extension View {
  /// Sets the navigation bar title propagated upward to an enclosing `NavigationStack`.
  public func navigationTitle(_ title: String) -> some View {
    preference(key: NavigationTitlePreferenceKey.self, value: title)
  }

  /// Sets the navigation bar subtitle propagated upward to an enclosing `NavigationStack`.
  public func navigationSubtitle(_ subtitle: String) -> some View {
    preference(key: NavigationSubtitlePreferenceKey.self, value: subtitle)
  }

  /// Registers a destination view builder for values of type `data` pushed onto `NavigationStack`.
  public func navigationDestination<D: Hashable & Sendable, C: View>(
    for data: D.Type,
    @ViewBuilder destination: @escaping @AppActor (D) -> C
  ) -> some View {
    let entry = NavigationDestinationEntry(typeID: ObjectIdentifier(data)) { element in
      guard let typed = element.value as? D else { return nil }
      return AnyView(destination(typed))
    }
    return transformPreference(NavigationDestinationPreferenceKey.self) { table in
      table.entriesByType[entry.typeID] = entry
    }
  }
}
