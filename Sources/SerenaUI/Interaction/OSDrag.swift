private import SerenaA11y
internal import SerenaCore
public import SerenaHostSPI
internal import SerenaRuntime

internal struct FileDropTarget {
  var key = LifecycleModifierKey.placeholder
  let kinds: Set<FileDropKind>
  let isTargeted: Binding<Bool>?
  var destinationID: (@AppActor () -> AnyHashable)?
  var perform: @AppActor (FileDropEvent) -> Void
}

extension View {
  /// Receive a matching offer when this is the topmost destination at the drop point.
  /// For a view shared by several documents, return the current document's identity from
  /// `destinationID`. A promised file is discarded if this value changes before delivery.
  /// Use a generation that advances on each switch to invalidate even a round trip.
  /// File paths and raw pasteboard data should be treated as untrusted input.
  public func onFileDrop(
    of kinds: Set<FileDropKind> = [.file],
    isTargeted: Binding<Bool>? = nil,
    destinationID: (@AppActor () -> AnyHashable)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    perform: @escaping @AppActor (FileDropEvent) -> Void
  ) -> some View {
    let target = FileDropTarget(
      kinds: kinds, isTargeted: isTargeted, destinationID: destinationID, perform: perform
    )
    return LifecycleModifierView(
      kind: .onFileDrop(target), fileID: fileID, line: line, column: column
    ) { self }
  }

  /// Offer a file or pasteboard representation to other applications on a primary mouse drag.
  public func osDraggable(_ payload: OSDragPayload) -> some View {
    LifecycleModifierView(kind: .osDrag(payload)) { self }
  }
}

private enum OSDragSourceMachine: PureStateMachine {
  enum State: Sendable {
    case idle
    case armed(NodeID, SIMD2<Float>, OSDragPayload)
  }

  enum Event: Sendable {
    case press(NodeID, SIMD2<Float>, OSDragPayload)
    case move(SIMD2<Float>)
    case cancel
  }

  static func step(state: inout State, event: Event) -> Effects<OSDragPayload> {
    switch event {
    case .press(let node, let point, let payload):
      state = .armed(node, point, payload)
    case .move(let point):
      guard case .armed(_, let start, let payload) = state else { return .none }
      let distance = point - start
      guard distance.x * distance.x + distance.y * distance.y >= 16 else { return .none }
      state = .idle
      return .one(payload)
    case .cancel:
      state = .idle
    }
    return .none
  }
}

@AppActor
internal final class OSDragCoordinator {
  enum Action {
    case hover
    case reserve(Attempt)
    case deliver(FileDropEvent)
  }

  struct Destination: Equatable {
    let node: NodeID
    let key: LifecycleModifierKey
    let kinds: Set<FileDropKind>
    let identity: AnyHashable?

    @AppActor
    func target(in handlers: [NodeID: [FileDropTarget]]) -> FileDropTarget? {
      guard let targets = handlers[node], targets.indices.contains(key.occurrence) else {
        return nil
      }
      let target = targets[key.occurrence]
      guard target.key == key, target.kinds == kinds, target.destinationID?() == identity
      else { return nil }
      return target
    }
  }

  struct Reservation {
    let attempt: Attempt
    let offer: FileDragEvent
    let observer: Attempt
    /// A window-level observer may receive a drop outside all view destinations.
    let destination: Destination?
  }

  private var pending: Reservation?
  private var current: Destination?
  private var targeted: Binding<Bool>?
  private var source: OSDragSourceMachine.State = .idle
  private var sourceAttempts = AttemptSequence()
  private var attempts = AttemptSequence()
  private var observers = AttemptSequence()

  var windowObserver: Attempt { observers.current }
  func windowObserverChanged() {
    _ = observers.next()
    if pending?.destination == nil { revokeReservation() }
  }

  private func revokeReservation() {
    let cancellation = pending?.offer.cancellation
    pending = nil
    cancellation?.discard()
  }

