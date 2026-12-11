#if os(macOS)
  private import AppKit
  private import QuartzCore
  package import SerenaCore
  package import SerenaHostSPI
  private import Synchronization

  /// Thread-0 attachment, thread-safe lifecycle and atomic publication of scanout samples.
  package final class MacDisplayLink: MacDisplayLinkHandle, Sendable {
    private enum Phase { case paused, running, invalidated }

    private struct SnapshotStorage: Sendable {
      var phase: Phase = .paused
      var targetFPS: Float?
      var sample = DisplayLinkSample(
        targetScanoutSeconds: 0, firedAtSeconds: 0, nominalRefreshHz: 60, tickCount: 0
      )
      var onTick: (@Sendable () -> Void)?
    }

    private final class SharedStorage: Sendable {
      let mutex: Mutex<SnapshotStorage>

      init(onTick: (@Sendable () -> Void)?) {
        mutex = Mutex(SnapshotStorage(onTick: onTick))
      }
    }

    @MainActor
    private final class DisplayLinkTarget: NSObject {
      private let storage: SharedStorage
      private var link: CADisplayLink?
      private weak var window: NSWindow?

      init?(storage: SharedStorage, handle: NativeSurfaceHandle?) {
        self.storage = storage
        super.init()
        let selector = #selector(handleTick(_:))
        let created: CADisplayLink
        if let handle {
          guard let win = MacThread0Trampoline.checkedNSWindow(from: handle) else { return nil }
          window = win
          created = win.displayLink(target: self, selector: selector)
        } else if let screen = NSScreen.main ?? NSScreen.screens.first {
          created = screen.displayLink(target: self, selector: selector)
        } else {
          return nil
        }
        created.isPaused = true
        created.add(to: .main, forMode: .common)
        link = created
      }

      /// Re-read the desired state on Thread 0: a queued stop cannot pause a later restart.
      func synchronize() {
        guard let link else { return }
        let (phase, fps) = storage.mutex.withLock { ($0.phase, $0.targetFPS) }
        switch phase {
        case .invalidated:
          link.invalidate()
          self.link = nil
        case .paused:
          link.isPaused = true
        case .running:
          if let fps {
            link.preferredFrameRateRange = CAFrameRateRange(
              minimum: min(30, fps), maximum: fps, preferred: fps
            )
          }
          link.isPaused = false
        }
      }

      func environment() -> DisplayEnvironmentInfo {
        MacDisplayLink.environment(screen: window?.screen ?? NSScreen.main)
      }

      @objc
      private func handleTick(_ displayLink: CADisplayLink) {
        let fired = CACurrentMediaTime()
        let target = displayLink.targetTimestamp
        let duration = displayLink.duration
        let hz = duration > 0 ? 1 / duration : 0
        let callback: (@Sendable () -> Void)? = storage.mutex.withLock { current in
          guard current.phase == .running else { return nil }
          current.sample = DisplayLinkSample(
            targetScanoutSeconds: target, firedAtSeconds: fired,
            nominalRefreshHz: (1...480).contains(hz) ? hz : 60,
            tickCount: current.sample.tickCount &+ 1
          )
          return current.onTick
        }
        callback?()
      }
    }

    private let storage: SharedStorage
    private let target: DisplayLinkTarget?

    /// Construct while the borrowed window handle is live on Thread 0. Never enqueue a raw
    /// handle for later dereference, or silently attach an unavailable window to another display.
    package init(
      window: NativeSurfaceHandle? = nil,
      onTick: (@Sendable () -> Void)? = nil
    ) {
      let shared = SharedStorage(onTick: onTick)
      self.storage = shared
      self.target =
        MacThread0Trampoline.runIfMainThread {
          DisplayLinkTarget(storage: shared, handle: window)
        } ?? nil
    }

    deinit { invalidate() }

    package var isAvailable: Bool {
      target != nil && storage.mutex.withLock { $0.phase != .invalidated }
    }

    package var isRunning: Bool {
      storage.mutex.withLock { $0.phase == .running }
    }

    package func setOnTick(_ handler: (@Sendable () -> Void)?) {
      storage.mutex.withLock { current in
        guard current.phase != .invalidated else { return }
        current.onTick = handler
      }
    }

    package func setTargetFPS(_ fps: Double) {
      guard (1...480).contains(fps), let target else { return }
      let apply = storage.mutex.withLock { current in
        current.targetFPS = Float(fps)
        return current.phase == .running
      }
      if apply { MacThread0Trampoline.performOnMainThread { target.synchronize() } }
    }

    @discardableResult
    package func start() -> Bool { transition(to: .running) }

    @discardableResult
    package func stop() -> Bool { transition(to: .paused) }

    package func invalidate() { _ = transition(to: .invalidated) }

    private func transition(to phase: Phase) -> Bool {
      let valid = storage.mutex.withLock { current in
        guard current.phase != .invalidated, target != nil || phase == .invalidated else {
          return false
        }
        current.phase = phase
        if phase == .invalidated { current.onTick = nil }
        return true
      }
      if valid, let target {
        MacThread0Trampoline.performOnMainThread { target.synchronize() }
      }
      return valid
    }

    package func readSnapshot() -> DisplayLinkSample? {
      storage.mutex.withLock { $0.phase == .invalidated ? nil : $0.sample }
    }

    @discardableResult
    package func simulateTickForTesting(
      targetScanoutSeconds: Double,
      firedAtSeconds: Double,
      nominalRefreshHz: Double
    ) -> Bool {
      storage.mutex.withLock { current in
        guard current.phase != .invalidated else { return false }
        current.sample = DisplayLinkSample(
          targetScanoutSeconds: targetScanoutSeconds, firedAtSeconds: firedAtSeconds,
          nominalRefreshHz: nominalRefreshHz, tickCount: current.sample.tickCount &+ 1
        )
        return true
      }
    }

    /// Uses the weak window reference, never a borrowed handle after attachment.
    package func currentEnvironment() -> DisplayEnvironmentInfo? {
      guard let target else { return nil }
      return MacThread0Trampoline.runIfMainThread { target.environment() }
    }

    /// Time remaining until the next scanout, in Core Animation's monotonic clock domain.
    package var scanoutLeadSeconds: Double? {
      guard let sample = readSnapshot(), sample.tickCount > 0 else { return nil }
      let lead = sample.targetScanoutSeconds - CACurrentMediaTime()
      return lead > 0 && lead <= 0.1 ? lead : nil
    }

    package static func queryEnvironment(
      for window: NativeSurfaceHandle? = nil
    ) -> DisplayEnvironmentInfo {
      MacThread0Trampoline.runIfMainThread {
        let screen = window.flatMap { MacThread0Trampoline.checkedNSWindow(from: $0)?.screen }
        return environment(screen: screen ?? NSScreen.main)
      } ?? DisplayEnvironmentInfo()
    }

    @MainActor
    private static func environment(screen: NSScreen?) -> DisplayEnvironmentInfo {
      let proc = ProcessInfo.processInfo
      let thermal: ThermalLevel
      switch proc.thermalState {
      case .nominal: thermal = .nominal
      case .fair: thermal = .fair
      case .serious: thermal = .serious
      case .critical: thermal = .critical
      @unknown default: thermal = .nominal
      }
      let screen = screen ?? NSScreen.screens.first
      var hz = Double(screen?.maximumFramesPerSecond ?? 0)
      if !(1...480).contains(hz), let interval = screen?.minimumRefreshInterval, interval > 0 {
        hz = 1 / interval
      }
      return DisplayEnvironmentInfo(
        maxRefreshHz: hz, isLowPowerMode: proc.isLowPowerModeEnabled, thermalState: thermal,
        edrHeadroom: Float(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
      )
    }
  }
#endif
