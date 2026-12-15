internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaUI
private import Synchronization

/// A mount is its own creation fence. A navigation can supersede another navigation within
/// the same mount, but a retired mount can never publish again.
private enum WebViewLifecycle: StateMachine {
  enum State: Sendable {
    case creating(WebViewContent)
    case compilingRules(WebViewSurface.Resource, Attempt, pendingContent: WebViewContent)
    case initialLoad
    case failed(NativeSurfaceError)
    case ready(WebViewSurface.Resource, NativeSurfaceError?)
    case loading(WebViewSurface.Resource, Attempt)
    case retired

    var resource: WebViewSurface.Resource? {
      switch self {
      case .ready(let resource, _), .loading(let resource, _): resource
      default: nil
      }
    }
  }

  enum Event: Sendable {
    case beginRules(WebViewSurface.Resource)
    case compiled(Attempt, Bool)
    case beginInitialLoad
    case created(WebViewSurface.Resource, NativeSurfaceError?)
    case failed(NativeSurfaceError)
    case request(WebViewContent)
    case loaded(Attempt, NativeSurfaceError?)
    case retire
  }

  enum Effect: Sendable {
    case compile(Attempt)
    case initialLoad(WebViewContent)
    case publish
    case navigation(WebViewSurface.Navigation)
    case release(WebViewSurface.Resource)
  }

  static func step(
    state: inout State, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.creating, .request(let content)):
      state = .creating(content)
      return .one(.navigation(.coalesced))
    case (.creating(let content), .beginRules(let resource)):
      let attempt = sequence.next()
      state = .compilingRules(resource, attempt, pendingContent: content)
      return .one(.compile(attempt))
    case (.compilingRules(let resource, let active, _), .request(let content)):
      state = .compilingRules(resource, active, pendingContent: content)
      return .one(.navigation(.coalesced))
    case (.compilingRules(let resource, let active, let content), .compiled(let attempt, let ok))
    where active == attempt:
      guard ok else {
        state = .failed(.ruleCompilationFailed)
        return .one(.release(resource))
      }
      state = .initialLoad
      return .one(.initialLoad(content))
    case (.creating(let content), .beginInitialLoad):
      state = .initialLoad
      return .one(.initialLoad(content))
    case (.initialLoad, .created(let resource, let error)):
      state = .ready(resource, error)
    case (.creating, .failed(let error)):
      state = .failed(error)
    case (.ready(let resource, _), .request), (.loading(let resource, _), .request):
      let attempt = sequence.next()
      state = .loading(resource, attempt)
      return .one(.navigation(.load(attempt)))
    case (.loading(let resource, let active), .loaded(let attempt, let error))
    where active == attempt:
      state = .ready(resource, error)
    case (.compilingRules(let resource, _, _), .retire):
      state = .retired
      return .one(.release(resource))
    case (_, .retire):
      let resource = state.resource
      state = .retired
      if let resource { return .one(.release(resource)) }
      return .none
    default:
      return .none
    }
    return .one(.publish)
  }
}

/// Single-surface binding shared by the controller and the reconciler. Either can retire the
/// binding. Only the last lease on its resource destroys the handle, outside the state lock.
internal final class WebViewSurface: NativeSurfaceDriver {
  final class Resource: Sendable {
    let driver: any WebViewDriver
    let handle: EmbeddedSurfaceHandle

    init(driver: any WebViewDriver, handle: EmbeddedSurfaceHandle) {
      self.driver = driver
      self.handle = handle
    }

    deinit { driver.destroySurface(handle) }

    func load(_ content: WebViewContent) -> NativeSurfaceError? {
      defer { withExtendedLifetime(self) {} }
      do {
        try driver.load(content, in: handle)
        return nil
      } catch {
        return error
      }
    }
  }

  enum Navigation: Sendable {
    case coalesced
    case load(Attempt)
  }

  let id: NativeSurfaceID
  let driver: any WebViewDriver
  let configuration: WebViewConfiguration
  let parentWindow: NativeSurfaceHandle?
  private let lifecycle: Mutex<StateMachineRunner<WebViewLifecycle>>

  init(
    id: NativeSurfaceID, driver: any WebViewDriver, configuration: WebViewConfiguration,
    parentWindow: NativeSurfaceHandle?, initialContent: WebViewContent
  ) {
    self.id = id
    self.driver = driver
    self.configuration = configuration
    self.parentWindow = parentWindow
    self.lifecycle = Mutex(StateMachineRunner(initialState: .creating(initialContent)))
  }

  init(
    id: NativeSurfaceID, adopting resource: Resource, configuration: WebViewConfiguration,
    parentWindow: NativeSurfaceHandle?
  ) {
    self.id = id
    self.driver = resource.driver
    self.configuration = configuration
    self.parentWindow = parentWindow
    self.lifecycle = Mutex(StateMachineRunner(initialState: .ready(resource, nil)))
  }

  var backendName: String { driver.backendName }
  var isAvailable: Bool { driver.isAvailable }
  var requiresThread0: Bool {
    backendName == "macos-wkwebview" || driver is any NativeBrowserDriver
  }
  var resource: Resource? { lifecycle.withLock { $0.state.resource } }

