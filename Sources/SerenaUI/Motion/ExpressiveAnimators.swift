private import Observation
internal import SerenaCore
internal import SerenaLayout
public import SerenaMotion
internal import SerenaRuntime

// MARK: - Angle KeyframeAnimatable Conformance

extension Angle: KeyframeAnimatable {
  public static var keyframeLaneCount: Int { 1 }

  public func encodeKeyframeLanes() -> [Double] {
    [radians.isFinite ? radians : 0.0]
  }

  public static func decodeKeyframeLanes(_ lanes: [Double]) -> Angle {
    Angle(radians: lanes.first ?? 0.0)
  }
}

// MARK: - .loopEffect(...) Render-Thread Looping Modifier

/// View modifier attaching one or more render-thread `LoopSpec`s evaluated on `@RenderActor`.
internal struct LoopEffectView<Content: View>: PrimitiveView, ViewLowerable {
  let content: Content
  let spec: LoopSpec

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var patch = overlayPatch ?? StylePatch()
    patch.loopSpecs.append(spec)
    patch.assigned.insert(.loopSpecs)
    return session.lowerView(content, path: path, overlayPatch: patch)
  }
}

extension View {
  /// Attaches a render-thread repeating `LoopSpec` evaluated at native refresh rate (or stepped
  /// `fps`) on `@RenderActor` with zero `@AppActor` timers or per-frame commits.
  public func loopEffect(_ spec: LoopSpec) -> some View {
    LoopEffectView(content: self, spec: spec)
  }

  /// Convenience modifier attaching a render-thread repeating visual loop.
  public func loopEffect(
    property: LoopProperty,
    from: Double,
    to: Double,
    duration: Double,
    waveform: LoopWaveform = .sine,
    easing: CubicBezier = .easeInOut,
    autoreverses: Bool = true,
    phaseOffset: Double = 0.0,
    fps: Double = 0.0,
    reducedMotionValue: Double? = nil
  ) -> some View {
    let spec = LoopSpec(
      property: property,
      from: from,
      to: to,
      duration: duration,
      waveform: waveform,
      easing: easing,
      autoreverses: autoreverses,
      phaseOffset: phaseOffset,
      fps: fps,
      reducedMotionValue: reducedMotionValue
    )
    return LoopEffectView(content: self, spec: spec)
  }
}

// MARK: - PhaseAnimator

@AppActor
@Observable
private final class PhaseAnimatorState<Phase: Equatable & Sendable> {
  var currentIndex: Int = 0
  @ObservationIgnored var initialized: Bool = false
  @ObservationIgnored var isCycling: Bool = false
  @ObservationIgnored var isFinalReturn: Bool = false
  @ObservationIgnored var lastTrigger: AnySendableHashable? = nil
  @ObservationIgnored var generation: UInt64 = 0
  @ObservationIgnored var pendingAnimationForCurrentIndex: Bool = false
}

