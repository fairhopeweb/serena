/// Fencing token identifying a specific timer, async operation, or modal phase.
///
/// Stale callbacks carrying an old `Attempt` are ignored cleanly by pure state-machine transitions.
@frozen
public struct Attempt: BitwiseCopyable, Sendable, Equatable, Hashable, Comparable {
  public let rawValue: UInt64

  @inlinable
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @inlinable
  public static func < (lhs: Attempt, rhs: Attempt) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

/// Monotonic generator for fresh `Attempt` fencing tokens.
@frozen
public struct AttemptSequence: BitwiseCopyable, Sendable, Equatable {
  @usableFromInline
  internal var counter: UInt64

  @inlinable
  public init(startingAt initial: UInt64 = 0) {
    self.counter = initial
  }

  @inlinable
  public var current: Attempt {
    Attempt(rawValue: counter)
  }

  @inlinable
  public mutating func next() -> Attempt {
    counter &+= 1
    return Attempt(rawValue: counter)
  }
}

/// Ordered collection of effects emitted by a pure state-machine transition.
///
/// Stores up to four effects inline so a scroll transition can emit a full batch without
/// allocating a buffer. Appending a fifth effect spills to an array.
@frozen
public enum Effects<Effect: Sendable>: Sendable {
  case none
  case one(Effect)
  case two(Effect, Effect)
  case three(Effect, Effect, Effect)
  case four(Effect, Effect, Effect, Effect)
  case many([Effect])

  @inlinable
  public var isEmpty: Bool { count == 0 }

  @inlinable
  public var count: Int {
    switch self {
    case .none:
      return 0
    case .one:
      return 1
    case .two:
      return 2
    case .three:
      return 3
    case .four:
      return 4
    case .many(let list):
      return list.count
    }
  }

  @inlinable
  public mutating func append(_ effect: Effect) {
    switch self {
    case .none:
      self = .one(effect)
    case .one(let first):
      self = .two(first, effect)
    case .two(let first, let second):
      self = .three(first, second, effect)
    case .three(let first, let second, let third):
      self = .four(first, second, third, effect)
    case .four(let first, let second, let third, let fourth):
      self = .many([first, second, third, fourth, effect])
    case .many(var list):
      self = .none  // Release our reference before mutating the array.
      list.append(effect)
      self = .many(list)
    }
  }

  /// Iterates effects in emission order without allocating an intermediate array.
  @inlinable
  public func forEachEffect<Failure: Error>(
    _ body: (Effect) throws(Failure) -> Void
  ) throws(Failure) {
    switch self {
    case .none:
      break
    case .one(let first):
      try body(first)
    case .two(let first, let second):
      try body(first)
      try body(second)
    case .three(let first, let second, let third):
      try body(first)
      try body(second)
      try body(third)
    case .four(let first, let second, let third, let fourth):
      try body(first)
      try body(second)
      try body(third)
      try body(fourth)
    case .many(let list):
      for item in list {
        try body(item)
      }
    }
  }
}

extension Effects: Equatable where Effect: Equatable {}

/// Pure, deterministic state machine for modal and timed UI behaviors (hover delays, focus,
/// press repeat, scroll modes, IME composition, surface recovery).
public protocol StateMachine: Sendable {
  associatedtype State: Sendable
  associatedtype Event: Sendable
  associatedtype Effect: Sendable

  static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect>
}

/// A synchronous machine whose transitions do not need to issue fencing tokens.
public protocol PureStateMachine: StateMachine {
  // Redeclare the inherited types so Swift can infer them from the synchronous step alone.
  associatedtype State
  associatedtype Event
  associatedtype Effect

  static func step(state: inout State, event: Event) -> Effects<Effect>
}

extension PureStateMachine {
  /// Runs a synchronous transition without advancing the caller's attempt sequence.
  @inlinable
  public static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    step(state: &state, event: event)
  }
}

/// Lightweight, zero-overhead value runner pairing a `StateMachine`'s `State` with its monotonic
/// `AttemptSequence`.
@frozen
public struct StateMachineRunner<Machine: StateMachine>: Sendable {
  public private(set) var state: Machine.State
  public private(set) var attempts: AttemptSequence

  public init(
    initialState: Machine.State,
    startingAttempt: UInt64 = 0
  ) {
    self.state = initialState
    self.attempts = AttemptSequence(startingAt: startingAttempt)
  }

  /// Advances `state` by sending `event` to `Machine.step`, returning any inline `Effects`.
  @discardableResult
  public mutating func send(_ event: Machine.Event) -> Effects<Machine.Effect> {
    Machine.step(state: &state, sequence: &attempts, event: event)
  }

  /// Sends `event` and immediately drains emitted `Effects` in emission order.
  public mutating func send<Failure: Error>(
    _ event: Machine.Event,
    handle: (Machine.Effect) throws(Failure) -> Void
  ) throws(Failure) {
    try send(event).forEachEffect(handle)
  }

  /// Runs a finite chain of synchronous follow-ups in FIFO order without recursive sends.
  /// Return an event from `handle` to enqueue it, or `nil` to finish that effect. Throwing
  /// discards remaining work but preserves transitions already applied.
  @inlinable
  public mutating func drain<Failure: Error>(
    _ event: Machine.Event,
    handle: (Machine.Effect) throws(Failure) -> Machine.Event?
  ) throws(Failure) {
    var pending: Effects<Machine.Event> = .one(event)
    while !pending.isEmpty {
      let batch = pending
      pending = .none
      try batch.forEachEffect { event throws(Failure) in
        try send(event) { effect throws(Failure) in
          if let next = try handle(effect) { pending.append(next) }
        }
      }
    }
  }

  /// Allocates and returns the next monotonic `Attempt` fencing token from `attempts`.
  public mutating func nextAttempt() -> Attempt {
    attempts.next()
  }
}

extension StateMachineRunner: Equatable where Machine.State: Equatable {}
extension StateMachineRunner: BitwiseCopyable where Machine.State: BitwiseCopyable {}
