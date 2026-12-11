public import SerenaCore
public import SerenaHostSPI
import Synchronization

#if os(macOS)
  internal import SerenaMacWindow
#endif

/// Active motion/render pacing demand submitted to `DisplayLinkStateMachine`.
@frozen
public enum DisplayLinkDemand: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case none = 0
  case ambient = 1
  case interactive = 2
}

/// Thermal, Low Power Mode, focus, and warm-coasting policy for `DisplayLinkStateMachine`.
@frozen
public struct DisplayLinkPacingPolicy: BitwiseCopyable, Sendable, Equatable {
  public var lowPowerModeCapHz: Double
  public var seriousThermalCapHz: Double
  public var criticalThermalCapHz: Double
  public var unfocusedFPS: Double
  public var ambientFPS: Double
  public var coastDurationSeconds: Double

  @inlinable
  public init(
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
public enum DisplayLinkStateMachine: StateMachine {
  public enum Phase: Sendable, Equatable {
    case idle
    case active(demand: DisplayLinkDemand, effectiveFPS: Double)
    case coasting(attempt: Attempt, deadline: Double, effectiveFPS: Double)
  }

  public struct State: Sendable, Equatable {
    public var phase: Phase
    public var policy: DisplayLinkPacingPolicy
    public var environment: DisplayEnvironmentInfo
    public var isFocused: Bool

    public init(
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

    public var isRunning: Bool {
      switch phase {
      case .idle: return false
      case .active, .coasting: return true
      }
    }

    public var effectiveFPS: Double {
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

  public enum Event: Sendable, Equatable {
    case demandChanged(DisplayLinkDemand, now: Double)
    case environmentChanged(DisplayEnvironmentInfo, isFocused: Bool, now: Double)
    case coastTimeout(attempt: Attempt, now: Double)
    case tick(now: Double)
    case stopImmediately
  }

  public enum Effect: Sendable, Equatable {
    case startDisplayLink(targetFPS: Double)
    case updateTargetFPS(Double)
    case stopDisplayLink
    case scheduleCoastTimeout(attempt: Attempt, due: Double)
    case cancelCoastTimeout(attempt: Attempt)
  }

  public static func resolveTargetFPS(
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

  public static func step(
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

/// Live cross-platform 120 Hz display-link pacer combining `DisplayLinkStateMachine` with macOS
/// `CADisplayLink` scanout timestamp prediction.
public final class DisplayLinkPacer: Sendable {
  private struct Storage: Sendable {
    var machineState: DisplayLinkStateMachine.State
    var sequence = AttemptSequence()
    var lastDeliveredScanout: Double = -1.0
    var baseHostOffsetSeconds: Double?
    var simulatedMode: Bool
    var isStartedOnHardware: Bool = false
    var coastTask: Task<Void, Never>?
    var activeCoastAttempt: Attempt?
  }

  private let displayLink: (any MacDisplayLinkHandle)?
  private let storage: Mutex<Storage>

  /// Creates a `DisplayLinkPacer`. Pass `useNativeDisplayLink: false` for deterministic tests.
  public init(
    policy: DisplayLinkPacingPolicy = DisplayLinkPacingPolicy(),
    initialEnvironment: DisplayEnvironmentInfo? = nil,
    useNativeDisplayLink: Bool = true,
    onTick: (@Sendable () -> Void)? = nil
  ) {
    let env =
      initialEnvironment
      ?? (useNativeDisplayLink ? Self.queryNativeEnvironment() : DisplayEnvironmentInfo())
    let nativeLink: (any MacDisplayLinkHandle)?
    #if os(macOS)
      nativeLink = useNativeDisplayLink ? MacDisplayLink(onTick: onTick) : nil
    #else
      _ = onTick
      nativeLink = nil
    #endif
    self.displayLink = nativeLink
    self.storage = Mutex(
      Storage(
        machineState: DisplayLinkStateMachine.State(policy: policy, environment: env),
        simulatedMode: nativeLink == nil || !(nativeLink?.isAvailable ?? false)
      )
    )
  }

  deinit {
    stopImmediately()
    displayLink?.invalidate()
  }

  /// Queries the host display refresh rate, power/thermal state, and EDR headroom.
  public static func queryNativeEnvironment(
    for window: NativeSurfaceHandle? = nil
  ) -> DisplayEnvironmentInfo {
    #if os(macOS)
      return MacDisplayLink.queryEnvironment(for: window)
    #else
      _ = window
      return DisplayEnvironmentInfo()
    #endif
  }

  public var state: DisplayLinkStateMachine.State {
    storage.withLock { $0.machineState }
  }

  public var isRunning: Bool {
    storage.withLock { $0.machineState.isRunning }
  }

  public var maximumRefreshHz: Double {
    storage.withLock { $0.machineState.environment.maxRefreshHz }
  }

  public var effectiveRefreshHz: Double {
    storage.withLock { $0.machineState.effectiveFPS }
  }

  public var effectiveFrameIntervalSeconds: Double {
    1.0 / max(effectiveRefreshHz, 1.0)
  }

  public func setOnTick(_ handler: (@Sendable () -> Void)?) {
    displayLink?.setOnTick(handler)
  }

  /// Updates active animation/render demand and applies start/stop/coast display-link effects.
  public func setDemand(_ demand: DisplayLinkDemand, now: Double) {
    let effects = storage.withLock { current in
      DisplayLinkStateMachine.step(
        state: &current.machineState,
        sequence: &current.sequence,
        event: .demandChanged(demand, now: now)
      )
    }
    applyEffects(effects, now: now)
  }

  /// Refreshes OS display refresh rate, Low Power Mode, thermal state, and window focus state.
  public func updateEnvironment(
    _ environment: DisplayEnvironmentInfo? = nil,
    isFocused: Bool,
    now: Double
  ) {
    let resolvedEnv = environment ?? Self.queryNativeEnvironment()
    let effects = storage.withLock { current in
      DisplayLinkStateMachine.step(
        state: &current.machineState,
        sequence: &current.sequence,
        event: .environmentChanged(resolvedEnv, isFocused: isFocused, now: now)
      )
    }
    applyEffects(effects, now: now)
  }

  /// Advances coasting timer synchronously against `now`, stopping the display link once idle.
  public func pollCoasting(now: Double) {
    let effects = storage.withLock { current in
      DisplayLinkStateMachine.step(
        state: &current.machineState,
        sequence: &current.sequence,
        event: .tick(now: now)
      )
    }
    applyEffects(effects, now: now)
  }

  /// Immediately stops the display link and returns to `.idle` (0 wakeups).
  public func stopImmediately() {
    let effects = storage.withLock { current in
      DisplayLinkStateMachine.step(
        state: &current.machineState,
        sequence: &current.sequence,
        event: .stopImmediately
      )
    }
    applyEffects(effects, now: 0.0)
  }

  private func fireCoastTimeout(attempt: Attempt, due: Double) {
    let effects = storage.withLock { current -> Effects<DisplayLinkStateMachine.Effect> in
      if current.activeCoastAttempt == attempt {
        current.activeCoastAttempt = nil
        current.coastTask = nil
      }
      return DisplayLinkStateMachine.step(
        state: &current.machineState,
        sequence: &current.sequence,
        event: .coastTimeout(attempt: attempt, now: due)
      )
    }
    applyEffects(effects, now: due)
  }

  /// Returns a strictly monotonic predicted next-scanout timestamp (in session seconds relative to
  /// `now`) suitable for sampling `@RenderActor` animations at exact display presentation time.
  public func nextPresentationTimestamp(now rawNow: Double) -> Double {
    let now = rawNow.isFinite ? max(rawNow, 0.0) : 0.0
    let sample = displayLink?.readSnapshot()
    return storage.withLock { current in
      let frameInterval = 1.0 / max(current.machineState.effectiveFPS, 1.0)
      var predicted = now + frameInterval
      if let sample, sample.tickCount > 0,
        sample.targetScanoutSeconds >= sample.firedAtSeconds
      {
        let lead = min(max(sample.targetScanoutSeconds - sample.firedAtSeconds, 0.0), 0.1)
        if lead > 0.0 {
          predicted = now + max(lead, frameInterval * 0.5)
        }
      }
      if current.lastDeliveredScanout >= 0.0 && predicted <= current.lastDeliveredScanout {
        predicted = current.lastDeliveredScanout + max(frameInterval * 0.01, 1e-6)
      }
      current.lastDeliveredScanout = predicted
      return predicted
    }
  }

  private func cancelCoastTaskLocked(matching attempt: Attempt? = nil) -> Task<Void, Never>? {
    storage.withLock { current in
      if let attempt, current.activeCoastAttempt != attempt { return nil }
      let old = current.coastTask
      current.coastTask = nil
      current.activeCoastAttempt = nil
      return old
    }
  }

  private func applyEffects(_ effects: Effects<DisplayLinkStateMachine.Effect>, now: Double) {
    effects.forEachEffect { effect in
      switch effect {
      case .startDisplayLink:
        cancelCoastTaskLocked()?.cancel()
        if let displayLink, displayLink.start() {
          storage.withLock { $0.isStartedOnHardware = true }
        }
      case .stopDisplayLink:
        cancelCoastTaskLocked()?.cancel()
        _ = displayLink?.stop()
        storage.withLock { $0.isStartedOnHardware = false }
      case .scheduleCoastTimeout(let attempt, let due):
        let safeNow = now.isFinite ? now : 0.0
        let delaySec = due.isFinite ? max(due - safeNow, 0.001) : 0.150
        let delayNs = Int64((min(delaySec, 5.0) * 1_000_000_000.0).rounded())
        let task = Task.detached(priority: .utility) { [weak self] in
          try? await Task.sleep(for: .nanoseconds(delayNs))
          guard !Task.isCancelled else { return }
          self?.fireCoastTimeout(attempt: attempt, due: due)
        }
        let previous = storage.withLock { current -> Task<Void, Never>? in
          let old = current.coastTask
          current.coastTask = task
          current.activeCoastAttempt = attempt
          return old
        }
        previous?.cancel()
      case .cancelCoastTimeout(let attempt):
        cancelCoastTaskLocked(matching: attempt)?.cancel()
      case .updateTargetFPS:
        break
      }
    }
  }
}
