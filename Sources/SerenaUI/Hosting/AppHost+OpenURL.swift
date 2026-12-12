internal import SerenaCore
internal import SerenaHostSPI

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

extension SerenaAppHost {
  internal func reconcileOpenURLHandlersAfterCommit(from result: LoweredRootResult) {
    activeOpenURLHandlers = result.openURLHandlers
  }

  /// Validates and dispatches an incoming deep-link URL string through collected `.onOpenURL`
  /// handlers in innermost-to-outermost order.
  ///
  /// Stops propagation on `.handled` (signaling bring-window-to-front) or `.discarded`, and
  /// continues to enclosing handlers on `.systemAction`.
  @discardableResult
  public func dispatchOpenURL(_ urlString: String) -> OpenURLAction.Result {
    let allowedSchemes = environment.appMetadata.urlSchemes
    guard let safe = OpenURLValidator.validate(urlString, allowedSchemes: allowedSchemes) else {
      lastOpenURLResult = .discarded
      return .discarded
    }
    var outcome: OpenURLAction.Result = .systemAction
    for handler in activeOpenURLHandlers {
      let stepResult = handler.handle(safe)
      switch stepResult {
      case .handled:
        outcome = .handled
        pendingBringToFront = true
        onBringToFrontRequested?()
        notifyWakeNeeded()
      case .discarded:
        outcome = .discarded
      case .systemAction:
        continue
      }
      break
    }
    lastOpenURLResult = outcome
    return outcome
  }

  /// Validates and dispatches an incoming deep-link `URL` through collected `.onOpenURL` handlers.
  @discardableResult
  public func dispatchOpenURL(_ url: URL) -> OpenURLAction.Result {
    dispatchOpenURL(url.absoluteString)
  }

  /// Consumes and clears the pending foreground-activation request flag raised by `.handled` URLs.
  package func consumeBringToFrontRequested() -> Bool {
    guard pendingBringToFront else { return false }
    pendingBringToFront = false
    return true
  }
}