/// SwiftUI-aligned multi-phase animator advancing phases via `@RenderActor` completion callbacks
/// with zero `Task.sleep` timers.
public struct PhaseAnimator<Phase: Equatable & Sendable, Content: View>:
  PrimitiveView, ViewLowerable
{
  internal let phases: [Phase]
  internal let content: @AppActor (Phase) -> Content
  internal let animation: @Sendable (Phase) -> Animation?
  private let triggerKey: AnySendableHashable?
  private let isContinuous: Bool

  /// Triggered `PhaseAnimator` that cycles through `phases` once whenever `trigger` changes,
  /// returning smoothly to `phases[0]`.
  public init<Trigger: Hashable & Sendable>(
    _ phases: [Phase],
    trigger: Trigger,
    @ViewBuilder content: @escaping @AppActor (Phase) -> Content,
    animation: @escaping @Sendable (Phase) -> Animation? = { _ in .default }
  ) {
    self.phases = phases
    self.content = content
    self.animation = animation
    self.triggerKey = AnySendableHashable(trigger)
    self.isContinuous = false
  }

  /// Continuous `PhaseAnimator` cycling through `phases` repeatedly on `@RenderActor` completions.
  public init(
    _ phases: [Phase],
    @ViewBuilder content: @escaping @AppActor (Phase) -> Content,
    animation: @escaping @Sendable (Phase) -> Animation? = { _ in .default }
  ) {
    self.phases = phases
    self.content = content
    self.animation = animation
    self.triggerKey = nil
    self.isContinuous = true
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    guard !phases.isEmpty else { return [] }
    let statePath = path.child(tag: 0x62, value: 0)
    let state = retainState(at: statePath, in: &session)
    let reduced = session.environment.reducedMotion

    if session.isCommit {
      reconcilePhaseStart(state: state, reducedMotion: reduced)
    }

    let safeIndex = min(max(state.currentIndex, 0), phases.count - 1)
    let activePhase = phases[safeIndex]
    var nodes = session.lowerView(
      content(activePhase), path: path.child(0), overlayPatch: overlayPatch
    )

    if session.isCommit, phases.count > 1,
      state.pendingAnimationForCurrentIndex || session.effects.phases[statePath] != nil
    {
      state.pendingAnimationForCurrentIndex = false
      let token = session.effects.phases[statePath]?.token ?? AnimationCompletionCounter.allocate()
      let resolvedAnim = animation(activePhase)
      let spec: MotionAnimationSpec =
        resolvedAnim?.resolvedMotionSpec(
          reducedMotion: reduced,
          completionToken: token,
          completionCriteria: .logicallyComplete
        ) ?? MotionAnimationSpec(curve: .instant, completionToken: token)

      for idx in nodes.indices {
        ValueAnimationView<EmptyView, Int>.stampMotionSpec(
          spec, overrideExisting: resolvedAnim == nil, onto: &nodes[idx]
        )
      }
      registerPhaseCompletion(token: token, state: state, path: statePath, in: &session)
    }
    return nodes
  }

  @AppActor
  private func retainState(
    at statePath: StructuralPath,
    in session: inout LoweringSession
  ) -> PhaseAnimatorState<Phase> {
    if !session.isCommit {
      return session.cache.viewStateStore.existingEntry(
        as: PhaseAnimatorState<Phase>.self, at: statePath, slot: 0
      ) ?? PhaseAnimatorState<Phase>()
    }
    session.visitedStatePaths.insert(statePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: PhaseAnimatorState<Phase>.self, at: statePath, slot: 0
    ) {
      return existing
    }
    let created = PhaseAnimatorState<Phase>()
    session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }

  @AppActor
  private func reconcilePhaseStart(
    state: PhaseAnimatorState<Phase>,
    reducedMotion: Bool
  ) {
    if !state.initialized {
      state.initialized = true
      state.lastTrigger = triggerKey
      state.currentIndex = 0
    }
    if isContinuous {
      let shouldCycle = !reducedMotion && phases.count > 1
      if shouldCycle != state.isCycling {
        state.generation &+= 1
        state.currentIndex = 0
        state.isCycling = shouldCycle
        state.pendingAnimationForCurrentIndex = shouldCycle
      }
      return
    }
    if let trigger = triggerKey, state.lastTrigger != trigger {
      state.lastTrigger = trigger
      state.generation &+= 1
      if phases.count > 1 {
        state.isCycling = true
        state.isFinalReturn = false
        state.currentIndex = 1
        state.pendingAnimationForCurrentIndex = true
      }
    }
  }

  @AppActor
  private func registerPhaseCompletion(
    token: UInt64,
    state: PhaseAnimatorState<Phase>,
    path: StructuralPath,
    in session: inout LoweringSession
  ) {
    let expectedGen = state.generation
    let phaseCount = phases.count
    let continuous = isContinuous
    let callback: @AppActor () -> Void = { [weak state] in
      guard let state, state.generation == expectedGen, state.isCycling else { return }
      if !continuous && state.isFinalReturn {
        state.isCycling = false
        state.isFinalReturn = false
        return
      }
      let next = (state.currentIndex + 1) % phaseCount
      if !continuous && next == 0 {
        state.isFinalReturn = true
      }
      state.pendingAnimationForCurrentIndex = true
      state.currentIndex = next
    }
    session.effects.recordPhase(token: token, callback: callback, at: path)
  }
}

// MARK: - KeyframeAnimator

@AppActor
internal protocol KeyframeDriverHandle: AnyObject {
  var isActive: Bool { get }
  var ownerSubtreeSlot: Int? { get }
  func advance(to time: Double) -> Bool
}

@AppActor
private final class KeyframeAnimatorState<Value: Sendable>: KeyframeDriverHandle {
  var initialized: Bool = false
  var isRunning: Bool = false
  var hasCompletedOnce: Bool = false
  var startTime: Double = 0.0
  var lastSampleTime: Double = -.infinity
  var lastTrigger: AnySendableHashable? = nil
  var duration: Double = 0.0
  var repeating: Bool = false
  var ownerSubtreeSlot: Int? = nil

  var isActive: Bool { isRunning && duration > 0.0 }

  func advance(to time: Double) -> Bool {
    guard isRunning, duration > 0.0, time.isFinite else { return false }
    return time != lastSampleTime
  }
}

/// SwiftUI-aligned multi-track keyframe animator evaluated deterministically against the host's
/// virtual clock and render frames.
public struct KeyframeAnimator<Value: Sendable, Content: View>: PrimitiveView, ViewLowerable {
  public typealias TrackBuilder = @Sendable (Value) -> AnyKeyframeTrack<Value>
  internal let initialValue: Value
  internal let repeating: Bool
  internal let content: @AppActor (Value) -> Content
  private let buildTracks: [TrackBuilder]
  private let triggerKey: AnySendableHashable?

