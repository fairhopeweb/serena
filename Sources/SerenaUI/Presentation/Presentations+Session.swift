internal import SerenaCore

/// A committed presentation owns its dismiss action until withdrawal, pruning, or dismissal.
internal enum PresentationSessionMachine: StateMachine {
  enum State: Sendable, Equatable {
    case hidden
    case presented(StructuralPath, Attempt)
  }

  enum Event: Sendable {
    case present(StructuralPath)
    case withdraw
    case dismiss(Attempt)
  }

  enum Effect: Sendable, Equatable {
    case didDismiss
  }

  static func step(
    state: inout State, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.presented(let current, _), .present(let path)) where current == path:
      break
    case (_, .present(let path)):
      // An item swap invalidates the outgoing content's action without dismissing the sheet.
      state = .presented(path, sequence.next())
    case (.presented(_, let current), .dismiss(let attempt)) where current == attempt:
      state = .hidden
      return .one(.didDismiss)
    case (.presented, .withdraw):
      state = .hidden
      return .one(.didDismiss)
    default:
      break
    }
    return .none
  }
}

@AppActor
internal final class PresentationDismissTracker {
  private var machine = StateMachineRunner<PresentationSessionMachine>(initialState: .hidden)
  private var notify: (@AppActor () -> Void)?

  func reconcile(
    contentPath: StructuralPath?, onDismiss: (@AppActor () -> Void)?,
    in session: inout LoweringSession
  ) {
    guard session.isCommit else { return }
    let layer = session.environmentLayer
    notify = onDismiss.map { callback in
      { @AppActor in layer.withCurrent { callback() } }
    }
    if let contentPath {
      machine.send(.present(contentPath))
    } else {
      withdraw(in: &session)
    }
  }

  func dismissAction(
    isCurrentlyPresented: @escaping @AppActor () -> Bool,
    setDismissed: @escaping @AppActor () -> Void
  ) -> @AppActor () -> Void {
    guard case .presented(_, let attempt) = machine.state else { return {} }
    return {
      guard isCurrentlyPresented(),
        case .one(.didDismiss) = self.machine.send(.dismiss(attempt))
      else { return }
      // Snapshot before writing the binding: its setter may synchronously present another sheet.
      let callback = self.notify
      self.notify = nil
      setDismissed()
      callback?()
    }
  }

  func withdraw(in session: inout LoweringSession) {
    if case .one(.didDismiss) = machine.send(.withdraw), let notify {
      session.collectedPostCommitCallbacks.append(notify)
    }
    notify = nil
  }
}

extension PresentationPortalHelpers {
  @AppActor
  internal static func enqueuePrunedDismissIfNeeded(
    _ entry: AnyObject, into session: inout LoweringSession
  ) {
    (entry as? PresentationDismissTracker)?.withdraw(in: &session)
  }
}
