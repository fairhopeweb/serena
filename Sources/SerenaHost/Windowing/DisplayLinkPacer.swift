package import SerenaCore
package import SerenaHostSPI
import Synchronization

#if os(macOS)
  internal import SerenaMacWindow
#endif

/// Active motion/render pacing demand submitted to `DisplayLinkStateMachine`.
@frozen
package enum DisplayLinkDemand:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case none = 0
  case ambient = 1
  case interactive = 2
}

/// Thermal, Low Power Mode, focus, and warm-coasting policy for `DisplayLinkStateMachine`.
@frozen
package struct DisplayLinkPacingPolicy: BitwiseCopyable, Sendable, Equatable {
  package var lowPowerModeCapHz: Double
  package var seriousThermalCapHz: Double
  package var criticalThermalCapHz: Double
  package var unfocusedFPS: Double
  package var ambientFPS: Double
  package var coastDurationSeconds: Double

  @inlinable
  package init(
    lowPowerModeCapHz: Double = 60.0,
    seriousThermalCapHz: Double = 60.0,
    criticalThermalCapHz: Double = 30.0,
    unfocusedFPS: Double = 30.0,
    ambientFPS: Double = 30.0,
    coastDurationSeconds: Double = 0.150
  ) {
    self.lowPowerModeCapHz = Self.sanitizeFPS(lowPowerModeCapHz, fallback: 60.0)
    self.seriousThermalCapHz = Self.sanitizeFPS(seriousThermalCapHz, fallback: 60.0)
    self.criticalThermalCapHz = Self.sanitizeFPS(criticalThermalCapHz, fallback: 30.0)
    self.unfocusedFPS = Self.sanitizeFPS(unfocusedFPS, fallback: 30.0)
    self.ambientFPS = Self.sanitizeFPS(ambientFPS, fallback: 30.0)
    self.coastDurationSeconds =
      (coastDurationSeconds.isFinite && coastDurationSeconds >= 0.0)
      ? min(coastDurationSeconds, 5.0) : 0.150
  }

  @inlinable
  internal static func sanitizeFPS(_ fps: Double, fallback: Double) -> Double {
    (fps.isFinite && fps >= 1.0 && fps <= 480.0) ? fps : fallback
  }
}

