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
/// Keeps the common 0-, 1-, and 2-effect transitions completely inline with zero heap allocation,
/// spilling to heap storage only for 3+ effects (matching Rune's `rune::machine::Effects`).
public enum Effects<Effect: Sendable>: Sendable {
  case none
  case one(Effect)
  case two(Effect, Effect)
  case many([Effect])

  @inlinable
  public var isEmpty: Bool {
    switch self {
    case .none:
      return true
    case .many(let list):
      return list.isEmpty
    case .one, .two:
      return false
    }
  }

  @inlinable
  public var count: Int {
    switch self {
    case .none:
      return 0
    case .one:
      return 1
    case .two:
      return 2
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
      self = .many([first, second, effect])
    case .many(var list):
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
