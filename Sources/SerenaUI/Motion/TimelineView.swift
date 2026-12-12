internal import SerenaRuntime

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

// MARK: - Timeline Context & Schedule Protocol

/// Cadence hint describing how frequently a `TimelineView` schedule is expected to fire.
@frozen
public enum TimelineViewCadence:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, Comparable
{
  case live = 0
  case seconds = 1
  case minutes = 2

  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

/// Operating mode passed to `TimelineSchedule.entries(from:mode:)`.
@frozen
public enum TimelineScheduleMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case normal = 0
  case lowFrequency = 1
}

/// Evaluation context passed into a `TimelineView`'s content builder on each scheduled tick.
public struct TimelineViewDefaultContext: Sendable, Equatable {
  public typealias Cadence = TimelineViewCadence

  public let date: Date
  public let cadence: TimelineViewCadence

  public init(date: Date, cadence: TimelineViewCadence = .live) {
    self.date = date
    self.cadence = cadence
  }
}

/// Schedule generating an ordered sequence of `Date` timestamps for `TimelineView`.
public protocol TimelineSchedule: Sendable {
  associatedtype Entries: Sequence where Entries.Element == Date

  typealias Mode = TimelineScheduleMode

  func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries
}

internal protocol TimelineScheduleMetadataProviding {
  func timelineCadence(mode: TimelineScheduleMode) -> TimelineViewCadence
  func timelineTaskKey(reducedMotion: Bool) -> AnyEquatableTaskID
  var isTimelinePaused: Bool { get }
}

// MARK: - Periodic Date Sequence

/// Infinite periodic sequence of `Date` values stepping by a positive finite `interval`.
public struct PeriodicDateSequence: Sequence, Sendable {
  public struct Iterator: IteratorProtocol, Sendable {
    private var nextDate: Date?
    private let interval: Double

    internal init(first: Date?, interval: Double) {
      if let first, first.timeIntervalSinceReferenceDate.isFinite {
        self.nextDate = first
      } else {
        self.nextDate = nil
      }
      self.interval = (interval.isFinite && interval > 0) ? Swift.max(interval, 0.001) : 1.0
    }

    public mutating func next() -> Date? {
      guard let current = nextDate else { return nil }
      guard current.timeIntervalSinceReferenceDate.isFinite else {
        nextDate = nil
        return nil
      }
      let stepped = current.addingTimeInterval(interval)
      if stepped.timeIntervalSinceReferenceDate.isFinite && stepped > current {
        nextDate = stepped
      } else {
        nextDate = nil
      }
      return current
    }
  }

  private let first: Date?
  private let interval: Double

  internal init(first: Date?, interval: Double) {
    self.first = first
    self.interval = interval
  }

  public func makeIterator() -> Iterator {
    Iterator(first: first, interval: interval)
  }
}

// MARK: - Built-In Schedules

/// Display-cadence schedule firing continuously unless `paused`, automatically clamping to a
/// low-frequency cadence when `@Environment(\.reducedMotion)` is enabled.
public struct AnimationTimelineSchedule:
  TimelineSchedule, Equatable, TimelineScheduleMetadataProviding
{
  public let minimumInterval: Double?
  public let paused: Bool

  public init(minimumInterval: Double? = nil, paused: Bool = false) {
    if let minimumInterval, minimumInterval.isFinite, minimumInterval > 0 {
      self.minimumInterval = minimumInterval
    } else {
      self.minimumInterval = nil
    }
    self.paused = paused
  }

  public func entries(from startDate: Date, mode: TimelineScheduleMode) -> PeriodicDateSequence {
    entries(
      from: startDate, mode: mode, displayRefreshHz: EnvironmentValues.current.displayRefreshHz)
  }

  /// Produces periodic animation timestamps honoring the active display refresh rate (e.g. 120 Hz).
  public func entries(
    from startDate: Date,
    mode: TimelineScheduleMode,
    displayRefreshHz: Double
  ) -> PeriodicDateSequence {
    guard !paused else { return PeriodicDateSequence(first: nil, interval: 1.0) }
    return PeriodicDateSequence(
      first: startDate, interval: effectiveInterval(for: mode, displayRefreshHz: displayRefreshHz)
    )
  }

  internal func effectiveInterval(
    for mode: TimelineScheduleMode,
    displayRefreshHz: Double = 60.0
  ) -> Double {
    let safeHz =
      (displayRefreshHz.isFinite && displayRefreshHz >= 1.0 && displayRefreshHz <= 480.0)
      ? displayRefreshHz : 60.0
    let base = minimumInterval ?? (1.0 / safeHz)
    return mode == .lowFrequency ? max(base, 1.0) : max(base, 0.001)
  }

  internal var isTimelinePaused: Bool { paused }

  internal func timelineCadence(mode: TimelineScheduleMode) -> TimelineViewCadence {
    let step = effectiveInterval(
      for: mode, displayRefreshHz: EnvironmentValues.current.displayRefreshHz)
    if step >= 60.0 { return .minutes }
    return step >= 1.0 ? .seconds : .live
  }

  internal func timelineTaskKey(reducedMotion: Bool) -> AnyEquatableTaskID {
    AnyEquatableTaskID(
      AnimationScheduleKey(
        minimumInterval: minimumInterval, paused: paused,
        reducedMotion: reducedMotion, displayRefreshHz: EnvironmentValues.current.displayRefreshHz
      )
    )
  }
}

