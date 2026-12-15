internal import SerenaHostSPI
internal import SerenaRuntime
internal import SerenaUI
private import Synchronization

/// Each window instance owns a mailbox. Retaining an environment action across a close
/// cannot affect a later incarnation, even if its scene ID and native handle are reused.
internal final class DesktopWindowBridge: Sendable {
  private struct State: Sendable {
    var geometry: WindowGeometry
    var pending: [WindowControlRequest] = []
    var closed = false
  }

  private let state: Mutex<State>
  private let wake: (any WindowWakeHandle)?
  private let onResignKey: (@AppActor () -> Void)?
  @AppActor private var previousFocus: Bool?

  init(
    geometry: WindowGeometry = .init(), wake: (any WindowWakeHandle)? = nil,
    onResignKey: (@AppActor () -> Void)? = nil
  ) {
    self.state = Mutex(State(geometry: geometry))
    self.wake = wake
    self.onResignKey = onResignKey
  }

  @AppActor
  func controller(for appHost: SerenaAppHost<AnyView>) -> WindowController {
    WindowController(
      read: { [weak self] in self?.state.withLock { $0.geometry } ?? .init() },
      dispatch: { [weak self] in self?.enqueue($0) },
      blur: { [weak self, weak appHost] in
        guard self?.state.withLock({ $0.closed }) == false else { return }
        appHost?.endEditing()
      }
    )
  }

  @AppActor
  func focusChanged(_ focused: Bool) {
    guard previousFocus != focused else { return }
    previousFocus = focused
    if !focused, !state.withLock({ $0.closed }) { onResignKey?() }
  }

  func refresh(_ host: any LiveWindowHost) {
    let geometry = host.windowGeometry()
    state.withLock { if !$0.closed { $0.geometry = geometry } }
  }

  private func enqueue(_ request: WindowControlRequest) {
    let shouldWake = state.withLock { state in
      guard !state.closed else { return false }
      state.pending.append(request)
      return state.pending.count == 1
    }
    if shouldWake { wake?.wake() }
  }

  var hasPending: Bool { state.withLock { !$0.pending.isEmpty } }

  func apply(to context: DesktopWindowContext, bringToFront: (Bool, Bool) -> Void) {
    var pending: [WindowControlRequest] = []
    state.withLock { swap(&$0.pending, &pending) }
    guard !pending.isEmpty else { return }
    let host = context.host
    for request in pending {
      switch request {
      case .toggleFullScreen: host.toggleFullScreen()
      case .bringToFront(let unhide, let deminiaturize):
        bringToFront(unhide, deminiaturize)
      case .endEditing: host.endEditing()
      case .setFrame(let frame, let animated):
        host.setFrame(frame, animated: animated)
        let ws = host.windowState
        _ = context.shellControls.updateWindowGeometry(ws)
        if context.usedHardwareSurface && !ws.isSurfacePaused {
          context.renderChannel.requestResizeAndPresent(
            width: ws.pixelWidth, height: ws.pixelHeight, clearReconfigureRetry: true)
        }
      case .close:
        context.controller.requestClose(windowID: context.windowID)
        return
      }
    }
    refresh(host)
  }

  func close() {
    state.withLock { $0 = State(geometry: .init(), closed: true) }
  }
}

extension DesktopWindowContext {
  /// Only a successful native reveal may resume a prewarmed surface. Keep the
  /// accessibility adapter and panel controller in step with that same host snapshot.
  func syncVisibility(_ panels: DesktopPanelQueue) {
    let visible = host.windowState.isVisible
    updateRenderVisibility(.visibilityChanged(visible))
    refreshAccessibilityWindow()
    if descriptor.isOverlayPanel { panels.setVisibility(visible, for: descriptor.id) }
    if visible {
      host.requestRedraw()
      renderChannel.requestPresent()
    }
  }
}

extension DesktopLifecycle {
  func applyWindowCommands(_ context: DesktopWindowContext, session: Session) {
    context.appState.windowBridge.apply(to: context) { unhide, deminiaturize in
      bringToFront(context, session: session, unhide: unhide, deminiaturize: deminiaturize)
    }
  }

  func bringToFront(
    _ context: DesktopWindowContext, session: Session,
    unhide: Bool = true, deminiaturize: Bool = true
  ) {
    let owner = context.descriptor.ownership.flatMap { ownerHost(for: $0) }
    guard context.descriptor.ownership == nil || owner != nil else { return }
    let wasVisible = context.host.windowState.isVisible
    context.host.bringToFront(unhide: unhide, deminiaturize: deminiaturize)
    guard context.host.windowState.isVisible else { return }
    if !wasVisible, case .child = context.descriptor.ownership {
      context.host.setParentWindow(owner)
    }
    context.syncVisibility(session.daemon.panelQueue)
  }

  /// Startup opens native hosts before bootstrapping their roots, so a panel may be
  /// declared before its owner. Requiring a regular owner rules out attachment cycles.
  func ownerHost(for ownership: OverlayOwnership) -> (any LiveWindowHost)? {
    let id = ownership.ownerWindowID
    if let owner = activeSlots.first(where: { $0.context.windowID == id }) {
      let context = owner.context
      guard !context.descriptor.isOverlayPanel, !context.shouldStop,
        !context.host.windowState.hasPendingCloseRequest
      else { return nil }
      return context.host
    }
    return initialHosts.first {
      $0.windowID == id && !$0.descriptor.isOverlayPanel && $0.host.windowState.isOpen
    }?.host
  }

  /// Detach children before the parent orders out. Independent panels are also removed
  /// from routing and drained so their tasks and surfaces stop on owner close or quit.
  func cancelOwnedPanels(_ session: Session, closingAll: Bool) {
    for index in activeSlots.indices.reversed() {
      guard let owner = activeSlots[index].context.descriptor.ownership,
        closingAll || ownerHost(for: owner) == nil
      else { continue }
      detach(activeSlots.remove(at: index), session: session)
    }
    if let opening, let owner = opening.descriptor.ownership,
      !controller.isCloseRequested(for: opening.windowID),
      closingAll || ownerHost(for: owner) == nil
    {
      controller.requestClose(windowID: opening.windowID)
      if opening.host.windowState.isVisible { opening.host.setVisible(false) }
      startup?.cancel()
    }
  }
}
