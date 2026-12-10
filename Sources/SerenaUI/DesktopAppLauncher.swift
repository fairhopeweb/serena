package import SerenaA11y
package import SerenaCore
package import SerenaHost
internal import SerenaRuntime
private import Synchronization

/// Structured launch errors emitted by `DesktopAppLauncher`.
public enum DesktopAppError: Error, Sendable, Equatable, CustomStringConvertible {
  case noScenesDeclared
  case invalidConfiguration(String)

  public var description: String {
    switch self {
    case .noScenesDeclared:
      return "Application declared no Window, WindowGroup, or NamedScene entries."
    case .invalidConfiguration(let detail):
      return "Invalid desktop launch configuration: \(detail)"
    }
  }
}

/// Telemetry summary returned when a desktop application window session exits cleanly.
public struct DesktopWindowStats: Sendable, Equatable {
  public let windowsOpened: Int
  public let framesPresented: Int
  public let eventsDispatched: Int
  public let idleWaits: Int
  public let usedHardwareSurface: Bool
  public let videoDriver: String

  public init(
    windowsOpened: Int,
    framesPresented: Int,
    eventsDispatched: Int,
    idleWaits: Int,
    usedHardwareSurface: Bool,
    videoDriver: String
  ) {
    self.windowsOpened = windowsOpened
    self.framesPresented = framesPresented
    self.eventsDispatched = eventsDispatched
    self.idleWaits = idleWaits
    self.usedHardwareSurface = usedHardwareSurface
    self.videoDriver = videoDriver
  }
}

/// Thread-safe handle allowing tests, signals, or background tasks to wake Thread 0, close a
/// specific open window, or request graceful application shutdown without lock inversion.
public final class DesktopAppController: Sendable {
  private struct State: Sendable {
    var stopRequested: Bool = false
    var pendingWindowCloses: Set<String> = []
    var wakeHandle: (any WindowWakeHandle)?
    var onStop: (@Sendable () -> Void)?
  }

  private let state = Mutex(State())

  public init() {}

  /// Whether `requestStop()` has been called on this controller.
  public var isStopRequested: Bool {
    state.withLock { $0.stopRequested }
  }

  /// Requests graceful exit of all open windows and immediately wakes OS Thread 0.
  public func requestStop() {
    let (wakeHandle, onStop): ((any WindowWakeHandle)?, (@Sendable () -> Void)?) = state.withLock {
      current in
      current.stopRequested = true
      return (current.wakeHandle, current.onStop)
    }
    onStop?()
    wakeHandle?.wake()
  }

  /// Requests closing only the window matching `windowID`, keeping sibling windows alive.
  public func requestClose(windowID: String) {
    let wakeHandle = state.withLock { current -> (any WindowWakeHandle)? in
      current.pendingWindowCloses.insert(windowID)
      return current.wakeHandle
    }
    wakeHandle?.wake()
  }

  /// Wakes OS Thread 0 from an idle `waitEvents` sleep without stopping the application.
  public func wake() {
    let wakeHandle = state.withLock { $0.wakeHandle }
    wakeHandle?.wake()
  }

  internal func attach(
    wakeHandle: any WindowWakeHandle,
    onStop: (@Sendable () -> Void)? = nil
  ) {
    let (alreadyStopped, hasPendingClose): (Bool, Bool) = state.withLock { current in
      current.wakeHandle = wakeHandle
      current.onStop = onStop
      return (current.stopRequested, !current.pendingWindowCloses.isEmpty)
    }
    if alreadyStopped {
      onStop?()
      wakeHandle.wake()
    } else if hasPendingClose {
      wakeHandle.wake()
    }
  }

  internal func detach() {
    state.withLock { current in
      current.wakeHandle = nil
      current.onStop = nil
    }
  }

  internal func isCloseRequested(for windowID: String) -> Bool {
    state.withLock { $0.pendingWindowCloses.contains(windowID) }
  }