private struct AnimationScheduleKey: Equatable, Sendable {
  let minimumInterval: Double?
  let paused: Bool
  let reducedMotion: Bool
  let displayRefreshHz: Double
}

extension TimelineSchedule where Self == AnimationTimelineSchedule {
  /// Continuous animation timeline schedule running at display cadence (clamped under reduced
  /// motion).
  public static var animation: AnimationTimelineSchedule {
    AnimationTimelineSchedule()
  }

  /// Continuous animation timeline schedule with optional minimum interval and pause control.
  public static func animation(
    minimumInterval: Double? = nil,
    paused: Bool = false
  ) -> AnimationTimelineSchedule {
    AnimationTimelineSchedule(minimumInterval: minimumInterval, paused: paused)
  }
}

/// Fixed-interval periodic timeline schedule anchored to `startDate`.
public struct PeriodicTimelineSchedule:
  TimelineSchedule, Equatable, TimelineScheduleMetadataProviding
{
  public let startDate: Date
  public let interval: Double

  public init(from startDate: Date, by interval: Double) {
    self.startDate = startDate
    self.interval = (interval.isFinite && interval > 0) ? max(interval, 0.001) : 1.0
  }

  public func entries(
    from queryDate: Date,
    mode: TimelineScheduleMode
  ) -> PeriodicDateSequence {
    _ = mode
    guard queryDate.timeIntervalSinceReferenceDate.isFinite else {
      return PeriodicDateSequence(first: nil, interval: interval)
    }
    let first: Date
    if !startDate.timeIntervalSinceReferenceDate.isFinite {
      first = queryDate
    } else if queryDate <= startDate {
      first = startDate
    } else {
      let elapsed = queryDate.timeIntervalSince(startDate)
      let steps = (elapsed / interval).rounded(.down)
      let offset = steps * interval
      if elapsed.isFinite && steps.isFinite && offset.isFinite {
        let candidate = startDate.addingTimeInterval(offset)
        first = candidate.timeIntervalSinceReferenceDate.isFinite ? candidate : queryDate
      } else {
        first = queryDate
      }
    }
    return PeriodicDateSequence(first: first, interval: interval)
  }

  internal var isTimelinePaused: Bool { false }

  internal func timelineCadence(mode: TimelineScheduleMode) -> TimelineViewCadence {
    _ = mode
    if interval >= 60.0 { return .minutes }
    if interval >= 1.0 { return .seconds }
    return .live
  }

  internal func timelineTaskKey(reducedMotion: Bool) -> AnyEquatableTaskID {
    AnyEquatableTaskID(
      PeriodicScheduleKey(
        startTime: startDate.timeIntervalSinceReferenceDate,
        interval: interval,
        reducedMotion: reducedMotion
      )
    )
  }
}

private struct PeriodicScheduleKey: Equatable, Sendable {
  let startTime: Double
  let interval: Double
  let reducedMotion: Bool
}

extension TimelineSchedule where Self == PeriodicTimelineSchedule {
  /// Periodic schedule firing every `interval` seconds relative to `startDate`.
  public static func periodic(
    from startDate: Date,
    by interval: Double
  ) -> PeriodicTimelineSchedule {
    PeriodicTimelineSchedule(from: startDate, by: interval)
  }
}