  var settledResource: Resource? {
    lifecycle.withLock {
      guard case .ready(let resource, _) = $0.state else { return nil }
      return resource
    }
  }

  var lastError: NativeSurfaceError? {
    lifecycle.withLock {
      switch $0.state {
      case .failed(let error): error
      case .ready(_, let error): error
      default: nil
      }
    }
  }

  @discardableResult
  func create(
    reconciler: NativeSurfaceReconciler?, wake: @escaping @Sendable () -> Void,
    popup: (@Sendable (EmbeddedSurfaceHandle, WebViewNavigationRequest) -> Void)? = nil
  ) -> Bool {
    guard case .creating = lifecycle.withLock({ $0.state }) else { return false }
    let handle: EmbeddedSurfaceHandle
    do {
      try configuration.validate(for: driver.capabilities)
      if let browser = driver as? any NativeBrowserDriver {
        handle = try browser.createEmbedded(
          descriptor: reconciler?.parentDescriptor, parentWindow: parentWindow,
          configuration: configuration, wake: wake
        )
      } else {
        handle = try driver.createWebView(
          parentWindow: parentWindow, configuration: configuration, wake: wake
        )
      }
    } catch {
      return publish(.failed(error))
    }
    guard handle.isValid else { return publish(.failed(.invalidHandle)) }
    let resource = Resource(driver: driver, handle: handle)
    if let popup { driver.installPopupHandler(in: handle, handler: popup) }
    if let rules = configuration.contentRuleList {
      let effects = lifecycle.withLock { $0.send(.beginRules(resource)) }
      guard case .one(.compile(let attempt)) = effects else { return false }
      // The window owns the pending resource during compilation. It is not yet renderable.
      reconciler?.bind(id: id, driver: self, handle: handle)
      guard case .compilingRules = lifecycle.withLock({ $0.state }) else {
        reconciler?.unbind(id: id)
        return false
      }
      driver.compileRules(rules, in: handle) { [weak self, weak resource, weak reconciler] ok in
        guard let self, let resource else { return }
        let initial = self.lifecycle.withLock { $0.send(.compiled(attempt, ok)) }
        if case .one(.release) = initial {
          reconciler?.unbind(id: self.id)
          wake()
        } else if self.finishCreation(initial, resource: resource, reconciler: reconciler) {
          reconciler?.replayPlacement(id: self.id, driver: self)
          wake()
        }
      }
      return false
    }
    let effects = lifecycle.withLock { $0.send(.beginInitialLoad) }
    return finishCreation(effects, resource: resource, reconciler: reconciler)
  }

  private func finishCreation(
    _ initial: Effects<WebViewLifecycle.Effect>, resource: Resource,
    reconciler: NativeSurfaceReconciler?
  ) -> Bool {
    let handle = resource.handle
    guard case .one(.initialLoad(let content)) = initial else { return false }
    let error = resource.load(content)
    guard case .initialLoad = lifecycle.withLock({ $0.state }) else { return false }
    // A closed reconciler retires the binding synchronously. Publish only after binding, and
    // undo a late bind if the controller retired between the preflight and the bind itself.
    reconciler?.bind(id: id, driver: self, handle: handle)
    guard publish(.created(resource, error)) else {
      reconciler?.unbind(id: id)
      return false
    }
    return true
  }

  func request(_ content: WebViewContent) -> Navigation? {
    let effects = lifecycle.withLock { $0.send(.request(content)) }
    guard case .one(.navigation(let navigation)) = effects else { return nil }
    return navigation
  }

  @discardableResult
  func load(_ content: WebViewContent, attempt: Attempt) -> Bool {
    guard case .loading(let resource, let active) = lifecycle.withLock({ $0.state }),
      active == attempt
    else { return false }
    return publish(.loaded(attempt, resource.load(content)))
  }

  private func publish(_ event: WebViewLifecycle.Event) -> Bool {
    guard case .one(.publish) = lifecycle.withLock({ $0.send(event) }) else { return false }
    return true
  }

  func retire(from reconciler: NativeSurfaceReconciler?) {
    let release = lifecycle.withLock { $0.send(.retire) }
    reconciler?.unbind(id: id)
    withExtendedLifetime(release) {}
  }

  func destroySurface(_: EmbeddedSurfaceHandle) {
    retire(from: nil)
  }

  func createSurface(
    parentWindow _: NativeSurfaceHandle?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    throw .unavailable("A WebView binding owns exactly one surface")
  }

  func updatePlacement(_ placement: NativeSurfacePlacement, for handle: EmbeddedSurfaceHandle) {
    guard let resource, resource.handle == handle else { return }
    withExtendedLifetime(resource) { driver.updatePlacement(placement, for: handle) }
  }

  func captureSnapshot(
    for handle: EmbeddedSurfaceHandle, maxWidth: Int, maxHeight: Int
  ) async -> NativeSurfaceSnapshot? {
    guard let resource, resource.handle == handle else { return nil }
    defer { withExtendedLifetime(resource) {} }
    return await driver.captureSnapshot(for: handle, maxWidth: maxWidth, maxHeight: maxHeight)
  }
}