  /// Continuous or one-shot `KeyframeAnimator`.
  public init(
    initialValue: Value,
    repeating: Bool = false,
    @ViewBuilder content: @escaping @AppActor (Value) -> Content,
    @KeyframeTracksBuilder<Value> keyframes: (Value) -> [TrackBuilder]
  ) {
    self.initialValue = initialValue
    self.repeating = repeating
    self.content = content
    self.buildTracks = keyframes(initialValue)
    self.triggerKey = nil
  }

  /// Triggered `KeyframeAnimator` that replays its keyframe timeline whenever `trigger` changes.
  public init<Trigger: Hashable & Sendable>(
    initialValue: Value,
    trigger: Trigger,
    @ViewBuilder content: @escaping @AppActor (Value) -> Content,
    @KeyframeTracksBuilder<Value> keyframes: (Value) -> [TrackBuilder]
  ) {
    self.initialValue = initialValue
    self.repeating = false
    self.content = content
    self.buildTracks = keyframes(initialValue)
    self.triggerKey = AnySendableHashable(trigger)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let statePath = path.child(tag: 0x63, value: 0)
    let state = retainState(at: statePath, in: &session)
    let tracks = buildTracks.map { $0(initialValue) }
    let timeline = KeyframeTimeline(initialValue: initialValue, tracks: tracks)
    let now = session.currentTime
    let reduced = session.environment.reducedMotion

    if session.isCommit {
      reconcileState(state: state, duration: timeline.duration, now: now, reducedMotion: reduced)
    }

    let sampledValue: Value
    if state.isRunning && timeline.duration > 0.0 && !reduced {
      let rawElapsed =
        (now.isFinite && state.startTime.isFinite) ? max(0.0, now - state.startTime) : 0.0
      let elapsed: Double
      var finishedThisCommit = false
      if repeating {
        let mod =
          rawElapsed.isFinite ? rawElapsed.truncatingRemainder(dividingBy: timeline.duration) : 0.0
        elapsed = (mod.isFinite && mod >= 0.0) ? mod : 0.0
      } else {
        elapsed = rawElapsed.isFinite ? min(rawElapsed, timeline.duration) : timeline.duration
        if !rawElapsed.isFinite || rawElapsed >= timeline.duration {
          finishedThisCommit = true
        }
      }
      if session.isCommit {
        state.ownerSubtreeSlot = session.activeSubtreeSlotStack.last
        state.lastSampleTime = now
        if finishedThisCommit {
          state.isRunning = false
          state.hasCompletedOnce = true
        } else {
          session.collectedActiveKeyframes.append(state)
        }
      }
      sampledValue = timeline.value(time: elapsed)
    } else if state.hasCompletedOnce && timeline.duration > 0.0 {
      sampledValue = timeline.value(time: timeline.duration)
    } else {
      sampledValue = initialValue
    }

    return session.lowerView(content(sampledValue), path: path.child(0), overlayPatch: overlayPatch)
  }

  @AppActor
  private func retainState(
    at statePath: StructuralPath,
    in session: inout LoweringSession
  ) -> KeyframeAnimatorState<Value> {
    if !session.isCommit {
      return session.cache.viewStateStore.existingEntry(
        as: KeyframeAnimatorState<Value>.self, at: statePath, slot: 0
      ) ?? KeyframeAnimatorState<Value>()
    }
    session.visitedStatePaths.insert(statePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: KeyframeAnimatorState<Value>.self, at: statePath, slot: 0
    ) {
      return existing
    }
    let created = KeyframeAnimatorState<Value>()
    session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }

  @AppActor
  private func reconcileState(
    state: KeyframeAnimatorState<Value>,
    duration: Double,
    now: Double,
    reducedMotion: Bool
  ) {
    state.duration = duration
    state.repeating = repeating
    if repeating {
      let shouldRun = !reducedMotion && duration > 0.0
      if shouldRun && !state.isRunning { state.startTime = now }
      state.isRunning = shouldRun
      state.hasCompletedOnce = false
      return
    }
    if reducedMotion && state.isRunning {
      state.isRunning = false
      state.hasCompletedOnce = true
    }
    if !state.initialized {
      state.initialized = true
      state.lastTrigger = triggerKey
      if triggerKey == nil && duration > 0.0 {
        if reducedMotion {
          state.isRunning = false
          state.hasCompletedOnce = true
        } else {
          state.startTime = now
          state.isRunning = true
        }
      }
      return
    }
    if let trigger = triggerKey, state.lastTrigger != trigger {
      state.lastTrigger = trigger
      if duration > 0.0 && !reducedMotion {
        state.startTime = now
        state.isRunning = true
        state.hasCompletedOnce = false
      } else {
        state.isRunning = false
        state.hasCompletedOnce = duration > 0.0
      }
    }
  }
}