/// Schedule firing at the start of every calendar minute using pure-Swift epoch arithmetic.
public struct EveryMinuteTimelineSchedule:
  TimelineSchedule, Equatable, TimelineScheduleMetadataProviding
{
  public init() {}

  public func entries(
    from startDate: Date,
    mode: TimelineScheduleMode
  ) -> PeriodicDateSequence {
    _ = mode
    let secs = startDate.timeIntervalSinceReferenceDate
    guard secs.isFinite else {
      return PeriodicDateSequence(first: nil, interval: 60.0)
    }
    let minuteStart = (secs / 60.0).rounded(.down) * 60.0
    return PeriodicDateSequence(
      first: Date(timeIntervalSinceReferenceDate: minuteStart),
      interval: 60.0
    )
  }

  internal var isTimelinePaused: Bool { false }

  internal func timelineCadence(mode: TimelineScheduleMode) -> TimelineViewCadence {
    _ = mode
    return .minutes
  }

  internal func timelineTaskKey(reducedMotion: Bool) -> AnyEquatableTaskID {
    AnyEquatableTaskID(EveryMinuteScheduleKey(reducedMotion: reducedMotion))
  }
}

private struct EveryMinuteScheduleKey: Equatable, Sendable {
  let reducedMotion: Bool
}

extension TimelineSchedule where Self == EveryMinuteTimelineSchedule {
  /// Schedule firing once per minute on exact minute boundaries.
  public static var everyMinute: EveryMinuteTimelineSchedule {
    EveryMinuteTimelineSchedule()
  }
}

/// Finite timeline schedule firing at an explicit collection of `Date` timestamps.
public struct ExplicitTimelineSchedule<
  Entries: Sequence
>: TimelineSchedule, TimelineScheduleMetadataProviding
where Entries.Element == Date, Entries: Sendable {
  private let dates: [Date]

  public init(_ dates: Entries) {
    self.dates =
      dates
      .filter { $0.timeIntervalSinceReferenceDate.isFinite }
      .sorted()
  }

  public func entries(
    from startDate: Date,
    mode: TimelineScheduleMode
  ) -> [Date] {
    _ = mode
    guard startDate.timeIntervalSinceReferenceDate.isFinite else { return [] }
    return dates.filter { $0 >= startDate }
  }

  internal var isTimelinePaused: Bool { dates.isEmpty }

  internal func timelineCadence(mode: TimelineScheduleMode) -> TimelineViewCadence {
    _ = mode
    return .seconds
  }

  internal func timelineTaskKey(reducedMotion: Bool) -> AnyEquatableTaskID {
    AnyEquatableTaskID(
      ExplicitScheduleKey(
        timestamps: dates.map(\.timeIntervalSinceReferenceDate),
        reducedMotion: reducedMotion
      )
    )
  }
}

private struct ExplicitScheduleKey: Equatable, Sendable {
  let timestamps: [Double]
  let reducedMotion: Bool
}

extension TimelineSchedule {
  /// Finite schedule firing at each timestamp in `dates` that is at or after the start date.
  public static func explicit<S: Sequence & Sendable>(
    _ dates: S
  ) -> ExplicitTimelineSchedule<S>
  where Self == ExplicitTimelineSchedule<S>, S.Element == Date {
    ExplicitTimelineSchedule(dates)
  }
}

// MARK: - TimelineView

private struct EquatableScheduleKey<S: TimelineSchedule>: Equatable, Sendable {
  let schedule: S
  let reducedMotion: Bool

  static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.reducedMotion == rhs.reducedMotion else { return false }
    guard let lhsEq = lhs.schedule as? any Equatable else { return true }
    return openEqual(lhsEq, rhs.schedule)
  }

  private static func openEqual<E: Equatable>(_ lhs: E, _ rhs: Any) -> Bool {
    (rhs as? E) == lhs
  }
}

private struct FallbackScheduleKey: Equatable, Sendable {
  let typeID: ObjectIdentifier
  let reducedMotion: Bool
}

private struct TimelineDriverState: Equatable, Sendable {
  let mountDate: Date
  var currentDate: Date

  init(now: Date = TimelineClock.now) {
    self.mountDate = now
    self.currentDate = now
  }
}

/// Declarative view that re-evaluates its content according to a `TimelineSchedule` driven by a
/// structured, cancellable `.task(id:)` timer loop.
public struct TimelineView<Schedule: TimelineSchedule, Content: View>: View, DirectStateBindable {
  public let schedule: Schedule
  internal let contentBuilder: @AppActor (TimelineViewDefaultContext) -> Content
  @State private var driverState = TimelineDriverState()
  @Environment(\.reducedMotion) private var reducedMotion
  @Environment(\.displayRefreshHz) private var displayRefreshHz

  @AppActor
  internal func bindDirectState(in binder: inout DirectStateBinder) {
    binder.bind(_driverState)
  }

