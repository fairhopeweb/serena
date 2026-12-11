internal import SerenaCore
internal import SerenaHost
internal import SerenaRuntime
private import Synchronization

@AppActor
internal final class WebViewController: PrunableNativeSurfaceController {
  private struct AsyncBridgeState: Sendable {
    var generation: UInt64 = 0
    var pendingHandle: EmbeddedSurfaceHandle?
    var pendingDriver: (any WebViewDriver)?
    var pendingError: NativeSurfaceError?
    var hasLoadErrorResult: Bool = false
    var inFlight: Bool = false
  }

  private final class AsyncBridgeBox: Sendable {
    let mutex = Mutex(AsyncBridgeState())
  }

  let surfaceID: NativeSurfaceID
  var driver: (any WebViewDriver)?
  var handle: EmbeddedSurfaceHandle = .invalid
  var configuration: WebViewConfiguration?
  var lastLoadedContent: WebViewContent?
  var lastNavigationState = WebViewNavigationState()
  var lastError: NativeSurfaceError?
  var ownerSubtreeSlot: Int?
  var isDismantled: Bool = false
  weak var reconciler: NativeSurfaceReconciler?
  var latestOnNavigationChange: (@AppActor (WebViewNavigationState) -> Void)?
  var latestOnScriptMessage: (@AppActor (WebViewScriptMessage) -> Void)?
  var syncExternalURL: (@AppActor (String) -> Void)?

  private let bridgeBox = AsyncBridgeBox()
  private let fallbackTeardown = NativeSurfaceFallbackTeardown()

  init() {
    self.surfaceID = NativeSurfaceID.next()
  }

  deinit {
    let unadopted = bridgeBox.mutex.withLock {
      state -> (any WebViewDriver, EmbeddedSurfaceHandle)? in
      state.generation &+= 1
      let orphaned: (any WebViewDriver, EmbeddedSurfaceHandle)? =
        if let pendingH = state.pendingHandle, pendingH.isValid,
          let pendingD = state.pendingDriver
        {
          (pendingD, pendingH)
        } else {
          nil
        }
      state.pendingHandle = nil
      state.pendingDriver = nil
      state.pendingError = nil
      state.hasLoadErrorResult = false
      state.inFlight = false
      return orphaned
    }
    if let unadopted {
      unadopted.0.destroySurface(unadopted.1)
    }
    fallbackTeardown.destroyIfNeeded()
  }