/// Pure, `Attempt`-fenced `SerenaCore.StateMachine` managing 120 Hz ProMotion display-link pacing,
/// 150 ms warm coasting after animations settle (for zero cold-start latency on rapid bursts while
/// achieving 0 wakeups once idle), Low Power Mode 60 Hz capping, thermal throttling, and
/// unfocused/ambient FPS steering.
package enum DisplayLinkStateMachine: StateMachine {
  package enum Phase: Sendable, Equatable {
    case idle
    case active(demand: DisplayLinkDemand, effectiveFPS: Double)
    case coasting(attempt: Attempt, deadline: Double, effectiveFPS: Double)
  }

  package struct State: Sendable, Equatable {
    package var phase: Phase
    package var policy: DisplayLinkPacingPolicy
    package var environment: DisplayEnvironmentInfo
    package var isFocused: Bool

    package init(
      phase: Phase = .idle,
      policy: DisplayLinkPacingPolicy = DisplayLinkPacingPolicy(),
      environment: DisplayEnvironmentInfo = DisplayEnvironmentInfo(),
      isFocused: Bool = true
    ) {
      self.phase = phase
      self.policy = policy
      self.environment = environment
      self.isFocused = isFocused
    }

    package var isRunning: Bool {
      switch phase {
      case .idle: return false
      case .active, .coasting: return true
      }
    }

    package var effectiveFPS: Double {
      switch phase {
      case .idle:
        return DisplayLinkStateMachine.resolveTargetFPS(
          demand: .interactive, policy: policy, environment: environment, isFocused: isFocused
        )
      case .active(_, let fps), .coasting(_, _, let fps):
        return fps
      }
    }
  }

  package enum Event: Sendable, Equatable {
    case demandChanged(DisplayLinkDemand, now: Double)
    case environmentChanged(DisplayEnvironmentInfo, isFocused: Bool, now: Double)
    case coastTimeout(attempt: Attempt, now: Double)
    case tick(now: Double)
    case stopImmediately
  }

  package enum Effect: Sendable, Equatable {
    case startDisplayLink(targetFPS: Double)
    case updateTargetFPS(Double)
    case stopDisplayLink
    case scheduleCoastTimeout(attempt: Attempt, due: Double)
    case cancelCoastTimeout(attempt: Attempt)
  }

  package static func resolveTargetFPS(
    demand: DisplayLinkDemand,
    policy: DisplayLinkPacingPolicy,
    environment: DisplayEnvironmentInfo,
    isFocused: Bool
  ) -> Double {
    var fps = DisplayLinkPacingPolicy.sanitizeFPS(environment.maxRefreshHz, fallback: 60.0)
    if environment.isLowPowerMode {
      fps = min(fps, policy.lowPowerModeCapHz)
    }
    switch environment.thermalState {
    case .nominal, .fair:
      break
    case .serious:
      fps = min(fps, policy.seriousThermalCapHz)
    case .critical:
      fps = min(fps, policy.criticalThermalCapHz)
    }
    if !isFocused {
      fps = min(fps, policy.unfocusedFPS)
    }
    if demand == .ambient {
      fps = min(fps, policy.ambientFPS)
    }
    return max(fps, 1.0)
  }

  package static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch event {
    case .stopImmediately:
      return handleStopImmediately(state: &state, sequence: &sequence)

    case .demandChanged(let demand, let rawNow):
      return handleDemandChanged(demand, now: sanitize(rawNow), state: &state, sequence: &sequence)

    case .environmentChanged(let env, let focused, let rawNow):
      state.environment = env
      state.isFocused = focused
      return handleEnvironmentUpdate(now: sanitize(rawNow), state: &state)

    case .coastTimeout(let got, let rawNow):
      let now = sanitize(rawNow)
      guard case .coasting(let expected, let deadline, _) = state.phase,
        got == expected && now >= deadline
      else {
        return .none
      }
      state.phase = .idle
      return .one(.stopDisplayLink)

    case .tick(let rawNow):
      let now = sanitize(rawNow)
      guard case .coasting(_, let deadline, _) = state.phase, now >= deadline else {
        return .none
      }
      _ = sequence.next()
      state.phase = .idle
      return .one(.stopDisplayLink)
    }
  }

  private static func handleStopImmediately(
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    switch state.phase {
    case .idle:
      return .none
    case .active:
      _ = sequence.next()
      state.phase = .idle
      return .one(.stopDisplayLink)
    case .coasting(let attempt, _, _):
      _ = sequence.next()
      state.phase = .idle
      return .two(.cancelCoastTimeout(attempt: attempt), .stopDisplayLink)
    }
  }

  private static func handleDemandChanged(
    _ demand: DisplayLinkDemand,
    now: Double,
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    switch (state.phase, demand) {
    case (.idle, .none):
      return .none

    case (.idle, .ambient), (.idle, .interactive):
      let fps = resolveTargetFPS(
        demand: demand, policy: state.policy, environment: state.environment,
        isFocused: state.isFocused
      )
      state.phase = .active(demand: demand, effectiveFPS: fps)
      return .one(.startDisplayLink(targetFPS: fps))

    case (.active(_, let currentFPS), .none):
      let coast = state.policy.coastDurationSeconds
      if coast <= 0.0 {
        _ = sequence.next()
        state.phase = .idle
        return .one(.stopDisplayLink)
      }
      let attempt = sequence.next()
      let deadline = now + coast
      state.phase = .coasting(attempt: attempt, deadline: deadline, effectiveFPS: currentFPS)
      return .one(.scheduleCoastTimeout(attempt: attempt, due: deadline))

    case (.active(let oldDemand, let oldFPS), .ambient),
      (.active(let oldDemand, let oldFPS), .interactive):
      let fps = resolveTargetFPS(
        demand: demand, policy: state.policy, environment: state.environment,
        isFocused: state.isFocused
      )
      if oldDemand == demand && oldFPS == fps { return .none }
      state.phase = .active(demand: demand, effectiveFPS: fps)
      return oldFPS != fps ? .one(.updateTargetFPS(fps)) : .none

    case (.coasting, .none):
      return .none

    case (.coasting(let attempt, _, let oldFPS), .ambient),
      (.coasting(let attempt, _, let oldFPS), .interactive):
      _ = sequence.next()
      let fps = resolveTargetFPS(
        demand: demand, policy: state.policy, environment: state.environment,
        isFocused: state.isFocused
      )
      state.phase = .active(demand: demand, effectiveFPS: fps)
      if oldFPS != fps {
        return .two(.cancelCoastTimeout(attempt: attempt), .updateTargetFPS(fps))
      }
      return .one(.cancelCoastTimeout(attempt: attempt))
    }
  }

  private static func handleEnvironmentUpdate(
    now _: Double,
    state: inout State
  ) -> Effects<Effect> {
    switch state.phase {
    case .idle:
      return .none
    case .active(let demand, let oldFPS):
      let fps = resolveTargetFPS(
        demand: demand, policy: state.policy, environment: state.environment,
        isFocused: state.isFocused
      )
      guard fps != oldFPS else { return .none }
      state.phase = .active(demand: demand, effectiveFPS: fps)
      return .one(.updateTargetFPS(fps))
    case .coasting(let attempt, let deadline, let oldFPS):
      let fps = resolveTargetFPS(
        demand: .interactive, policy: state.policy, environment: state.environment,
        isFocused: state.isFocused
      )
      guard fps != oldFPS else { return .none }
      state.phase = .coasting(attempt: attempt, deadline: deadline, effectiveFPS: fps)
      return .one(.updateTargetFPS(fps))
    }
  }

  private static func sanitize(_ value: Double) -> Double {
    value.isFinite ? value : 0.0
  }
}