  public init(
    _ schedule: Schedule,
    @ViewBuilder content: @escaping @AppActor (TimelineViewDefaultContext) -> Content
  ) {
    self.schedule = schedule
    self.contentBuilder = content
  }

  @AppActor
  public var body: some View {
    let mode: TimelineScheduleMode = reducedMotion ? .lowFrequency : .normal
    let cadence = resolveCadence(mode: mode)
    let taskKey = resolveTaskKey(reducedMotion: reducedMotion)
    let current = driverState.currentDate
    let mountDate = driverState.mountDate
    let capturedSchedule = schedule
    let capturedHz = displayRefreshHz
    let stateBinding = $driverState

    Box {
      contentBuilder(TimelineViewDefaultContext(date: current, cadence: cadence))
    }
    .task(id: taskKey) {
      await Self.runScheduleLoop(
        schedule: capturedSchedule,
        startDate: mountDate,
        mode: mode,
        displayRefreshHz: capturedHz,
        state: stateBinding
      )
    }
  }

  private func resolveCadence(mode: TimelineScheduleMode) -> TimelineViewCadence {
    if let meta = schedule as? any TimelineScheduleMetadataProviding {
      return meta.timelineCadence(mode: mode)
    }
    return mode == .lowFrequency ? .seconds : .live
  }

  private func resolveTaskKey(reducedMotion: Bool) -> AnyEquatableTaskID {
    if let meta = schedule as? any TimelineScheduleMetadataProviding {
      return meta.timelineTaskKey(reducedMotion: reducedMotion)
    }
    if schedule is any Equatable {
      return AnyEquatableTaskID(
        EquatableScheduleKey(schedule: schedule, reducedMotion: reducedMotion)
      )
    }
    return AnyEquatableTaskID(
      FallbackScheduleKey(typeID: ObjectIdentifier(Schedule.self), reducedMotion: reducedMotion)
    )
  }

  @AppActor
  private static func runScheduleLoop(
    schedule: Schedule,
    startDate: Date,
    mode: TimelineScheduleMode,
    displayRefreshHz: Double,
    state: Binding<TimelineDriverState>
  ) async {
    if let meta = schedule as? any TimelineScheduleMetadataProviding, meta.isTimelinePaused {
      return
    }
    let effectiveStart = max(startDate, TimelineClock.now)
    var scopedEnv = EnvironmentValues.current
    scopedEnv.displayRefreshHz = displayRefreshHz
    var iterator = EnvironmentValues.$current.withValue(scopedEnv) {
      schedule.entries(from: effectiveStart, mode: mode).makeIterator()
    }
    var lastYieldedEntry: Date?
    var latestPastEntry: Date?
    var nonFutureSteps = 0
    var nonAdvancingSteps = 0

    while !Task.isCancelled {
      guard let entry = iterator.next() else { break }
      let invalidEntry =
        !entry.timeIntervalSinceReferenceDate.isFinite
        || (lastYieldedEntry.map { entry <= $0 } ?? false)
      if invalidEntry {
        nonAdvancingSteps += 1
        if nonAdvancingSteps >= 32 { break }
        if nonAdvancingSteps % 8 == 0 { await Task.yield() }
        continue
      }
      nonAdvancingSteps = 0
      lastYieldedEntry = entry

      var remaining = entry.timeIntervalSince(TimelineClock.now)
      if remaining > 0 {
        flushPendingPast(&latestPastEntry, into: state)
        nonFutureSteps = 0
        while remaining > 0 {
          do {
            try await TimelineClock.sleep(for: .seconds(min(remaining, 3_600.0)))
          } catch {
            return
          }
          guard !Task.isCancelled else { return }
          remaining = entry.timeIntervalSince(TimelineClock.now)
        }
        if entry != state.wrappedValue.currentDate {
          state.wrappedValue.currentDate = entry
        }
      } else {
        if entry > (latestPastEntry ?? state.wrappedValue.currentDate) {
          latestPastEntry = entry
        }
        nonFutureSteps += 1
        if nonFutureSteps >= 512 { break }
        if nonFutureSteps % 32 == 0 {
          flushPendingPast(&latestPastEntry, into: state)
          await Task.yield()
        }
      }
    }
    guard !Task.isCancelled else { return }
    flushPendingPast(&latestPastEntry, into: state)
  }

  @AppActor
  private static func flushPendingPast(
    _ latestPastEntry: inout Date?,
    into state: Binding<TimelineDriverState>
  ) {
    guard let pending = latestPastEntry else { return }
    latestPastEntry = nil
    if pending > state.wrappedValue.currentDate {
      state.wrappedValue.currentDate = pending
    }
  }
}