  func sync(
    desiredContent: WebViewContent,
    configuration: WebViewConfiguration,
    driver resolvedDriver: any WebViewDriver,
    parentWindow: NativeSurfaceHandle?,
    reconciler: NativeSurfaceReconciler?,
    tracker: SubtreeDirtyTracker,
    ownerSubtreeSlot: Int?,
    onNavigationChange: (@AppActor (WebViewNavigationState) -> Void)?,
    onScriptMessage: (@AppActor (WebViewScriptMessage) -> Void)?,
    syncExternalURL: (@AppActor (String) -> Void)?,
    postCommitCallbacks: inout [@AppActor () -> Void]
  ) {
    isDismantled = false
    self.reconciler = reconciler
    self.ownerSubtreeSlot = ownerSubtreeSlot
    self.latestOnNavigationChange = onNavigationChange
    self.latestOnScriptMessage = onScriptMessage
    self.syncExternalURL = syncExternalURL

    adoptThread0CompletionIfReady(driver: resolvedDriver)

    let needsRecreate =
      (driver !== resolvedDriver)
      || (self.configuration != configuration)
      || (!handle.isValid && lastError == nil && !bridgeBox.mutex.withLock { $0.inFlight })

    if needsRecreate {
      let wakeClosure = Self.makeWakeClosure(tracker: tracker, slot: ownerSubtreeSlot)
      if !recreateSurface(
        desiredContent: desiredContent,
        configuration: configuration,
        driver: resolvedDriver,
        parentWindow: parentWindow,
        reconciler: reconciler,
        wake: wakeClosure
      ) {
        return
      }
    }

    if handle.isValid && lastLoadedContent != desiredContent {
      loadDesiredContent(
        desiredContent,
        driver: resolvedDriver,
        reconciler: reconciler,
        tracker: tracker
      )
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

  func pollDriverEvents(into callbacks: inout [@AppActor () -> Void]) {
    guard handle.isValid, let activeDriver = driver else { return }
    let nav = activeDriver.navigationState(for: handle)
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
    let messages = activeDriver.pollScriptMessages(for: handle)
    if !messages.isEmpty, let onMsg = latestOnScriptMessage {
      callbacks.append {
        for message in messages {
          onMsg(message)
        }
      }
    }
  }

  func dismantleIfNeeded() {
    guard !isDismantled else { return }
    isDismantled = true
    destroyActiveHandle()
  }

  func dismantleOnPrune(reconciler: NativeSurfaceReconciler?) {
    if let reconciler { self.reconciler = reconciler }
    dismantleIfNeeded()
  }

  private func recreateSurface(
    desiredContent: WebViewContent,
    configuration: WebViewConfiguration,
    driver resolvedDriver: any WebViewDriver,
    parentWindow: NativeSurfaceHandle?,
    reconciler: NativeSurfaceReconciler?,
    wake: @escaping @Sendable () -> Void
  ) -> Bool {
    destroyActiveHandle()
    driver = resolvedDriver
    self.configuration = configuration
    lastLoadedContent = nil
    lastError = nil
    lastNavigationState = WebViewNavigationState()

    if let reconciler, resolvedDriver.backendName == "macos-wkwebview" {
      scheduleThread0CreateAndLoad(
        driver: resolvedDriver,
        parentWindow: parentWindow,
        configuration: configuration,
        initialContent: desiredContent,
        reconciler: reconciler,
        wake: wake
      )
      return false
    }
    do {
      let created = try resolvedDriver.createWebView(
        parentWindow: parentWindow,
        configuration: configuration,
        wake: wake
      )
      handle = created
      if created.isValid {
        fallbackTeardown.set(
          surfaceID: surfaceID,
          driver: resolvedDriver,
          handle: created,
          reconciler: reconciler
        )
        reconciler?.bind(id: surfaceID, driver: resolvedDriver, handle: created)
      }
      return true
    } catch let error {
      handle = .invalid
      lastError = error
      return false
    }
  }

  private func loadDesiredContent(
    _ desiredContent: WebViewContent,
    driver resolvedDriver: any WebViewDriver,
    reconciler: NativeSurfaceReconciler?,
    tracker: SubtreeDirtyTracker
  ) {
    lastLoadedContent = desiredContent
    if let reconciler, resolvedDriver.backendName == "macos-wkwebview" {
      scheduleThread0Load(
        content: desiredContent,
        driver: resolvedDriver,
        handle: handle,
        reconciler: reconciler,
        wake: Self.makeWakeClosure(tracker: tracker, slot: ownerSubtreeSlot)
      )
      return
    }
    do {
      try resolvedDriver.load(desiredContent, in: handle)
      lastError = nil
    } catch let error {
      lastError = error
    }
  }

  private func destroyActiveHandle() {
    let activeHandle = handle
    let activeDriver = driver
    handle = .invalid
    fallbackTeardown.clear()
    let unadopted = bridgeBox.mutex.withLock {
      state -> (driver: any WebViewDriver, handle: EmbeddedSurfaceHandle)? in
      state.generation &+= 1
      let orphaned: (any WebViewDriver, EmbeddedSurfaceHandle)? =
        if let pendingH = state.pendingHandle, pendingH.isValid,
          let pendingD = state.pendingDriver
        {
          (pendingD, pendingH)
        } else {
          nil
        }
      state.pendingHandle = nil
      state.pendingDriver = nil
      state.pendingError = nil
      state.hasLoadErrorResult = false
      state.inFlight = false
      return orphaned
    }
    reconciler?.unbind(id: surfaceID, destroy: false)
    if let unadopted, unadopted.handle != activeHandle {
      unadopted.driver.destroySurface(unadopted.handle)
    }
    if activeHandle.isValid, let activeDriver {
      activeDriver.destroySurface(activeHandle)
    }
  }
}

// MARK: - Thread-0 Creation & Navigation Bridge

extension WebViewController {
  private func adoptThread0CompletionIfReady(driver resolvedDriver: any WebViewDriver) {
    let completed = bridgeBox.mutex.withLock {
      state -> (
        handle: EmbeddedSurfaceHandle?, error: NativeSurfaceError?, hasLoadErrorResult: Bool
      ) in
      let result = (state.pendingHandle, state.pendingError, state.hasLoadErrorResult)
      state.pendingHandle = nil
      state.pendingDriver = nil
      state.pendingError = nil
      state.hasLoadErrorResult = false
      return result
    }
    if let created = completed.handle, created.isValid {
      handle = created
      lastError = completed.error
      fallbackTeardown.set(
        surfaceID: surfaceID,
        driver: resolvedDriver,
        handle: created,
        reconciler: reconciler
      )
    } else if completed.hasLoadErrorResult {
      lastError = completed.error
    }
  }

  private func scheduleThread0CreateAndLoad(
    driver resolvedDriver: any WebViewDriver,
    parentWindow: NativeSurfaceHandle?,
    configuration: WebViewConfiguration,
    initialContent: WebViewContent,
    reconciler: NativeSurfaceReconciler,
    wake: @escaping @Sendable () -> Void
  ) {
    lastLoadedContent = initialContent
    let expectedGen = bridgeBox.mutex.withLock { state -> UInt64 in
      state.inFlight = true
      return state.generation
    }
    let sid = surfaceID
    let box = bridgeBox
    reconciler.enqueueThread0Command {
      guard box.mutex.withLock({ $0.generation == expectedGen }) else { return }
      do {
        let created = try resolvedDriver.createWebView(
          parentWindow: parentWindow, configuration: configuration, wake: wake
        )
        guard box.mutex.withLock({ $0.generation == expectedGen }) else {
          if created.isValid { resolvedDriver.destroySurface(created) }
          return
        }
        var loadError: NativeSurfaceError?
        do {
          try resolvedDriver.load(initialContent, in: created)
        } catch let err as NativeSurfaceError {
          loadError = err
        } catch {
          loadError = .creationFailed(String(describing: error))
        }
        let adopted = box.mutex.withLock { state -> Bool in
          guard state.generation == expectedGen else { return false }
          state.pendingHandle = created
          state.pendingDriver = resolvedDriver
          state.pendingError = loadError
          state.hasLoadErrorResult = true
          state.inFlight = false
          return true
        }
        guard adopted else {
          if created.isValid { resolvedDriver.destroySurface(created) }
          return
        }
        reconciler.bind(id: sid, driver: resolvedDriver, handle: created)
        if box.mutex.withLock({ $0.generation != expectedGen }) {
          reconciler.unbind(id: sid, destroy: false)
          return
        }
        wake()
      } catch let err as NativeSurfaceError {
        Self.publishThread0CreateError(err, expectedGen: expectedGen, box: box, wake: wake)
      } catch {
        Self.publishThread0CreateError(
          .creationFailed(String(describing: error)), expectedGen: expectedGen, box: box, wake: wake
        )
      }
    }
  }

  private nonisolated static func publishThread0CreateError(
    _ error: NativeSurfaceError,
    expectedGen: UInt64,
    box: AsyncBridgeBox,
    wake: @Sendable () -> Void
  ) {
    let published = box.mutex.withLock { state -> Bool in
      guard state.generation == expectedGen else { return false }
      state.pendingHandle = nil
      state.pendingDriver = nil
      state.pendingError = error
      state.hasLoadErrorResult = true
      state.inFlight = false
      return true
    }
    if published { wake() }
  }

  private func scheduleThread0Load(
    content: WebViewContent,
    driver resolvedDriver: any WebViewDriver,
    handle activeHandle: EmbeddedSurfaceHandle,
    reconciler: NativeSurfaceReconciler,
    wake: @escaping @Sendable () -> Void
  ) {
    let expectedGen = bridgeBox.mutex.withLock { $0.generation }
    let box = bridgeBox
    reconciler.enqueueThread0Command {
      guard box.mutex.withLock({ $0.generation == expectedGen }) else { return }
      let loadError: NativeSurfaceError?
      do {
        try resolvedDriver.load(content, in: activeHandle)
        loadError = nil
      } catch let err as NativeSurfaceError {
        loadError = err
      } catch {
        loadError = .creationFailed(String(describing: error))
      }
      let published = box.mutex.withLock { state -> Bool in
        guard state.generation == expectedGen else { return false }
        state.pendingError = loadError
        state.hasLoadErrorResult = true
        return true
      }
      if published { wake() }
    }
  }

  private static func makeWakeClosure(
    tracker: SubtreeDirtyTracker,
    slot: Int?
  ) -> @Sendable () -> Void {
    { [weak tracker] in
      if let slot {
        tracker?.markSlotDirtyUnchecked(slot)
      }
      tracker?.markRootDirty()
    }
  }
}