internal protocol PacedDisplayLink: MacDisplayLinkHandle {
  var scanoutLeadSeconds: Double? { get }
  func currentEnvironment() -> DisplayEnvironmentInfo?
  func setTargetFPS(_ fps: Double)
}

#if os(macOS)
  extension MacDisplayLink: PacedDisplayLink {}
#endif

/// One window's animation policy, display clock and monotonic scanout predictions.
package final class DisplayLinkPacer: Sendable {
  private struct Storage: Sendable {
    var machine: StateMachineRunner<DisplayLinkStateMachine>
    var lastDeliveredScanout: Double = -1
    var coastTask: Task<Void, Never>?
  }

  private let displayLink: (any PacedDisplayLink)?
  private let storage: Mutex<Storage>
  private let pulse = DisplayLinkPulse()

  /// Supply the borrowed native window on OS Thread 0. Without an attached window, the
  /// effective per-display interval supplies the clock without creating a hardware link.
  package convenience init(
    policy: DisplayLinkPacingPolicy = DisplayLinkPacingPolicy(),
    initialEnvironment: DisplayEnvironmentInfo? = nil,
    useNativeDisplayLink: Bool = true,
    window: NativeSurfaceHandle? = nil,
    onTick: (@Sendable () -> Void)? = nil
  ) {
    let link: (any PacedDisplayLink)?
    #if os(macOS)
      link = useNativeDisplayLink ? window.map { MacDisplayLink(window: $0) } : nil
    #else
      link = nil
    #endif
    let environment =
      initialEnvironment
      ?? (useNativeDisplayLink
        ? Self.queryNativeEnvironment(for: window) : DisplayEnvironmentInfo())
    self.init(policy: policy, environment: environment, displayLink: link, onTick: onTick)
  }

  internal init(
    policy: DisplayLinkPacingPolicy,
    environment: DisplayEnvironmentInfo,
    displayLink: (any PacedDisplayLink)?,
    onTick: (@Sendable () -> Void)? = nil
  ) {
    self.displayLink = displayLink
    let initial = DisplayLinkStateMachine.State(policy: policy, environment: environment)
    storage = Mutex(Storage(machine: StateMachineRunner(initialState: initial)))
    setOnTick(onTick)
  }

  deinit { invalidate() }

  /// Detach before the host releases its window. The native target never borrows the handle again.
  package func invalidate() {
    stopImmediately()
    displayLink?.invalidate()
  }

  package static func queryNativeEnvironment(
    for window: NativeSurfaceHandle? = nil
  ) -> DisplayEnvironmentInfo {
    #if os(macOS)
      MacDisplayLink.queryEnvironment(for: window)
    #else
      DisplayEnvironmentInfo()
    #endif
  }

  package var state: DisplayLinkStateMachine.State { storage.withLock { $0.machine.state } }
  package var isRunning: Bool { state.isRunning }
  package var maximumRefreshHz: Double { state.environment.maxRefreshHz }
  package var effectiveRefreshHz: Double { state.effectiveFPS }
  package var effectiveFrameIntervalSeconds: Double { 1 / max(effectiveRefreshHz, 1) }

  package func setOnTick(_ handler: (@Sendable () -> Void)?) {
    displayLink?.setOnTick { [pulse] in
      pulse.signal()
      handler?()
    }
  }

  /// Updates active animation/render demand and applies start/stop/coast display-link effects.
  package func setDemand(_ demand: DisplayLinkDemand, now: Double) {
    send(.demandChanged(demand, now: now), now: now)
  }

  /// Read the attached screen only on Thread 0. Other callers keep this window's measurements.
  package func updateEnvironment(
    _ environment: DisplayEnvironmentInfo? = nil,
    isFocused: Bool,
    now: Double
  ) {
    let resolved = environment ?? displayLink?.currentEnvironment() ?? state.environment
    send(.environmentChanged(resolved, isFocused: isFocused, now: now), now: now)
  }

  package func pollCoasting(now: Double) {
    send(.tick(now: now), now: now)
  }

  package func stopImmediately() {
    send(.stopImmediately, now: 0)
  }

  /// Serialize state transitions and the complete effect batch together. Native setters only
  /// publish intent and marshal to Thread 0; they never synchronously call the tick handler.
  private func send(_ event: DisplayLinkStateMachine.Event, now: Double) {
    storage.withLock { current in
      let effects = current.machine.send(event)
      effects.forEachEffect { effect in
        switch effect {
        case .startDisplayLink(let fps):
          displayLink?.setTargetFPS(fps)
          _ = displayLink?.start()
        case .updateTargetFPS(let fps):
          displayLink?.setTargetFPS(fps)
        case .stopDisplayLink:
          current.coastTask?.cancel()
          current.coastTask = nil
          _ = displayLink?.stop()
        case .scheduleCoastTimeout(let attempt, let due):
          let delay = due.isFinite ? min(max(due - (now.isFinite ? now : 0), 0.001), 5) : 0.150
          current.coastTask = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.send(.coastTimeout(attempt: attempt, now: due), now: due)
          }
        case .cancelCoastTimeout:
          current.coastTask?.cancel()
          current.coastTask = nil
        }
      }
    }
  }

  /// Wait for a real callback or the policy deadline if hidden, occluded, or headless.
  package func waitForNextFrame(after start: ContinuousClock.Instant) async {
    let deadline = start.advanced(by: .seconds(effectiveFrameIntervalSeconds))
    guard ContinuousClock.now < deadline else {
      await Task.yield()
      return
    }
    if displayLink?.isRunning == true {
      await pulse.wait(after: start, until: deadline)
    } else {
      try? await Task.sleep(until: deadline, clock: .continuous)
    }
  }

  /// Project a fresh native scanout into session time, ignoring expired or paused samples.
  package func nextPresentationTimestamp(now rawNow: Double) -> Double {
    let now = rawNow.isFinite ? max(rawNow, 0) : 0
    return storage.withLock { current in
      let interval = 1 / max(current.machine.state.effectiveFPS, 1)
      let lead = current.machine.state.isRunning ? displayLink?.scanoutLeadSeconds : nil
      var predicted = now + (lead ?? interval)
      if predicted <= current.lastDeliveredScanout {
        predicted = current.lastDeliveredScanout + max(interval * 0.01, 1e-6)
      }
      current.lastDeliveredScanout = predicted
      return predicted
    }
  }
}

