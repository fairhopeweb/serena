private import SerenaA11y
internal import SerenaCore
public import SerenaHostSPI
internal import SerenaRuntime

internal struct FileDropTarget {
  let kinds: Set<FileDropKind>
  let isTargeted: Binding<Bool>?
  var perform: @AppActor (FileDropEvent) -> Void
}

extension View {
  /// Receive a matching offer when this is the topmost destination at the drop point.
  /// File paths and raw pasteboard data should be treated as untrusted input.
  public func onFileDrop(
    of kinds: Set<FileDropKind> = [.file],
    isTargeted: Binding<Bool>? = nil,
    perform: @escaping @AppActor (FileDropEvent) -> Void
  ) -> some View {
    let target = FileDropTarget(kinds: kinds, isTargeted: isTargeted, perform: perform)
    return LifecycleModifierView(kind: .onFileDrop(target)) { self }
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
  struct Destination: Equatable {
    let node: NodeID
    let index: Int
  }

  private var current: Destination?
  private var targeted: Binding<Bool>?
  private var source: OSDragSourceMachine.State = .idle
  private var sourceAttempts = AttemptSequence()
  private var attempts = AttemptSequence()

  func beginPick() -> Attempt { attempts.next() }
  func accepts(_ attempt: Attempt) -> Bool { attempts.current == attempt }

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
    if let current,
      handlers[current.node]?.indices.contains(current.index) != true
        || !isInteractive(current.node)
    {
      update(nil)
    }
    // A pending hit test may refer to the previous commit. A pressed source must keep its
    // identity, offered data and eligibility until the native drag actually starts.
    _ = sourceAttempts.next()
    if case .armed(let node, _, let payload) = source,
      sources[node] != payload || !isInteractive(node)
    {
      cancelSource()
    }
  }

  func cancel() {
    cancelSource()
    _ = attempts.next()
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

  func move(to point: SIMD2<Float>, bridge: any NativeDropBridge) {
    OSDragSourceMachine.step(state: &source, event: .move(point)).forEachEffect {
      bridge.beginDrag($0)
    }
  }
}

extension SerenaAppHost {
  internal func reconcileOSDragAfterCommit() {
    lifecycle.drag.reconcile(
      handlers: lifecycle.fileDropHandlers, sources: lifecycle.dragSources
    ) { id in
      tables.isEffectivelyInteractive(
        SemanticNodeID(id.rawValue), session: session, subtreeCache: subtreeCache
      )
    }
  }

  internal func routeFileDrag(_ drag: FileDragEvent, drop: FileDropEvent? = nil) async {
    let coordinator = lifecycle.drag
    let attempt = coordinator.beginPick()
    guard !isCloseRequested, !lifecycle.fileDropHandlers.isEmpty else {
      coordinator.update(nil)
      return
    }
    let result = await session.pipeline.pick(at: drag.position)
    guard coordinator.accepts(attempt), !isCloseRequested else { return }
    guard let top = effectiveHits(from: result.hits).first,
      let destination: OSDragCoordinator.Destination = firstAncestor(
        from: top.nodeID,
        matching: {
          id in
          guard
            let index = lifecycle.fileDropHandlers[id]?.firstIndex(where: {
              !$0.kinds.isDisjoint(with: drag.kinds)
            })
          else { return nil }
          return .init(node: id, index: index)
        }), let targets = lifecycle.fileDropHandlers[destination.node]
    else {
      coordinator.update(nil)
      return
    }
    let target = targets[destination.index]
    if let drop {
      coordinator.update(nil)
      target.perform(drop)
    } else {
      coordinator.update(destination, target: target)
    }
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
      coordinator.move(to: pointer.position, bridge: bridge)
    case .up, .cancelled:
      coordinator.cancelSource()
    case .entered, .exited:
      break
    }
  }
}