  internal func clearCloseRequest(for windowID: String) {
    state.withLock { _ = $0.pendingWindowCloses.remove(windowID) }
  }
}

/// Package-internal configuration knobs for launching a declarative `App` on OS Thread 0.
package struct DesktopLaunchOptions: Sendable {
  package var preferNativeWebGPU: Bool
  package var visible: Bool
  package var videoDriverOverride: String?
  package var enableAccessibility: Bool
  package var maxFrames: Int?
  package var maxDurationSeconds: Double?
  package var trayDriverFactory: (@Sendable () -> any SystemTrayDriver)?
  package var shortcutDriverFactory: (@Sendable () -> any GlobalShortcutDriver)?
  package var displayLinkPacer: DisplayLinkPacer?
  package var onShortcutCenterReady: (@Sendable (GlobalShortcutCenter) -> Void)?
  package var appMetadata: AppMetadata?
  package var appStorageProvider: (any AppStorageProvider)?

  package init(
    preferNativeWebGPU: Bool = true,
    visible: Bool = true,
    videoDriverOverride: String? = nil,
    enableAccessibility: Bool = true,
    maxFrames: Int? = nil,
    maxDurationSeconds: Double? = nil,
    trayDriverFactory: (@Sendable () -> any SystemTrayDriver)? = nil,
    shortcutDriverFactory: (@Sendable () -> any GlobalShortcutDriver)? = nil,
    displayLinkPacer: DisplayLinkPacer? = nil,
    onShortcutCenterReady: (@Sendable (GlobalShortcutCenter) -> Void)? = nil,
    appMetadata: AppMetadata? = nil,
    appStorageProvider: (any AppStorageProvider)? = nil
  ) {
    self.preferNativeWebGPU = preferNativeWebGPU
    self.visible = visible
    self.videoDriverOverride = videoDriverOverride
    self.enableAccessibility = enableAccessibility
    self.maxFrames = maxFrames
    self.maxDurationSeconds = maxDurationSeconds
    self.trayDriverFactory = trayDriverFactory
    self.shortcutDriverFactory = shortcutDriverFactory
    self.displayLinkPacer = displayLinkPacer
    self.onShortcutCenterReady = onShortcutCenterReady
    self.appMetadata = appMetadata
    self.appStorageProvider = appStorageProvider
  }
}

/// Live per-window handle passed to `onWindowsReady` hooks for inspection and input driving.
package struct DesktopWindowHandle: Sendable {
  package let windowID: String
  package let controller: DesktopAppController
  package let host: any LiveWindowHost
  package let appHost: SerenaAppHost<AnyView>

  package init(
    windowID: String,
    controller: DesktopAppController,
    host: any LiveWindowHost,
    appHost: SerenaAppHost<AnyView>
  ) {
    self.windowID = windowID
    self.controller = controller
    self.host = host
    self.appHost = appHost
  }
}

/// Synchronous OS Thread-0 launcher powering `App.main()` with zero server or CLI dependencies.
public enum DesktopAppLauncher {
  /// Launches the application produced by `makeApp` synchronously on OS Thread 0.
  public static func launch<A: App>(makeApp: @escaping @AppActor () -> A) throws {
    _ = try run(makeApp: makeApp)
  }

  /// Runs the declarative multi-window desktop loop synchronously on the calling OS thread,
  /// evaluating `makeApp` and `App.body` strictly on `@AppActor` and rendering on `@RenderActor`.
  @discardableResult
  package static func run<A: App>(
    makeApp: @escaping @AppActor () -> A,
    options: DesktopLaunchOptions = DesktopLaunchOptions(),
    controller: DesktopAppController = DesktopAppController(),
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)? = nil,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)? = nil
  ) throws -> DesktopWindowStats {
    try DesktopWindowLoop.run(
      makeApp: makeApp,
      options: options,
      controller: controller,
      windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory,
      onWindowsReady: onWindowsReady
    )
  }
}
