#if os(macOS)
  private import AppKit
  private import Carbon
  package import SerenaHostSPI
  private import SerenaMacWindow
  private import Synchronization

  /// Pure-Swift macOS `NSAppleEventManager` `kInternetEventClass`/`kAEGetURL` deep-link ingress
  /// driver with bounded `Mutex` URL ring, wake-outside-lock delivery, and Thread-0 registration.
  @safe
  package final class MacOpenURLIngressDriver: OpenURLIngressDriver, Sendable {
    private static let queueCapacity: Int = 64
    private static let maxURLBytes: Int = 4_096

    private struct Storage: Sendable {
      var isInstalled: Bool = false
      var wake: (@Sendable () -> Void)?
      var urls: [String] = []
    }

    private final class SharedState: Sendable {
      let storage = Mutex(Storage())

      @discardableResult
      func push(_ url: String) -> Bool {
        guard !url.isEmpty, url.utf8.count <= MacOpenURLIngressDriver.maxURLBytes,
          !url.utf8.contains(0)
        else {
          return false
        }
        let outcome: (accepted: Bool, wake: (@Sendable () -> Void)?) = storage.withLock { current in
          guard current.isInstalled else { return (false, nil) }
          if current.urls.count >= MacOpenURLIngressDriver.queueCapacity {
            current.urls.removeFirst()
          }
          current.urls.append(url)
          return (true, current.wake)
        }
        if outcome.accepted {
          outcome.wake?()
        }
        return outcome.accepted
      }
    }

    private final class AppleEventHandler: NSObject, Sendable {
      let state: SharedState

      init(state: SharedState) {
        self.state = state
        super.init()
      }

      @objc
      func handleGetURLEvent(
        _ event: NSAppleEventDescriptor,
        withReplyEvent _: NSAppleEventDescriptor
      ) {
        guard let desc = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)),
          let urlString = desc.stringValue,
          !urlString.isEmpty
        else {
          return
        }
        _ = state.push(urlString)
      }
    }

    private let state: SharedState
    private let handler: AppleEventHandler

    package init() {
      let shared = SharedState()
      self.state = shared
      self.handler = AppleEventHandler(state: shared)
    }

    deinit {
      uninstall()
    }

    package var isInstalled: Bool {
      state.storage.withLock { $0.isInstalled }
    }

    @discardableResult
    package func install(wake: @escaping @Sendable () -> Void) -> Bool {
      state.storage.withLock { current in
        current.wake = wake
        current.isInstalled = true
      }
      syncRegistrationOnMainThread()
      return true
    }

    package func uninstall() {
      let wasInstalled = state.storage.withLock { current -> Bool in
        let prev = current.isInstalled
        current.isInstalled = false
        current.wake = nil
        current.urls.removeAll(keepingCapacity: false)
        return prev
      }
      if wasInstalled {
        syncRegistrationOnMainThread()
      }
    }

    package func pollNext() -> String? {
      state.storage.withLock { current in
        guard current.isInstalled, !current.urls.isEmpty else { return nil }
        return current.urls.removeFirst()
      }
    }

    package func pollAll() -> [String] {
      state.storage.withLock { current in
        guard current.isInstalled, !current.urls.isEmpty else { return [] }
        var drained: [String] = []
        swap(&drained, &current.urls)
        return drained
      }
    }

    @discardableResult
    package func enqueueForTesting(_ url: String) -> Bool {
      state.push(url)
    }

    package func bringAppToFront() {
      Self.activateApplication()
    }

    /// Safely activates the running macOS application on OS Thread 0.
    package static func activateApplication() {
      MacThread0Trampoline.performOnMainThread {
        guard let app = NSApp, app.activationPolicy() != .prohibited else { return }
        app.activate()
      }
    }

    private func syncRegistrationOnMainThread() {
      let shared = state
      let eventHandler = handler
      MacThread0Trampoline.performOnMainThread {
        let shouldRegister = shared.storage.withLock { $0.isInstalled }
        let manager = NSAppleEventManager.shared()
        if shouldRegister {
          manager.setEventHandler(
            eventHandler,
            andSelector: #selector(AppleEventHandler.handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
          )
        } else {
          manager.removeEventHandler(
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
          )
        }
      }
    }
  }
#endif
