#if os(macOS)
  private import AppKit
  package import SerenaCore
  package import SerenaHostSPI
  private import Synchronization
  package import SerenaLayout

  /// Pure-Swift local `NSEvent` scroll-wheel monitor capturing native trackpad phases, momentum
  /// phases, and precise deltas into a bounded `Mutex` ring buffer with ARC-safe off-main teardown.
  @safe
  package final class MacScrollMonitor: MacScrollMonitorHandle, Sendable {
    private static let ringCapacity: Int = 256
    private static let pointerEvents: NSEvent.EventTypeMask = [
      .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp,
      .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .mouseMoved,
    ]

    private struct RingStorage: Sendable {
      var ring: [MacInputSample]
      var velocity = ScrollVelocitySampler()
      var head: Int = 0
      var count: Int = 0
      var wake: (@Sendable () -> Void)?
      var isUninstalled: Bool = false
      var monitorToken: EventMonitorTokenBox?

      init(wake: @escaping @Sendable () -> Void) {
        self.ring = [MacInputSample](
          repeating: .scroll(MacScrollSample()),
          count: MacScrollMonitor.ringCapacity
        )
        self.wake = wake
      }
    }

    private final class SharedState: Sendable {
      let storage: Mutex<RingStorage>
      let windowRef: WeakWindowBox
      let input: MacNativeSurfaceInput
      let orderedInput: (@Sendable (MacInputSample) -> Bool)?
      let chrome: FrontChromeOverlay

      @MainActor
      init(
        windowRef: WeakWindowBox, wake: @escaping @Sendable () -> Void,
        orderedInput: (@Sendable (MacInputSample) -> Bool)?
      ) {
        self.orderedInput = orderedInput
        self.windowRef = windowRef
        self.chrome = FrontChromeOverlay(frame: .zero)
        self.input = MacNativeSurfaceInput()
        self.storage = Mutex(RingStorage(wake: wake))
      }

      @MainActor
      func checkFocus() {
        guard let window = windowRef.window else { return }
        let previous = input.hasFocusedChild
        _ = input.refreshFocus(in: window)
        if input.hasFocusedChild != previous {
          append(input.hasFocusedChild ? .childFocused : .childResigned)
        }
      }

      @MainActor
      @discardableResult
      func recordEvent(_ event: NSEvent, inactive: Bool = false) -> NSEvent? {
        let key = event.type == .keyDown || event.type == .keyUp
        let fallback = key || event.type == .flagsChanged ? NSApp?.keyWindow : nil
        guard let window = event.window ?? fallback, windowRef.window === window
        else { return event }
        if key {
          checkFocus()
          let flags = KeyModifiers(rawValue: MacScrollMonitor.mapModifiers(event.modifierFlags))
          let handled = input.intercept(event, in: window, modifiers: flags, emit: append)
          return handled ? nil : event
        }
        let mask = NSEvent.EventTypeMask(rawValue: 1 << event.type.rawValue)
        if !inactive && MacScrollMonitor.pointerEvents.contains(mask) {
          let flags = KeyModifiers(rawValue: MacScrollMonitor.mapModifiers(event.modifierFlags))
          checkFocus()
          let hadFocus = input.hasFocusedChild
          let pointer = input.chromePointer(event, in: window, modifiers: flags)
          if hadFocus && !input.hasFocusedChild { append(.childResigned) }
          if let pointer {
            append(.pointer(pointer))
            return nil
          }
          return event
        }
        let native = MacScrollMonitor.extractSample(from: event, in: window)
        if case .scroll(let sample) = native {
          switch input.route(event, sample: sample, in: window) {
          case .child: return event
          case .undecided: return nil
          case .parent:
            append(native)
            return input.placements.isEmpty ? event : nil
          }
        }
        append(native)
        return event
      }

      func append(_ native: MacInputSample) {
        if orderedInput?(native) == true { return }
        let wakeToCall: (@Sendable () -> Void)? = storage.withLock { current in
          guard !current.isUninstalled else { return nil }
          var sample = native
          if case .scroll(var scroll) = native {
            scroll.velocity = current.velocity.sample(
              SIMD2(scroll.deltaX, scroll.deltaY), at: scroll.timestamp,
              reset: scroll.phase == MacScrollPhase.began.rawValue
            )
            sample = .scroll(scroll)
          }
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

    private let state: SharedState

    private init(state: SharedState) {
      self.state = state
    }

    deinit {
      uninstall()
    }

    /// Installs a local scroll-wheel monitor bound strictly to `window` on OS Thread 0.
    package static func install(
      window: NativeSurfaceHandle,
      drawsWhileInactive: Bool = false,
      orderedInput: (@Sendable (MacInputSample) -> Bool)? = nil,
      wake: @escaping @Sendable () -> Void
    ) -> MacScrollMonitor? {
      MacThread0Trampoline.runIfMainThread {
        guard let nsWindow = MacThread0Trampoline.checkedNSWindow(from: window) else {
          return nil
        }
        UserDefaults.standard.register(defaults: ["AppleMomentumScrollSupported": true])
        let shared = SharedState(
          windowRef: WeakWindowBox(nsWindow), wake: wake, orderedInput: orderedInput)
        guard
          let rawToken = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel, .flagsChanged, .magnify, .keyDown, .keyUp, pointerEvents],
            handler: { event in
              let deliver = MainActor.assumeIsolated { shared.recordEvent(event) != nil }
              return deliver ? event : nil
            }
          )
        else {
          return nil
        }
        let tokenBox = EventMonitorTokenBox(rawToken)
        shared.input.observe(nsWindow) { [weak shared] in shared?.checkFocus() }
        if let panel = nsWindow as? SerenaOverlayPanel {
          shared.input.observePanel(panel) { [weak shared] in shared?.append(.panelFocus($0)) }
        }
        if drawsWhileInactive, let content = nsWindow.contentView {
          let tracker = InactivePointerTracker(view: content) { [weak shared] event in
            _ = shared?.recordEvent(event, inactive: true)
          }
          tokenBox.removeTracker = { tracker.remove() }
        }
        shared.storage.withLock { $0.monitorToken = tokenBox }
        return MacScrollMonitor(state: shared)
      } ?? nil
    }

    package var frontChromeLayer: NativeSurfaceHandle? {
      MacThread0Trampoline.runIfMainThread { state.chrome.handle }
    }

    package func presentChrome(_ regions: [FrontChromeRegion]) {
      MacThread0Trampoline.performOnMainThread { [weak state] in
        guard let state, let content = state.windowRef.window?.contentView else { return }
        state.chrome.apply(regions, to: content)
      }
    }

    package func configureSurfaces(_ placements: [NativeSurfacePlacement]) {
      _ = MacThread0Trampoline.runIfMainThread {
        state.input.placements = placements
        if let content = state.windowRef.window?.contentView {
          state.chrome.ensureOnTop(in: content)
        }
        state.checkFocus()
      }
    }

    package func matchShortcuts(_ matches: (@Sendable (KeyEvent) -> Bool)?) {
      _ = MacThread0Trampoline.runIfMainThread { state.input.matches = matches }
    }

    package func refreshChildFocus() {
      _ = MacThread0Trampoline.runIfMainThread { state.checkFocus() }
    }

    package var hasFocusedChild: Bool {
      MacThread0Trampoline.runIfMainThread { state.input.hasFocusedChild } ?? false
    }

    /// Drains up to `maxCount` buffered scroll samples in FIFO order.
    package func drainSamples(maxCount: Int) -> [MacInputSample] {
      guard maxCount > 0 else { return [] }
      _ = MacThread0Trampoline.runIfMainThread { state.checkFocus() }
      return state.storage.withLock { current in
        guard !current.isUninstalled, current.count > 0 else { return [] }
        let toCopy = min(current.count, maxCount)
        var out: [MacInputSample] = []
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
    package func uninstall() {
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
      let input = state.input
      let chrome = state.chrome
      MacThread0Trampoline.performOnMainThread {
        input.uninstall()
        chrome.removeFromSuperview()
        windowBox.window = nil
        token?.remove()
      }
    }

    // MARK: - Sample Extraction

    @MainActor
    private static func extractSample(from event: NSEvent, in window: NSWindow) -> MacInputSample {
      let modifiers = KeyModifiers(rawValue: mapModifiers(event.modifierFlags))
      if event.type == .flagsChanged { return .modifiersChanged(modifiers) }
      let contentView = window.contentView
      let bounds = contentView?.bounds ?? window.contentRect(forFrameRect: window.frame)
      let loc =
        contentView?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
      let x = Float(loc.x)
      let y: Float =
        (contentView?.isFlipped == true) ? Float(loc.y) : Float(bounds.size.height - loc.y)

      if event.type == .magnify {
        let phase: GestureInputPhase
        if event.phase.contains(.cancelled) {
          phase = .cancelled
        } else if event.phase.contains(.ended) {
          phase = .ended
        } else if event.phase.contains(.began) {
          phase = .began
        } else {
          phase = .changed
        }
        return .magnify(
          MagnifyEvent(
            delta: Float(event.magnification), position: SIMD2(x, y), phase: phase
          ))
      }
      if event.type != .scrollWheel {
        let phase: PointerPhase =
          switch event.type {
          case .mouseEntered: .entered
          case .mouseExited: .exited
          default: .moved
          }
        return .pointer(
          PointerEvent(
            position: SIMD2(x, y), phase: phase, modifiers: modifiers, timestamp: event.timestamp
          ))
      }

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

      return .scroll(
        MacScrollSample(
          x: x,
          y: y,
          deltaX: deltaX,
          deltaY: deltaY,
          phase: mapEventPhase(event.phase),
          momentumPhase: mapMomentumPhase(event.momentumPhase),
          isPrecise: precise,
          isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice,
          modifiers: modifiers.rawValue,
          timestamp: event.timestamp
        ))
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
      if flags.contains(.capsLock) { out |= (1 << 4) }
      return out
    }
  }

  /// The tracking area observes inactive windows only. SDL supplies active-window motion.
  @MainActor
  private final class InactivePointerTracker: NSResponder {
    private weak var view: NSView?
    private var area: NSTrackingArea?
    private let record: @MainActor (NSEvent) -> Void

    init(view: NSView, record: @escaping @MainActor (NSEvent) -> Void) {
      self.view = view
      self.record = record
      super.init()
      let area = NSTrackingArea(
        rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
        owner: self, userInfo: nil
      )
      self.area = area
      view.addTrackingArea(area)
    }

    required init?(coder: NSCoder) { nil }

    func remove() {
      if let area { view?.removeTrackingArea(area) }
      area = nil
    }

    override func mouseMoved(with event: NSEvent) { capture(event) }
    override func mouseEntered(with event: NSEvent) { capture(event) }
    override func mouseExited(with event: NSEvent) { capture(event) }

    private func capture(_ event: NSEvent) {
      if event.window?.isKeyWindow == false { record(event) }
    }
  }
#endif
