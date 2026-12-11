#if os(macOS)
  private import AppKit
  private import QuartzCore
  public import SerenaCore
  public import SerenaHostSPI
  private import Synchronization

  /// Pure-Swift macOS `CADisplayLink` wrapper attached to `RunLoop.main` in `.common` mode with
  /// clean headless fallback, thread-safe `start()`/`stop()`/`invalidate()`, and tear-free
  /// `DisplayLinkSample` snapshot publication.
  @safe
  public final class MacDisplayLink: MacDisplayLinkHandle, Sendable {
    private struct SnapshotStorage: Sendable {
      var targetScanoutSeconds: Double = 0.0
      var firedAtSeconds: Double = 0.0
      var nominalRefreshHz: Double = 60.0
      var tickCount: UInt64 = 0
      var onTick: (@Sendable () -> Void)?
      var isRunning: Bool = false
      var isInvalidated: Bool = false
    }

    private struct CachedDisplayMetrics: Sendable {
      var maxRefreshHz: Double = 60.0
      var edrHeadroom: Float = 1.0
    }

    private static let cachedMetrics = Mutex(CachedDisplayMetrics())

    /// `@MainActor`-isolated `CADisplayLink` target & lifecycle holder.
    @MainActor
    private final class DisplayLinkTarget: NSObject {
      private weak var ownerStorage: SharedStorage?
      private var link: CADisplayLink?
      private weak var window: NSWindow?

      init(storage: SharedStorage, window: NSWindow?) {
        self.ownerStorage = storage
        self.window = window
        super.init()
      }

      func attachIfNeeded() {
        guard link == nil else { return }
        let created: CADisplayLink?
        if let win = window {
          created = win.displayLink(target: self, selector: #selector(handleTick(_:)))
        } else if let screen = NSScreen.main ?? NSScreen.screens.first {
          created = screen.displayLink(target: self, selector: #selector(handleTick(_:)))
        } else {
          created = nil
        }
        guard let created else { return }
        created.isPaused = true
        created.add(to: .main, forMode: .common)
        self.link = created
      }

      func applyPaused(_ paused: Bool) {
        if !paused {
          attachIfNeeded()
        }
        link?.isPaused = paused
      }

      func invalidateLink() {
        link?.invalidate()
        link = nil
        window = nil
      }

      @objc
      private func handleTick(_ displayLink: CADisplayLink) {
        guard let ownerStorage else { return }
        let firedAt = displayLink.timestamp
        let targetScanout = displayLink.targetTimestamp
        let duration = displayLink.duration
        let hz: Double
        if duration.isFinite && duration > 0.0 {
          let computed = 1.0 / duration
          hz = (computed.isFinite && computed >= 1.0 && computed <= 480.0) ? computed : 60.0
        } else {
          hz = 60.0
        }
        let callback: (@Sendable () -> Void)? = ownerStorage.mutex.withLock { current in
          guard !current.isInvalidated else { return nil }
          current.firedAtSeconds = firedAt
          current.targetScanoutSeconds = targetScanout
          current.nominalRefreshHz = hz
          current.tickCount &+= 1
          return current.onTick
        }
        callback?()
      }
    }

    private final class SharedStorage: Sendable {
      let mutex: Mutex<SnapshotStorage>

      init(onTick: (@Sendable () -> Void)?) {
        self.mutex = Mutex(SnapshotStorage(onTick: onTick))
      }
    }

    @safe
    private final class TargetBox: @unchecked Sendable {
      @MainActor
      var target: DisplayLinkTarget?

      @MainActor
      func ensureTarget(storage: SharedStorage, window: NSWindow?) -> DisplayLinkTarget {
        if let existing = target { return existing }
        let created = DisplayLinkTarget(storage: storage, window: window)
        self.target = created
        return created
      }

      @MainActor
      func invalidate() {
        target?.invalidateLink()
        target = nil
      }
    }

    private let storage: SharedStorage
    private let targetBox = TargetBox()

    public init(
      window: NativeSurfaceHandle? = nil,
      onTick: (@Sendable () -> Void)? = nil
    ) {
      let shared = SharedStorage(onTick: onTick)
      self.storage = shared
      let box = self.targetBox
      if MacThread0Trampoline.isMainThread {
        MainActor.assumeIsolated {
          let nsWin = window.flatMap { MacThread0Trampoline.checkedNSWindow(from: $0) }
          let target = box.ensureTarget(storage: shared, window: nsWin)
          target.attachIfNeeded()
        }
      } else {
        // Never defer raw `window` pointer dereference onto a future Thread-0 block (potential UAF
        // if caller destroys the window first); off-main init attaches to `NSScreen` instead.
        MacThread0Trampoline.performOnMainThread {
          let shouldAttach = shared.mutex.withLock { !$0.isInvalidated }
          guard shouldAttach else { return }
          let target = box.ensureTarget(storage: shared, window: nil)
          target.attachIfNeeded()
          let wantsRunning = shared.mutex.withLock { !$0.isInvalidated && $0.isRunning }
          if wantsRunning {
            target.applyPaused(false)
          }
        }
      }
    }

    deinit {
      invalidate()
    }

    public var isAvailable: Bool {
      storage.mutex.withLock { !$0.isInvalidated }
    }

    public var isRunning: Bool {
      storage.mutex.withLock { !$0.isInvalidated && $0.isRunning }
    }

    public func setOnTick(_ handler: (@Sendable () -> Void)?) {
      storage.mutex.withLock { current in
        guard !current.isInvalidated else { return }
        current.onTick = handler
      }
    }

    @discardableResult
    public func start() -> Bool {
      let started = storage.mutex.withLock { current -> Bool in
        guard !current.isInvalidated else { return false }
        current.isRunning = true
        return true
      }
      guard started else { return false }
      let shared = storage
      let box = targetBox
      MacThread0Trampoline.performOnMainThread {
        let stillRunning = shared.mutex.withLock { !$0.isInvalidated && $0.isRunning }
        guard stillRunning else { return }
        let target = box.ensureTarget(storage: shared, window: nil)
        target.applyPaused(false)
      }
      return true
    }

    @discardableResult
    public func stop() -> Bool {
      let valid = storage.mutex.withLock { current -> Bool in
        guard !current.isInvalidated else { return false }
        current.isRunning = false
        return true
      }
      guard valid else { return false }
      let box = targetBox
      MacThread0Trampoline.performOnMainThread {
        box.target?.applyPaused(true)
      }
      return true
    }

    public func readSnapshot() -> DisplayLinkSample? {
      storage.mutex.withLock { current in
        guard !current.isInvalidated else { return nil }
        return DisplayLinkSample(
          targetScanoutSeconds: current.targetScanoutSeconds,
          firedAtSeconds: current.firedAtSeconds,
          nominalRefreshHz: current.nominalRefreshHz,
          tickCount: current.tickCount
        )
      }
    }

    @discardableResult
    public func simulateTickForTesting(
      targetScanoutSeconds: Double,
      firedAtSeconds: Double,
      nominalRefreshHz: Double
    ) -> Bool {
      storage.mutex.withLock { current in
        guard !current.isInvalidated else { return false }
        current.targetScanoutSeconds = targetScanoutSeconds
        current.firedAtSeconds = firedAtSeconds
        current.nominalRefreshHz = nominalRefreshHz
        current.tickCount &+= 1
        return true
      }
    }

    public func invalidate() {
      let needsCleanup = storage.mutex.withLock { current -> Bool in
        guard !current.isInvalidated else { return false }
        current.isInvalidated = true
        current.isRunning = false
        current.onTick = nil
        return true
      }
      guard needsCleanup else { return }
      let box = targetBox
      MacThread0Trampoline.performOnMainThread {
        box.invalidate()
      }
    }

    /// Queries live macOS refresh rate, Low Power Mode, thermal pressure, and EDR headroom.
    public static func queryEnvironment(
      for window: NativeSurfaceHandle? = nil
    ) -> DisplayEnvironmentInfo {
      let proc = ProcessInfo.processInfo
      let lowPower = proc.isLowPowerModeEnabled
      let thermal: ThermalLevel
      switch proc.thermalState {
      case .nominal: thermal = .nominal
      case .fair: thermal = .fair
      case .serious: thermal = .serious
      case .critical: thermal = .critical
      @unknown default: thermal = .nominal
      }

      let liveMetrics: CachedDisplayMetrics? = MacThread0Trampoline.runIfMainThread {
        let winScreen = window.flatMap {
          MacThread0Trampoline.checkedNSWindow(from: $0)?.screen
        }
        guard let screen = winScreen ?? NSScreen.main ?? NSScreen.screens.first else {
          return CachedDisplayMetrics()
        }
        let fps = Double(screen.maximumFramesPerSecond)
        let hz = (fps.isFinite && fps >= 1.0 && fps <= 480.0) ? fps : 60.0
        let rawEDR = screen.maximumExtendedDynamicRangeColorComponentValue
        let edr: Float = (rawEDR.isFinite && rawEDR >= 1.0) ? Float(rawEDR) : 1.0
        let measured = CachedDisplayMetrics(maxRefreshHz: hz, edrHeadroom: edr)
        cachedMetrics.withLock { $0 = measured }
        return measured
      }
      let metrics = liveMetrics ?? cachedMetrics.withLock { $0 }
      return DisplayEnvironmentInfo(
        maxRefreshHz: metrics.maxRefreshHz,
        isLowPowerMode: lowPower,
        thermalState: thermal,
        edrHeadroom: metrics.edrHeadroom
      )
    }
  }
#endif