/// Single-consumer edge-triggered wake. A tick during rendering satisfies the next wait; no
/// backlog accumulates, and a late tick cannot cancel the following frame's deadline.
private final class DisplayLinkPulse: Sendable {
  private struct State: Sendable {
    var lastTick: ContinuousClock.Instant?
    var deadline: Task<Void, Never>?
  }
  private let state = Mutex(State())

  func signal() {
    let task = state.withLock { current in
      current.lastTick = .now
      return current.deadline
    }
    task?.cancel()
  }

  func wait(after start: ContinuousClock.Instant, until deadline: ContinuousClock.Instant) async {
    let task = state.withLock { current -> Task<Void, Never>? in
      let interval = start.duration(to: deadline)
      // Give a live clock half a frame of scheduling slack. Racing the normal scanout with
      // an equal-period timer would issue two frames when a callback is slightly late.
      let timeout: ContinuousClock.Instant
      if let tick = current.lastTick {
        guard tick < start else { return nil }
        timeout = tick.duration(to: start) < interval ? deadline + interval / 2 : deadline
      } else {
        timeout = deadline
      }
      let sleeper = Task<Void, Never> {
        try? await Task.sleep(until: timeout, clock: .continuous)
      }
      current.deadline = sleeper
      return sleeper
    }
    guard let task else { return }
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    state.withLock { $0.deadline = nil }
  }
}