  func beginPick() -> Attempt {
    revokeReservation()
    return attempts.next()
  }

  func accepts(_ attempt: Attempt) -> Bool { attempts.current == attempt }

  func reserve(_ reservation: Reservation) {
    pending = reservation
  }

  func takeReservation(_ attempt: Attempt) -> Reservation? {
    guard pending?.attempt == attempt else { return nil }
    _ = pending?.offer.cancellation?.accept()
    defer { pending = nil }
    return pending
  }

  func update(_ next: Destination?, target: FileDropTarget? = nil) {
    guard next != current else { return }
    targeted?.wrappedValue = false
    current = next
    targeted = target?.isTargeted
    targeted?.wrappedValue = true
  }

  func reconcile(
    handlers: [NodeID: [FileDropTarget]], sources: [NodeID: OSDragPayload],
    isInteractive: (NodeID) -> Bool
  ) {
    func revoked(_ destination: Destination) -> Bool {
      destination.target(in: handlers) == nil || !isInteractive(destination.node)
    }
    if let current, revoked(current) { update(nil) }
    if let destination = pending?.destination, revoked(destination) { revokeReservation() }
    // A pending hit test may refer to the previous commit. A pressed source must keep its
    // identity, offered data and eligibility until the native drag actually starts.
    _ = attempts.next()
    _ = sourceAttempts.next()
    if case .armed(let node, _, let payload) = source,
      sources[node] != payload || !isInteractive(node)
    {
      cancelSource()
    }
  }

  func cancel() {
    cancelSource()
    _ = beginPick()
    update(nil)
  }

  func beginSourcePick() -> Attempt { sourceAttempts.next() }
  func acceptsSource(_ attempt: Attempt) -> Bool { sourceAttempts.current == attempt }

  func cancelSource() {
    _ = sourceAttempts.next()
    _ = OSDragSourceMachine.step(state: &source, event: .cancel)
  }

  func arm(_ node: NodeID, payload: OSDragPayload, at point: SIMD2<Float>) {
    _ = OSDragSourceMachine.step(state: &source, event: .press(node, point, payload))
  }

  func move(to point: SIMD2<Float>, beginDrag: (OSDragPayload) -> Void) {
    OSDragSourceMachine.step(state: &source, event: .move(point)).forEachEffect(beginDrag)
  }
}

extension SerenaAppHost {
  internal func reconcileOSDragAfterCommit(in root: LoweredNode) {
    lifecycle.drag.reconcile(
      handlers: lifecycle.fileDropHandlers, sources: lifecycle.dragSources
    ) { id in
      allowsDragHit(id, in: root)
        && tables.isEffectivelyInteractive(
          SemanticNodeID(id.rawValue), session: session, subtreeCache: subtreeCache
        )
    }
  }

  /// Hit testing can be disabled independently of accessibility. Validate the retained
  /// destination's branch on commits without picking whatever moved into the drop point.
  private func allowsDragHit(_ id: NodeID, in root: LoweredNode) -> Bool {
    var stack = [root]
    while let node = stack.popLast() {
      guard node.descriptor.visual.allowsHitTesting else { continue }
      if node.descriptor.id == id { return true }
      stack.append(contentsOf: node.children)
    }
    return false
  }

