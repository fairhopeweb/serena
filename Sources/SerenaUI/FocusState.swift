private import Observation
private import SerenaA11y
public import SerenaCore
public import SerenaRuntime

@AppActor
@Observable
internal final class ObservableFocusBox<Value: Hashable & Sendable> {
  internal var value: Value

  internal init(_ value: Value) {
    self.value = value
  }
}

@AppActor
internal protocol AnyFocusBindingStore: AnyObject {
  var storeID: ObjectIdentifier { get }
  var hasPendingProgrammaticWrite: Bool { get }
  func markProgrammaticWriteSynced()
  func attachDirtyTracker(_ tracker: SubtreeDirtyTracker)
  func syncUnfocusedFromHost()
}

internal struct FocusBindingRegistration {
  let storeID: ObjectIdentifier
  let store: any AnyFocusBindingStore
  let matchesCurrentProgrammaticValue: @AppActor () -> Bool
  let syncMatchedFromHost: @AppActor () -> Void
}

private struct WeakDirtyTrackerRef {
  weak var tracker: SubtreeDirtyTracker?
}

/// Reference-backed `@AppActor` focus store synchronizing declarative `@FocusState` bindings with
/// `SerenaAppHost` and `SerenaA11y.FocusStateMachine`.
///
/// Backed by an internal `@Observable` box so reading `wrappedValue` inside an `ObservedSubtree`
/// invalidates only the observing subtree when focus changes.
public final class FocusBindingStore<Value: Hashable & Sendable> {
  private let initialValue: Value
  private let unfocusedValue: Value

  @AppActor
  private var box: ObservableFocusBox<Value>?
  @AppActor
  private var programmaticVersion: UInt64
  @AppActor
  private var syncedProgrammaticVersion: UInt64 = 0
  @AppActor
  private var trackers: [WeakDirtyTrackerRef] = []

  public init(initialValue: Value, unfocusedValue: Value) {
    self.initialValue = initialValue
    self.unfocusedValue = unfocusedValue
    self.programmaticVersion = (initialValue != unfocusedValue) ? 1 : 0
  }

  public convenience init() where Value == Bool {
    self.init(initialValue: false, unfocusedValue: false)
  }

  public convenience init<Wrapped: Hashable & Sendable>() where Value == Wrapped? {
    self.init(initialValue: nil, unfocusedValue: nil)
  }

  /// Binding projection usable with `.focused(_:equals:)` or `.focused(_:)`.
  public var binding: FocusState<Value>.Binding {
    FocusState<Value>.Binding(store: self)
  }

  /// Live focus value tracked via SE-0506 `Observation` on `@AppActor`.
  @AppActor
  public var value: Value {
    get { ensureBox().value }
    set { setProgrammatically(newValue) }
  }

  @AppActor
  internal func ensureBox() -> ObservableFocusBox<Value> {
    if let box {
      return box
    }
    let created = ObservableFocusBox(initialValue)
    box = created
    return created
  }

  @AppActor
  internal func setProgrammatically(_ newValue: Value) {
    let targetBox = ensureBox()
    guard targetBox.value != newValue else {
      return
    }
    targetBox.value = newValue
    programmaticVersion &+= 1
    notifyTrackers()
  }

  @AppActor
  internal func setFromHost(_ newValue: Value) {
    let targetBox = ensureBox()
    if targetBox.value != newValue {
      targetBox.value = newValue
    }
    syncedProgrammaticVersion = programmaticVersion
  }

  @AppActor
  internal func currentValueUntracked() -> Value {
    box?.value ?? initialValue
  }

  @AppActor
  private func notifyTrackers() {
    trackers.removeAll { $0.tracker == nil }
    for ref in trackers {
      ref.tracker?.markRootDirty()
    }
  }
}

extension FocusBindingStore: AnyFocusBindingStore {
  @AppActor
  internal var storeID: ObjectIdentifier {
    ObjectIdentifier(self)
  }

  @AppActor
  internal var hasPendingProgrammaticWrite: Bool {
    programmaticVersion != syncedProgrammaticVersion
  }

  @AppActor
  internal func markProgrammaticWriteSynced() {
    syncedProgrammaticVersion = programmaticVersion
  }

  @AppActor
  internal func attachDirtyTracker(_ tracker: SubtreeDirtyTracker) {
    trackers.removeAll { $0.tracker == nil }
    if !trackers.contains(where: { $0.tracker === tracker }) {
      trackers.append(WeakDirtyTrackerRef(tracker: tracker))
    }
  }

  @AppActor
  internal func syncUnfocusedFromHost() {
    setFromHost(unfocusedValue)
  }
}

/// Property wrapper binding declarative view focus directly to `SerenaAppHost`'s
/// `FocusStateMachine`.
@propertyWrapper
public struct FocusState<Value: Hashable & Sendable> {
  /// Lightweight projection passed to `.focused(_:equals:)` and `.focused(_:)`.
  public struct Binding {
    public let store: FocusBindingStore<Value>
  }

  public let store: FocusBindingStore<Value>

  public init() where Value == Bool {
    self.store = FocusBindingStore(initialValue: false, unfocusedValue: false)
  }

  public init<Wrapped: Hashable & Sendable>() where Value == Wrapped? {
    self.store = FocusBindingStore(initialValue: nil, unfocusedValue: nil)
  }

  public init(wrappedValue: Value) where Value == Bool {
    self.store = FocusBindingStore(initialValue: wrappedValue, unfocusedValue: false)
  }

  public init<Wrapped: Hashable & Sendable>(wrappedValue: Value) where Value == Wrapped? {
    self.store = FocusBindingStore(initialValue: wrappedValue, unfocusedValue: nil)
  }

