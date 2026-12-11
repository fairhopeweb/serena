#if os(macOS)
  private import AppKit
  public import SerenaCore
  public import SerenaHostSPI
  private import Synchronization

  /// Pure-Swift local `NSEvent` scroll-wheel monitor capturing native trackpad phases, momentum
  /// phases, and precise deltas into a bounded `Mutex` ring buffer with ARC-safe off-main teardown.
  @safe
  public final class MacScrollMonitor: MacScrollMonitorHandle, Sendable {
    private static let ringCapacity: Int = 256

    private struct RingStorage: Sendable {
      var ring: [MacScrollSample]
      var head: Int = 0
      var count: Int = 0
      var wake: (@Sendable () -> Void)?
      var isUninstalled: Bool = false
      var monitorToken: EventMonitorTokenBox?

      init(wake: @escaping @Sendable () -> Void) {
        self.ring = [MacScrollSample](
          repeating: MacScrollSample(),
          count: MacScrollMonitor.ringCapacity
        )
        self.wake = wake
      }
    }

    /// Thread-0-only weak window holder so the monitor never retains or dangles `NSWindow`.
    @MainActor
    private final class WindowRef {
      weak var window: NSWindow?
      init(_ window: NSWindow) { self.window = window }
    }

    private final class SharedState: Sendable {
      let storage: Mutex<RingStorage>
      let windowRef: MainActorWindowBox

      init(windowRef: MainActorWindowBox, wake: @escaping @Sendable () -> Void) {
        self.windowRef = windowRef
        self.storage = Mutex(RingStorage(wake: wake))
      }

      @MainActor
      func recordEvent(_ event: NSEvent) {
        guard let eventWindow = event.window,
          let targetWindow = windowRef.window,
          eventWindow === targetWindow
        else {
          return
        }
        let sample = MacScrollMonitor.extractSample(from: event, in: eventWindow)
        let wakeToCall: (@Sendable () -> Void)? = storage.withLock { current in
          guard !current.isUninstalled else { return nil }
          if current.count < MacScrollMonitor.ringCapacity {
            let tail = (current.head + current.count) % MacScrollMonitor.ringCapacity
            current.ring[tail] = sample
            current.count += 1
          } else {
            current.ring[current.head] = sample
            current.head = (current.head + 1) % MacScrollMonitor.ringCapacity
          }
          return current.wake
        }
        wakeToCall?()
      }
    }

    /// `@safe` Sendable container for the `@MainActor`-isolated `WindowRef`.
    @safe
    private final class MainActorWindowBox: @unchecked Sendable {
      private let ref: WindowRef

      @MainActor
      init(_ window: NSWindow) {
        self.ref = WindowRef(window)
      }

      @MainActor
      var window: NSWindow? {
        ref.window
      }

      @MainActor
      func clear() {
        ref.window = nil
      }
    }

    private let state: SharedState

    private init(state: SharedState) {
      self.state = state
    }

    deinit {
      uninstall()
    }

    /// Installs a local scroll-wheel monitor bound strictly to `window` on OS Thread 0.
    public static func install(
      window: NativeSurfaceHandle,
      wake: @escaping @Sendable () -> Void
    ) -> MacScrollMonitor? {
      MacThread0Trampoline.runIfMainThread {
        guard let nsWindow = MacThread0Trampoline.checkedNSWindow(from: window) else {
          return nil
        }
        UserDefaults.standard.register(defaults: ["AppleMomentumScrollSupported": true])
        let windowBox = MainActorWindowBox(nsWindow)
        let shared = SharedState(windowRef: windowBox, wake: wake)
        guard
          let rawToken = NSEvent.addLocalMonitorForEvents(
            matching: .scrollWheel,
            handler: { event in
              MainActor.assumeIsolated {
                shared.recordEvent(event)
              }
              return event
            }
          )
        else {
          return nil
        }
        let tokenBox = EventMonitorTokenBox(rawToken)
        shared.storage.withLock { $0.monitorToken = tokenBox }
        return MacScrollMonitor(state: shared)
      } ?? nil
    }

    /// Drains up to `maxCount` buffered scroll samples in FIFO order.
    public func drainSamples(maxCount: Int) -> [MacScrollSample] {
      guard maxCount > 0 else { return [] }
      return state.storage.withLock { current in
        guard !current.isUninstalled, current.count > 0 else { return [] }
        let toCopy = min(current.count, maxCount)
        var out: [MacScrollSample] = []
        out.reserveCapacity(toCopy)
        for index in 0..<toCopy {
          out.append(current.ring[(current.head + index) % Self.ringCapacity])
        }
        current.head = (current.head + toCopy) % Self.ringCapacity
        current.count -= toCopy
        if current.count == 0 {
          current.head = 0
        }
        return out
      }
    }

    /// Idempotently removes the `NSEvent` monitor, marshaling teardown onto Thread 0 if invoked
    /// from a background thread.
    public func uninstall() {
      let token: EventMonitorTokenBox? = state.storage.withLock { current in
        guard !current.isUninstalled else { return nil }
        current.isUninstalled = true
        current.wake = nil
        current.head = 0
        current.count = 0
        let existing = current.monitorToken
        current.monitorToken = nil
        return existing
      }
      let windowBox = state.windowRef
      if let token {
        MacThread0Trampoline.performOnMainThread {
          windowBox.clear()
          token.remove()
        }
      } else {
        MacThread0Trampoline.performOnMainThread {
          windowBox.clear()
        }
      }
    }

    // MARK: - Sample Extraction

    @MainActor
    private static func extractSample(from event: NSEvent, in window: NSWindow) -> MacScrollSample {
      let contentView = window.contentView
      let bounds = contentView?.bounds ?? window.contentRect(forFrameRect: window.frame)
      let loc =
        contentView?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
      let x = Float(loc.x)
      let y: Float =
        (contentView?.isFlipped == true) ? Float(loc.y) : Float(bounds.size.height - loc.y)

      let precise = event.hasPreciseScrollingDeltas
      var rawX = event.scrollingDeltaX
      var rawY = event.scrollingDeltaY
      if !precise && rawX == 0.0 && rawY == 0.0 {
        rawX = event.deltaX
        rawY = event.deltaY
      }
      let negX = Float(-rawX)
      let negY = Float(-rawY)
      let deltaX: Float = negX == 0.0 ? 0.0 : negX
      let deltaY: Float = negY == 0.0 ? 0.0 : negY

      return MacScrollSample(
        x: x,
        y: y,
        deltaX: deltaX,
        deltaY: deltaY,
        phase: mapEventPhase(event.phase),
        momentumPhase: mapMomentumPhase(event.momentumPhase),
        hasPrecise: precise ? 1 : 0,
        modifiers: mapModifiers(event.modifierFlags),
        timestamp: event.timestamp
      )
    }

    private static func mapEventPhase(_ phase: NSEvent.Phase) -> UInt8 {
      if phase.contains(.cancelled) { return MacScrollPhase.cancelled.rawValue }
      if phase.contains(.ended) { return MacScrollPhase.ended.rawValue }
      if phase.contains(.began) { return MacScrollPhase.began.rawValue }
      if phase.contains(.changed) { return MacScrollPhase.changed.rawValue }
      if phase.contains(.mayBegin) { return MacScrollPhase.mayBegin.rawValue }
      if phase.contains(.stationary) { return MacScrollPhase.stationary.rawValue }
      return MacScrollPhase.none.rawValue
    }

    private static func mapMomentumPhase(_ phase: NSEvent.Phase) -> UInt8 {
      if phase.contains(.cancelled) { return MacScrollMomentumPhase.cancelled.rawValue }
      if phase.contains(.ended) { return MacScrollMomentumPhase.ended.rawValue }
      if phase.contains(.began) { return MacScrollMomentumPhase.began.rawValue }
      if phase.contains(.changed) { return MacScrollMomentumPhase.changed.rawValue }
      return MacScrollMomentumPhase.none.rawValue
    }

    private static func mapModifiers(_ flags: NSEvent.ModifierFlags) -> UInt8 {
      var out: UInt8 = 0
      if flags.contains(.shift) { out |= (1 << 0) }
      if flags.contains(.control) { out |= (1 << 1) }
      if flags.contains(.option) { out |= (1 << 2) }
      if flags.contains(.command) { out |= (1 << 3) }
      return out
    }
  }
#endif
