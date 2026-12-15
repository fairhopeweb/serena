internal import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaRuntime
internal import SerenaUI

/// The desktop supplies focus and input changes. Only the render actor owns the blink timer.
/// Avoid restarting it for unrelated commits, pointer hover or scroll-only presentations.
@AppActor
internal final class DesktopCaretBlink {
  private enum Policy: Equatable {
    case solid
    case blinking(SemanticNodeID, inputRevision: UInt64, resetID: UInt64)
  }

  private var current = Policy.solid
  private var inputRevision: UInt64 = 0

  func observe(_ event: HostEvent) {
    switch event {
    case .ime, .fileDrop, .fileDropResolved(_, .some):
      inputRevision &+= 1
    case .key(let key) where key.isDown:
      inputRevision &+= 1
    case .pointer(let pointer) where pointer.phase == .down:
      inputRevision &+= 1
    default:
      break
    }
  }

  /// Returns true if a solid insertion point should be presented immediately.
  @discardableResult
  func sync(in context: DesktopWindowContext, session: TextInputSessionState? = nil) async -> Bool {
    let app = context.appState.appHost
    let next: Policy
    if let focused = app.focusedNodeID, context.host.windowState.isFocused,
      app.environment.scenePhase == .active, !app.environment.reducedMotion,
      (session ?? app.activeTextInputSession).isActive
    {
      next = .blinking(focused, inputRevision: inputRevision, resetID: app.activeTextInputResetID)
    } else {
      next = .solid
    }
    guard current != next else { return false }
    current = next
    let pipeline = context.appState.renderPipeline
    switch next {
    case .solid:
      await pipeline.resetCaretBlink(wake: nil)
    case .blinking:
      let channel = context.renderChannel
      await pipeline.resetCaretBlink { channel.requestPresent() }
    }
    return true
  }
}