  public init(store: FocusBindingStore<Value>) {
    self.store = store
  }

  /// Reads or mutates the focused value on `@AppActor`.
  @AppActor
  public var wrappedValue: Value {
    get { store.value }
    nonmutating set { store.setProgrammatically(newValue) }
  }

  /// Projection (`$focus`) for binding views via `.focused(...)`.
  public var projectedValue: Binding {
    Binding(store: store)
  }
}

/// Modifier view attaching two-way focus synchronization between a lowered node and a
/// `FocusBindingStore`.
public struct FocusModifierView<
  Content: View,
  Value: Hashable & Sendable
>: PrimitiveView, ViewLowerable {
  public let binding: FocusState<Value>.Binding
  public let matchValue: Value
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    binding: FocusState<Value>.Binding,
    equals matchValue: Value,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.binding = binding
    self.matchValue = matchValue
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    let explicitUnfocusable =
      overlayPatch?.assigned.contains(.focusable) == true && overlayPatch?.focusable == false
    let registration = makeRegistration()

    if nodes.count == 1 {
      var target = nodes[0]
      session.attachFocusRegistration(
        registration,
        explicitUnfocusable: explicitUnfocusable,
        into: &target
      )
      return [target]
    }
    var containerPatch = StylePatch()
    containerPatch.focusable = !explicitUnfocusable
    containerPatch.assigned.insert(.focusable)
    var container = session.makeContainerNode(
      path: path,
      patch: containerPatch,
      provenance: provenance,
      children: nodes
    )
    session.attachFocusRegistration(
      registration,
      explicitUnfocusable: explicitUnfocusable,
      into: &container
    )
    return [container]
  }

  @AppActor
  private func makeRegistration() -> FocusBindingRegistration {
    let store = binding.store
    let targetValue = matchValue
    return FocusBindingRegistration(
      storeID: store.storeID,
      store: store,
      matchesCurrentProgrammaticValue: {
        store.currentValueUntracked() == targetValue
      },
      syncMatchedFromHost: {
        store.setFromHost(targetValue)
      }
    )
  }
}

extension View {
  /// Synchronizes this view's focus state with `binding` when its value equals `value`.
  public func focused<Value: Hashable & Sendable>(
    _ binding: FocusState<Value>.Binding,
    equals value: Value,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> FocusModifierView<Self, Value> {
    FocusModifierView(
      binding: binding,
      equals: value,
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Synchronizes this view's focus state with an optional `FocusState<Value?>` binding when its
  /// wrapped value equals `value`.
  public func focused<Value: Hashable & Sendable>(
    _ binding: FocusState<Value?>.Binding,
    equals value: Value,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> FocusModifierView<Self, Value?> {
    FocusModifierView(
      binding: binding,
      equals: .some(value),
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Synchronizes this view's focus state with a boolean `FocusState<Bool>` binding.
  public func focused(
    _ binding: FocusState<Bool>.Binding,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> FocusModifierView<Self, Bool> {
    FocusModifierView(
      binding: binding,
      equals: true,
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }
}

extension SerenaAppHost {
  internal func reconcileFocusBindingsAfterCommit() {
    var liveStoresByID: [ObjectIdentifier: any AnyFocusBindingStore] = [:]
    var processedPending: Set<ObjectIdentifier> = []
    for entry in orderedFocusRegistrations {
      let store = entry.registration.store
      let storeID = entry.registration.storeID
      liveStoresByID[storeID] = store
      store.attachDirtyTracker(subtreeCache.tracker)
      guard store.hasPendingProgrammaticWrite,
        processedPending.insert(storeID).inserted
      else {
        continue
      }
      applyPendingProgrammaticFocus(for: storeID)
      store.markProgrammaticWriteSynced()
    }
    syncFocusStoresFromHostFocus()

    for (priorID, priorStore) in previousFocusStoresByID where liveStoresByID[priorID] == nil {
      priorStore.syncUnfocusedFromHost()
      priorStore.markProgrammaticWriteSynced()
    }
    previousFocusStoresByID = liveStoresByID
  }

  private func applyPendingProgrammaticFocus(for storeID: ObjectIdentifier) {
    if let match = orderedFocusRegistrations.first(where: {
      $0.registration.storeID == storeID && $0.registration.matchesCurrentProgrammaticValue()
    }) {
      _ = FocusStateMachine.step(
        state: &focusState,
        sequence: &focusSequence,
        event: .focus(SemanticNodeID(match.nodeID.rawValue))
      )
      return
    }
    if let focused = focusState.focusedNodeID,
      let regs = focusRegistrationsByNodeID[NodeID(focused.rawValue)],
      regs.contains(where: { $0.storeID == storeID })
    {
      _ = FocusStateMachine.step(
        state: &focusState,
        sequence: &focusSequence,
        event: .blur
      )
    }
  }

  internal func syncFocusStoresFromHostFocus() {
    let focusedNodeID = focusState.focusedNodeID.map { NodeID($0.rawValue) }
    var syncedStores: Set<ObjectIdentifier> = []
    for entry in orderedFocusRegistrations {
      let storeID = entry.registration.storeID
      guard syncedStores.insert(storeID).inserted else {
        continue
      }
      if let focusedNodeID,
        let focusedRegs = focusRegistrationsByNodeID[focusedNodeID],
        let matched = focusedRegs.first(where: { $0.storeID == storeID })
      {
        matched.syncMatchedFromHost()
      } else {
        entry.registration.store.syncUnfocusedFromHost()
      }
    }
  }
}
