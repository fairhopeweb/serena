public import Observation
public import SerenaCore
public import SerenaHostSPI
public import SerenaLayout
public import SerenaRender
public import SerenaRuntime
internal import SerenaUI
private import Synchronization

private final class WebViewWakeRelay: Sendable {
  let host = Mutex<(@Sendable () -> Void)?>(nil)
}

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

/// A reusable tab. Load before mounting to set its initial content. A controller can be mounted
/// in one host window at a time. Its document survives detachment until close or deallocation.
@AppActor
@Observable
public final class WebViewController {
  public let configuration: WebViewConfiguration
  public private(set) var isClosed = false
  public var onPopupCreated: (@AppActor (WebViewController, WebViewNavigationRequest) -> Bool)?
  private(set) var desiredContent: WebViewContent
  @ObservationIgnored private var relay = WebViewWakeRelay()
  @ObservationIgnored private var pendingCommands: [WebViewCommand] = []
  @ObservationIgnored private var isDetached = false
  private(set) var surfaceID = NativeSurfaceID.next()
  @ObservationIgnored private var surface: WebViewSurface?
  @ObservationIgnored private var reconciler: NativeSurfaceReconciler?
  private var lastLoadedContent: WebViewContent?
  private(set) var lastNavigationState = WebViewNavigationState()
  private var latestOnNavigationChange: (@AppActor (WebViewNavigationState) -> Void)?
  private var latestOnScriptMessage: (@AppActor (WebViewScriptMessage) -> Void)?
  private var syncExternalURL: (@AppActor (String) -> Void)?

  var driver: (any NativeSurfaceDriver)? { surface }
  var handle: EmbeddedSurfaceHandle { surface?.resource?.handle ?? .invalid }
  public var lastError: NativeSurfaceError? {
    _ = lastNavigationState
    return surface?.lastError
  }
  public var url: URL? { lastNavigationState.currentURL.flatMap { URL(string: $0) } }
  public var title: String { lastNavigationState.title }
  public var isLoading: Bool { lastNavigationState.isLoading }
  public var estimatedProgress: Double { lastNavigationState.estimatedProgress }
  public var canGoBack: Bool { lastNavigationState.canGoBack }
  public var canGoForward: Bool { lastNavigationState.canGoForward }
  public var pageZoom: Double { lastNavigationState.pageZoom }
  public var underPageBackgroundColor: Color? { lastNavigationState.underPageBackgroundColor }
  public var capabilities: WebViewCapabilities { surface?.driver.capabilities ?? [] }

  public init(
    content: WebViewContent = .url("about:blank"),
    configuration: WebViewConfiguration = .init()
  ) {
    self.configuration = configuration
    self.desiredContent = content
  }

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
    guard !isClosed else { return }
    let hostWake = makeWakeClosure()
    let reattaching = isDetached
    isDetached = false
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
      relay.host.withLock { $0 = hostWake }
      let wake = driverWake(for: created)
      let popup = popupHandler(for: created)
      if let reconciler, created.requiresThread0 {
        reconciler.enqueueThread0Command { [weak created, weak reconciler] in
          guard let created, let reconciler else { return }
          if created.create(reconciler: reconciler, wake: wake, popup: popup) { wake() }
        }
        return
      }
      created.create(reconciler: reconciler, wake: wake, popup: popup)
    } else {
      relay.host.withLock { $0 = hostWake }
      if reattaching, let surface, let resource = surface.resource {
        reconciler?.bind(id: surfaceID, driver: surface, handle: resource.handle)
      }
      if lastLoadedContent != desiredContent { request(desiredContent) }
    }
    pollDriverEvents(into: &postCommitCallbacks)
  }

  private func driverWake(for source: WebViewSurface) -> @Sendable () -> Void {
    { [weak self, weak source, weak relay] in
      guard let relay else { return }
      if let wake = relay.host.withLock({ $0 }) {
        wake()
      } else {
        Task { @AppActor [weak self, weak source] in
          guard let self, let source, self.surface === source else { return }
          self.pollEventsNow()
        }
      }
    }
  }

  private func request(_ desiredContent: WebViewContent) {
    if let surface, let navigation = surface.request(desiredContent) {
      lastLoadedContent = desiredContent
      guard case .load(let attempt) = navigation else { return }
      if let reconciler, surface.requiresThread0 {
        let wake = driverWake(for: surface)
        reconciler.enqueueThread0Command { [weak surface] in
          if surface?.load(desiredContent, attempt: attempt) == true { wake() }
        }
      } else {
        surface.load(desiredContent, attempt: attempt)
      }
    }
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
    let commands = pendingCommands
    pendingCommands.removeAll()
    for command in commands { resource.driver.perform(command, in: resource.handle) }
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
    guard !isDetached else { return }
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
    relay = WebViewWakeRelay()
    let previous = reconciler
    reconciler = nil
    // A late bind or unbind must never target the next mount, even on the same reconciler.
    surfaceID = .next()
    active.retire(from: previous)
  }

  func detach() {
    guard !isDetached else { return }
    isDetached = true
    relay.host.withLock { $0 = nil }
    latestOnNavigationChange = nil
    latestOnScriptMessage = nil
    syncExternalURL = nil
    if let surface { reconciler?.forgetPlacement(id: surfaceID, driver: surface) }
    if let resource = surface?.resource {
      resource.driver.perform(.detach, in: resource.handle)
    }
  }

  public func close() {
    isClosed = true
    pendingCommands.removeAll()
    onPopupCreated = nil
    latestOnNavigationChange = nil
    latestOnScriptMessage = nil
    syncExternalURL = nil
    dismantleIfNeeded()
  }

  private func popupHandler(for source: WebViewSurface)
    -> @Sendable (EmbeddedSurfaceHandle, WebViewNavigationRequest) -> Void
  {
    let driver = source.driver
    return { [weak self, weak source, weak driver] handle, request in
      guard let driver else { return }
      let resource = WebViewSurface.Resource(driver: driver, handle: handle)
      Task { @AppActor [weak self, weak source] in
        guard let self, let source, self.surface === source, let callback = self.onPopupCreated
        else { return }
        let child = WebViewController(configuration: source.configuration)
        let adopted = WebViewSurface(
          id: child.surfaceID, adopting: resource, configuration: source.configuration,
          parentWindow: source.parentWindow
        )
        child.surface = adopted
        child.lastLoadedContent = child.desiredContent
        child.reconciler = self.reconciler
        child.isDetached = true
        child.reconciler?.bind(id: child.surfaceID, driver: adopted, handle: handle)
        guard adopted.resource != nil else { return }
        driver.setWake(child.driverWake(for: adopted), in: handle)
        driver.installPopupHandler(in: handle, handler: child.popupHandler(for: adopted))
        child.pollEventsNow()
        if !callback(child, request) { child.close() }
      }
    }
  }
}

