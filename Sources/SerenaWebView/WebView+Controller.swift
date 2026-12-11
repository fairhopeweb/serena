internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaRuntime
internal import SerenaUI

@AppActor
internal final class WebViewController: PrunableNativeSurfaceController {
  private(set) var surfaceID = NativeSurfaceID.next()
  private var surface: WebViewSurface?
  private var reconciler: NativeSurfaceReconciler?
  private var lastLoadedContent: WebViewContent?
  private(set) var lastNavigationState = WebViewNavigationState()
  private var latestOnNavigationChange: (@AppActor (WebViewNavigationState) -> Void)?
  private var latestOnScriptMessage: (@AppActor (WebViewScriptMessage) -> Void)?
  private var syncExternalURL: (@AppActor (String) -> Void)?

  var driver: (any NativeSurfaceDriver)? { surface }
  var handle: EmbeddedSurfaceHandle { surface?.resource?.handle ?? .invalid }
  var lastError: NativeSurfaceError? { surface?.lastError }

  deinit {
    surface?.retire(from: reconciler)
  }

  func sync(
    desiredContent: WebViewContent,
    configuration: WebViewConfiguration,
    driver resolvedDriver: any WebViewDriver,
    parentWindow: NativeSurfaceHandle?,
    reconciler: NativeSurfaceReconciler?,
    makeWakeClosure: () -> (@Sendable () -> Void),
    onNavigationChange: (@AppActor (WebViewNavigationState) -> Void)?,
    onScriptMessage: (@AppActor (WebViewScriptMessage) -> Void)?,
    syncExternalURL: (@AppActor (String) -> Void)?,
    postCommitCallbacks: inout [@AppActor () -> Void]
  ) {
    self.latestOnNavigationChange = onNavigationChange
    self.latestOnScriptMessage = onScriptMessage
    self.syncExternalURL = syncExternalURL

    if surface?.driver !== resolvedDriver || surface?.configuration != configuration
      || self.reconciler !== reconciler || surface?.parentWindow != parentWindow
    {
      dismantleIfNeeded()
      let created = WebViewSurface(
        id: surfaceID, driver: resolvedDriver, configuration: configuration,
        parentWindow: parentWindow, initialContent: desiredContent
      )
      self.surface = created
      self.reconciler = reconciler
      lastLoadedContent = desiredContent
      lastNavigationState = WebViewNavigationState()
      let wake = makeWakeClosure()
      if let reconciler, created.requiresThread0 {
        reconciler.enqueueThread0Command { [weak created, weak reconciler] in
          guard let created, let reconciler else { return }
          if created.create(reconciler: reconciler, wake: wake) { wake() }
        }
        return
      }
      created.create(reconciler: reconciler, wake: wake)
    } else if let surface, lastLoadedContent != desiredContent,
      let navigation = surface.request(desiredContent)
    {
      lastLoadedContent = desiredContent
      guard case .load(let attempt) = navigation else { return }
      if let reconciler, surface.requiresThread0 {
        let wake = makeWakeClosure()
        reconciler.enqueueThread0Command { [weak surface] in
          if surface?.load(desiredContent, attempt: attempt) == true { wake() }
        }
      } else {
        surface.load(desiredContent, attempt: attempt)
      }
    }
    pollDriverEvents(into: &postCommitCallbacks)
  }

  func pollEventsNow() {
    var callbacks: [@AppActor () -> Void] = []
    pollDriverEvents(into: &callbacks)
    for callback in callbacks {
      callback()
    }
  }

  private func pollDriverEvents(into callbacks: inout [@AppActor () -> Void]) {
    guard let resource = surface?.settledResource else { return }
    defer { withExtendedLifetime(resource) {} }
    let nav = resource.driver.navigationState(for: resource.handle)
    if nav != lastNavigationState {
      let prevURL = lastNavigationState.currentURL
      lastNavigationState = nav
      if let nextURL = nav.currentURL, nextURL != prevURL,
        case .url(let requestedURL)? = lastLoadedContent,
        nextURL != requestedURL,
        let syncURL = syncExternalURL
      {
        lastLoadedContent = .url(nextURL)
        callbacks.append { syncURL(nextURL) }
      }
      if let onNav = latestOnNavigationChange {
        callbacks.append { onNav(nav) }
      }
    }
    let messages = resource.driver.pollScriptMessages(for: resource.handle)
    if !messages.isEmpty, let onMsg = latestOnScriptMessage {
      callbacks.append {
        for message in messages {
          onMsg(message)
        }
      }
    }
  }

  func dismantleIfNeeded() {
    guard let active = surface else { return }
    surface = nil
    let previous = reconciler
    reconciler = nil
    // A late bind or unbind must never target the next mount, even on the same reconciler.
    surfaceID = .next()
    active.retire(from: previous)
  }

  func dismantleOnPrune(reconciler _: NativeSurfaceReconciler?) {
    dismantleIfNeeded()
  }
}