  internal func routeFileDrag(_ drag: FileDragEvent, action: OSDragCoordinator.Action) async {
    var cancellation = drag.cancellation
    defer { cancellation?.discard() }
    if let cancellation {
      guard case .reserve(let token) = action, token == cancellation.attempt else { return }
    }
    let coordinator = lifecycle.drag
    let attempt = coordinator.beginPick()
    guard !isCloseRequested else { return }
    let observer = coordinator.windowObserver
    // A document can change even without a commit while the render actor picks the node.
    var identities: [NodeID: [AnyHashable?]] = [:]
    if case .reserve = action {
      identities = lifecycle.fileDropHandlers.mapValues { $0.map { $0.destinationID?() } }
    }
    let destination = await pickFileDestination(drag)
    guard coordinator.accepts(attempt), !isCloseRequested else { return }
    switch action {
    case .hover:
      coordinator.update(destination, target: destination?.target(in: lifecycle.fileDropHandlers))
    case .reserve(let token):
      coordinator.update(nil)
      if let destination {
        guard let ids = identities[destination.node],
          ids.indices.contains(destination.key.occurrence),
          ids[destination.key.occurrence] == destination.identity
        else { return }
      } else if onFileDrop == nil || observer != coordinator.windowObserver {
        return
      }
      coordinator.reserve(
        .init(attempt: token, offer: drag, observer: observer, destination: destination)
      )
      cancellation = nil
    case .deliver(let drop):
      coordinator.update(nil)
      destination?.target(in: lifecycle.fileDropHandlers)?.perform(drop)
      if observer == coordinator.windowObserver { onFileDrop?(drop) }
    }
  }

  private func pickFileDestination(_ drag: FileDragEvent) async -> OSDragCoordinator.Destination? {
    guard !lifecycle.fileDropHandlers.isEmpty else { return nil }
    let result = await session.pipeline.pick(at: drag.position)
    guard let top = effectiveHits(from: result.hits).first else { return nil }
    return firstAncestor(from: top.nodeID) { id in
      guard
        let target = lifecycle.fileDropHandlers[id]?.first(where: {
          !$0.kinds.isDisjoint(with: drag.kinds)
        })
      else { return nil }
      return .init(
        node: id, key: target.key, kinds: target.kinds, identity: target.destinationID?()
      )
    }
  }

  /// A completed provider has no authority to choose a destination at its coordinates.
  internal func resolveFileDrop(_ token: Attempt, drop: FileDropEvent?) {
    let receipt = drop?.receipt
    defer { receipt?.discard() }
    guard !isCloseRequested, receipt == nil || receipt?.attempt == token,
      let pending = lifecycle.drag.takeReservation(token), var drop,
      pending.offer.position == drop.position
    else { return }
    let commonKinds = pending.offer.kinds.intersection(drop.kinds)
    guard !commonKinds.isEmpty else { return }
    let target: FileDropTarget?
    if let destination = pending.destination {
      target = destination.target(in: lifecycle.fileDropHandlers)
      guard target?.kinds.isDisjoint(with: commonKinds) == false,
        tables.isEffectivelyInteractive(
          SemanticNodeID(destination.node.rawValue), session: session, subtreeCache: subtreeCache
        )
      else { return }
    } else {
      guard pending.observer == lifecycle.drag.windowObserver, onFileDrop != nil else { return }
      target = nil
    }
    guard receipt?.accept() != false else { return }
    drop.receipt = nil
    target?.perform(drop)
    if pending.observer == lifecycle.drag.windowObserver { onFileDrop?(drop) }
  }

  internal func routeOutboundDrag(_ pointer: PointerEvent) async {
    guard let bridge = nativeDropBridge, !isCloseRequested else { return }
    let coordinator = lifecycle.drag
    switch pointer.phase {
    case .down:
      coordinator.cancelSource()
      guard !lifecycle.dragSources.isEmpty, (pointer.button ?? .primary) == .primary else { return }
      let attempt = coordinator.beginSourcePick()
      let result = await session.pipeline.pick(at: pointer.position)
      guard coordinator.acceptsSource(attempt), let top = effectiveHits(from: result.hits).first,
        let node = firstAncestor(
          from: top.nodeID,
          matching: {
            lifecycle.dragSources[$0] == nil ? nil : $0
          }),
        let payload = lifecycle.dragSources[node]
      else { return }
      coordinator.arm(node, payload: payload, at: pointer.position)
    case .moved:
      coordinator.move(to: pointer.position) { payload in
        pointerArena.gestureHost.suppressChildPress = true
        bridge.beginDrag(payload)
      }
    case .up, .cancelled:
      coordinator.cancelSource()
    case .entered, .exited:
      break
    }
  }
}