extension WebViewController {
  public func load(_ content: WebViewContent) {
    guard !isClosed else { return }
    desiredContent = content
    request(content)
    pollEventsNow()
  }

  private func send(_ command: WebViewCommand) {
    guard !isClosed else { return }
    guard let resource = surface?.settledResource else {
      if lastError == nil { pendingCommands.append(command) }
      return
    }
    resource.driver.perform(command, in: resource.handle)
    pollEventsNow()
  }

  public func goBack() { send(.back) }
  public func goForward() { send(.forward) }
  public func reload(ignoreCache: Bool = false) { send(.reload(ignoreCache: ignoreCache)) }
  public func stopLoading() { send(.stopLoading) }

  public func setPageZoom(_ zoom: Double) {
    guard zoom.isFinite, zoom > 0 else { return }
    send(.pageZoom(zoom))
  }

  public func setObscuredContentInsets(_ insets: EdgeInsets) {
    guard
      [insets.top, insets.leading, insets.bottom, insets.trailing].allSatisfy({
        $0.isFinite && $0 >= 0
      })
    else { return }
    send(.obscuredInsets(insets))
  }

  /// On macOS only the opt-in WebKitPrivateSPI trait enables background changes.
  public func setDrawsBackground(_ enabled: Bool) { send(.background(enabled)) }

  public func evaluateJavaScript(
    _ script: String, in world: WebViewContentWorld = .page
  ) async throws -> WebViewJSValue {
    try await evaluate(script, arguments: nil, in: world)
  }

  public func callAsyncJavaScript(
    _ body: String, arguments: [String: WebViewJSValue] = [:],
    in world: WebViewContentWorld = .page
  ) async throws -> WebViewJSValue {
    try await evaluate(body, arguments: arguments, in: world)
  }

  private func evaluate(
    _ script: String, arguments: [String: WebViewJSValue]?, in world: WebViewContentWorld
  ) async throws -> WebViewJSValue {
    try Task.checkCancellation()
    guard let surface, let handle = surface.settledResource?.handle else {
      throw lastError ?? .invalidHandle
    }
    try world.validate(for: surface.driver.capabilities)
    let value = try await surface.driver.evaluate(
      script, arguments: arguments, world: world, in: handle
    )
    try Task.checkCancellation()
    guard surface === self.surface, handle == self.handle else { throw CancellationError() }
    return value
  }

  public func captureSnapshot(rect: LayoutRect? = nil) async throws -> RGBA8Framebuffer {
    try Task.checkCancellation()
    if let rect,
      !(rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite
        && rect.width > 0 && rect.height > 0)
    {
      throw NativeSurfaceError.snapshotFailed("Invalid snapshot rectangle")
    }
    guard let surface, let handle = surface.settledResource?.handle else {
      throw lastError ?? .invalidHandle
    }
    let image = await surface.driver.snapshot(rect: rect, in: handle)
    try Task.checkCancellation()
    guard surface === self.surface, handle == self.handle else { throw CancellationError() }
    guard let image else { throw NativeSurfaceError.snapshotFailed("Snapshot unavailable") }
    return RGBA8Framebuffer(width: image.width, height: image.height, bytes: image.rgba)
  }
}

/// A view slot can switch between pooled tabs without reusing the previous tab's controller.
@AppActor
internal final class WebViewMount: PrunableNativeSurfaceController {
  private let owned = WebViewController()
  private weak var current: WebViewController?

  func select(_ external: WebViewController?, committing: Bool) -> WebViewController {
    let selected = external ?? owned
    if committing && current !== selected {
      disappear()
      current = selected
    }
    return selected
  }

  func disappear(_ controller: WebViewController? = nil) {
    guard let active = current, controller == nil || controller === active else { return }
    if active === owned { owned.dismantleIfNeeded() } else { active.detach() }
    current = nil
  }

  func dismantleOnPrune(reconciler _: NativeSurfaceReconciler?) { disappear() }
}
