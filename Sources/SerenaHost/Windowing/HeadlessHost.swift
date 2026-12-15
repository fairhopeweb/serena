package import SerenaCore
package import SerenaHostSPI
import Synchronization

/// Timestamped host event scheduled for deterministic replay on a `HeadlessHost`.
package struct HostScriptEvent: Sendable, Equatable {
  internal static let maxScriptSeconds: Double = 1e15

  package let timestamp: VirtualClock.Instant
  package let event: HostEvent

  package init(timestamp: VirtualClock.Instant, event: HostEvent) {
    self.timestamp = timestamp
    self.event = event
  }

  /// Convenience initializer accepting fractional virtual seconds since epoch `0`.
  package init(atSeconds seconds: Double, event: HostEvent) {
    self.timestamp = Self.instant(forSeconds: seconds)
    self.event = event
  }

  internal static func instant(forSeconds seconds: Double) -> VirtualClock.Instant {
    let clamped = seconds.isFinite ? min(max(seconds, 0.0), Self.maxScriptSeconds) : 0.0
    return VirtualClock.Instant(offset: .seconds(clamped))
  }
}

/// Deterministic headless `PlatformHost` backed by `VirtualClock`, `MemoryClipboard`,
/// scripted timestamped event replay, and in-memory framebuffer capture.
package final class HeadlessHost: PlatformHost, Sendable {
  private struct QueuedScript: Sendable {
    let sequence: UInt64
    let timestamp: VirtualClock.Instant
    let event: HostEvent
  }

  private struct InternalState: Sendable {
    var windowState: WindowState
    var syntheticQueue: [HostEvent] = []
    var scriptQueue: [QueuedScript] = []
    var nextScriptSequence: UInt64 = 0
    var lastPresentedFrame: HostFramebuffer?
    var capturedFrames: [HostFramebuffer] = []
    var maxCapturedFrames: Int
    var presentedFrameCount: UInt64 = 0
    var redrawRequestCount: UInt64 = 0
  }

  package let clock: VirtualClock
  package let memoryClipboard: MemoryClipboard
  private let state: Mutex<InternalState>

  package init(
    config: WindowConfig = WindowConfig(),
    overlaySpec: OverlaySpec? = nil,
    theme: HostTheme = .dark,
    clock: VirtualClock = VirtualClock(),
    clipboard: MemoryClipboard = MemoryClipboard(),
    maxCapturedFrames: Int = 16
  ) {
    self.clock = clock
    self.memoryClipboard = clipboard
    self.state = Mutex(
      InternalState(
        windowState: WindowState(config: config, overlaySpec: overlaySpec, theme: theme),
        maxCapturedFrames: max(maxCapturedFrames, 0)
      )
    )
  }

  package var windowState: WindowState {
    state.withLock { $0.windowState }
  }

  package var clipboard: any ClipboardStore {
    memoryClipboard
  }

  /// Most recently presented framebuffer, if any.
  package var lastPresentedFrame: HostFramebuffer? {
    state.withLock { $0.lastPresentedFrame }
  }

  /// Rolling history of captured framebuffers (bounded by `maxCapturedFrames`).
  package var capturedFrames: [HostFramebuffer] {
    state.withLock { $0.capturedFrames }
  }

  /// Total number of frames handed off via `present(framebuffer:)`.
  package var presentedFrameCount: UInt64 {
    state.withLock { $0.presentedFrameCount }
  }

  /// Total number of `requestRedraw()` calls observed by this host.
  package var redrawRequestCount: UInt64 {
    state.withLock { $0.redrawRequestCount }
  }

  /// Number of scripted events still awaiting future timestamps.
  package var pendingScriptEventCount: Int {
    state.withLock { $0.scriptQueue.count }
  }

  /// Current fullscreen state tracked by this headless host.
  package var isFullScreen: Bool {
    state.withLock { $0.windowState.isFullScreen }
  }

  /// Configured window frame autosave identifier, if any.
  package var frameAutosaveName: String? {
    state.withLock { $0.windowState.frameAutosaveName }
  }

  /// Records a window frame autosave identifier on this headless host.
  package func setFrameAutosaveName(_ name: String) {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.windowState.frameAutosaveName = name.isEmpty ? nil : name
    }
  }

  /// Toggles fullscreen state on this headless host and marks the window for redraw.
  package func toggleFullScreen() {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.windowState.isFullScreen.toggle()
      current.windowState.needsRedraw = true
    }
  }

  /// Schedules a single timestamped `HostScriptEvent` for deterministic virtual-clock replay.
  package func enqueueScript(_ scriptEvent: HostScriptEvent) {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.nextScriptSequence &+= 1
      current.scriptQueue.append(
        QueuedScript(
          sequence: current.nextScriptSequence,
          timestamp: scriptEvent.timestamp,
          event: scriptEvent.event
        )
      )
    }
  }

  /// Schedules a batch of timestamped `HostScriptEvent`s for deterministic replay.
  package func enqueueScript(_ scriptEvents: [HostScriptEvent]) {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      for item in scriptEvents {
        current.nextScriptSequence &+= 1
        current.scriptQueue.append(
          QueuedScript(
            sequence: current.nextScriptSequence,
            timestamp: item.timestamp,
            event: item.event
          )
        )
      }
    }
  }

  /// Advances `clock` to `deadline` (if ahead of `clock.now`) and drains all scripted events due at
  /// or before `deadline` in exact `(timestamp, insertionOrder)` order.
  package func drainDueEvents(upTo deadline: VirtualClock.Instant) -> [HostEvent] {
    state.withLock { current in
      guard current.windowState.isOpen else { return [] }
      if deadline > clock.now {
        clock.advance(to: deadline)
      }
      return Self.extractDueScriptEvents(upTo: deadline, state: &current)
    }
  }

  /// Convenience helper advancing the virtual clock to `seconds` and draining due scripted events.
  package func drainDueEvents(upToSeconds seconds: Double) -> [HostEvent] {
    drainDueEvents(upTo: HostScriptEvent.instant(forSeconds: seconds))
  }

  /// Advances `clock` by `duration` and drains all synthetic and due scripted events.
  package func step(by duration: Duration) -> [HostEvent] {
    precondition(duration >= .zero, "HeadlessHost step duration must be non-negative")
    return state.withLock { current in
      guard current.windowState.isOpen else { return [] }
      clock.advance(by: duration)
      return Self.drainOpenEvents(at: clock.now, state: &current)
    }
  }

  package func pollEvents() -> [HostEvent] {
    state.withLock { current in
      guard current.windowState.isOpen else { return [] }
      return Self.drainOpenEvents(at: clock.now, state: &current)
    }
  }

  package func enqueueSynthetic(_ event: HostEvent) {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.syntheticQueue.append(event)
    }
  }

  package func present(framebuffer: HostFramebuffer) {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.lastPresentedFrame = framebuffer
      current.presentedFrameCount &+= 1
      current.windowState.needsRedraw = false
      if current.maxCapturedFrames > 0 {
        if current.capturedFrames.count >= current.maxCapturedFrames {
          current.capturedFrames.removeFirst()
        }
        current.capturedFrames.append(framebuffer)
      }
    }
  }

  package func requestRedraw() {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.windowState.needsRedraw = true
      current.redrawRequestCount &+= 1
    }
  }

  package func close() {
    state.withLock { current in
      current.windowState.isOpen = false
      current.windowState.isFocused = false
      current.windowState.needsRedraw = false
      current.windowState.hasPendingCloseRequest = false
      current.syntheticQueue.removeAll(keepingCapacity: false)
      current.scriptQueue.removeAll(keepingCapacity: false)
    }
  }

  private static func drainOpenEvents(
    at now: VirtualClock.Instant,
    state: inout InternalState
  ) -> [HostEvent] {
    var drained: [HostEvent] = []
    if !state.syntheticQueue.isEmpty {
      let synthetic = state.syntheticQueue
      state.syntheticQueue.removeAll(keepingCapacity: true)
      for event in synthetic {
        applyWindowEffects(of: event, to: &state.windowState)
        drained.append(event)
      }
    }
    drained.append(contentsOf: extractDueScriptEvents(upTo: now, state: &state))
    return drained
  }

  private static func extractDueScriptEvents(
    upTo deadline: VirtualClock.Instant,
    state: inout InternalState
  ) -> [HostEvent] {
    var ready: [QueuedScript] = []
    var remaining: [QueuedScript] = []
    for entry in state.scriptQueue {
      if entry.timestamp <= deadline {
        ready.append(entry)
      } else {
        remaining.append(entry)
      }
    }
    state.scriptQueue = remaining
    ready.sort { lhs, rhs in
      if lhs.timestamp != rhs.timestamp {
        return lhs.timestamp < rhs.timestamp
      }
      return lhs.sequence < rhs.sequence
    }
    var output: [HostEvent] = []
    output.reserveCapacity(ready.count)
    for entry in ready {
      applyWindowEffects(of: entry.event, to: &state.windowState)
      output.append(entry.event)
    }
    return output
  }

  private static func applyWindowEffects(of event: HostEvent, to windowState: inout WindowState) {
    switch event {
    case .resize(let width, let height):
      guard width.isFinite && width >= 0.0 && height.isFinite && height >= 0.0 else {
        return
      }
      windowState.width = width
      windowState.height = height
      windowState.needsRedraw = true
    case .scaleChange(let scale):
      guard scale.isFinite && scale > 0.0 else {
        return
      }
      windowState.scaleFactor = min(max(scale, 0.25), 16.0)
      windowState.needsRedraw = true
    case .focusChange(let focused):
      windowState.isFocused = focused
    case .accessibilityDisplayChange:
      windowState.needsRedraw = true
    case .themeChange(let theme):
      windowState.theme = theme
      windowState.needsRedraw = true
    case .closeRequested:
      windowState.hasPendingCloseRequest = true
    case .safeAreaChange(let insets):
      windowState.safeAreaInsets = WindowConfig.sanitizeInsets(insets)
      windowState.needsRedraw = true
    case .liveResizeChange(let active):
      windowState.isInLiveResize = active
    case .nativeSurfaceFocused, .nativeSurfaceShortcut, .pointer, .key, .modifiersChanged,
      .scroll, .ime, .fileDragHover, .fileDragLeave, .fileDropBegan, .fileDropResolved,
      .fileDrop, .magnify, .scenePhaseChange, .systemWake, .displaysDidWake, .openURL:
      break
    }
  }
}
