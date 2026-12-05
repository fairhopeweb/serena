import Synchronization

/// Opaque 128-bit payload carried across lock-free `Live` slots without leaking `Synchronization`
/// into public module interfaces under `InternalImportsByDefault`.
@frozen
public struct LiveBits: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let low: UInt64
  public let high: UInt64

  @inlinable
  public init(low: UInt64, high: UInt64 = 0) {
    self.low = low
    self.high = high
  }
}

/// Types that can be atomically published into a lock-free 128-bit `Live` slot.
///
/// Mirrors Rune's `LiveValue` contract: NaN is rejected (returns `nil`), infinities clamp to
/// `±Float.greatestFiniteMagnitude`, and `-0.0` normalizes to `+0.0` so equal bit patterns never
/// trigger redundant wakes.
public protocol LiveValue: BitwiseCopyable, Sendable, Equatable {
  func encodeLiveBits() -> LiveBits?
  static func decodeLiveBits(_ bits: LiveBits) -> Self
}

@inlinable
func sanitizeLiveFloat(_ value: Float) -> UInt32? {
  if value.isNaN {
    return nil
  }
  if value == 0.0 {
    return Float(0.0).bitPattern
  }
  let clamped = min(max(value, -Float.greatestFiniteMagnitude), Float.greatestFiniteMagnitude)
  return clamped.bitPattern
}

extension Float: LiveValue {
  @inlinable
  public func encodeLiveBits() -> LiveBits? {
    guard let bits = sanitizeLiveFloat(self) else { return nil }
    return LiveBits(low: UInt64(bits))
  }

  @inlinable
  public static func decodeLiveBits(_ bits: LiveBits) -> Float {
    Float(bitPattern: UInt32(truncatingIfNeeded: bits.low))
  }
}

extension SIMD2: LiveValue where Scalar == Float {
  @inlinable
  public func encodeLiveBits() -> LiveBits? {
    guard let b0 = sanitizeLiveFloat(x), let b1 = sanitizeLiveFloat(y) else { return nil }
    return LiveBits(low: UInt64(b0) | (UInt64(b1) << 32))
  }

  @inlinable
  public static func decodeLiveBits(_ bits: LiveBits) -> SIMD2<Float> {
    let x = Float(bitPattern: UInt32(truncatingIfNeeded: bits.low))
    let y = Float(bitPattern: UInt32(truncatingIfNeeded: bits.low >> 32))
    return SIMD2(x, y)
  }
}

extension SIMD4: LiveValue where Scalar == Float {
  @inlinable
  public func encodeLiveBits() -> LiveBits? {
    guard
      let b0 = sanitizeLiveFloat(x),
      let b1 = sanitizeLiveFloat(y),
      let b2 = sanitizeLiveFloat(z),
      let b3 = sanitizeLiveFloat(w)
    else {
      return nil
    }
    let low = UInt64(b0) | (UInt64(b1) << 32)
    let high = UInt64(b2) | (UInt64(b3) << 32)
    return LiveBits(low: low, high: high)
  }

  @inlinable
  public static func decodeLiveBits(_ bits: LiveBits) -> SIMD4<Float> {
    let x = Float(bitPattern: UInt32(truncatingIfNeeded: bits.low))
    let y = Float(bitPattern: UInt32(truncatingIfNeeded: bits.low >> 32))
    let z = Float(bitPattern: UInt32(truncatingIfNeeded: bits.high))
    let w = Float(bitPattern: UInt32(truncatingIfNeeded: bits.high >> 32))
    return SIMD4(x, y, z, w)
  }
}

extension Color: LiveValue {
  @inlinable
  public func encodeLiveBits() -> LiveBits? {
    simd.encodeLiveBits()
  }

  @inlinable
  public static func decodeLiveBits(_ bits: LiveBits) -> Color {
    let v = SIMD4<Float>.decodeLiveBits(bits)
    return Color(red: v.x, green: v.y, blue: v.z, alpha: v.w)
  }
}

/// Lock-free, latest-wins 128-bit atomic binding shared between `@AppActor` / background producers
/// and `@RenderActor`.
///
/// Updating a `Live` value never allocates, never locks on 64-bit platforms with double-word CAS
/// (arm64 / x86_64), and never re-runs view code.
public final class Live<Value: LiveValue>: Sendable {
  private let storage: Atomic<WordPair>
  private let generation: Atomic<UInt64>

  public init(_ initialValue: Value) {
    let encoded = initialValue.encodeLiveBits() ?? LiveBits(low: 0, high: 0)
    self.storage = Atomic(WordPair(first: UInt(encoded.low), second: UInt(encoded.high)))
    self.generation = Atomic(1)
  }

  /// Reads the latest coherent value atomically.
  public var value: Value {
    let pair = storage.load(ordering: .acquiring)
    return Value.decodeLiveBits(LiveBits(low: UInt64(pair.first), high: UInt64(pair.second)))
  }

  /// Monotonically increasing write counter for render-side change detection.
  public var version: UInt64 {
    generation.load(ordering: .acquiring)
  }

  /// Atomically publishes a new value. Returns `true` if the encoded bit pattern changed.
  @discardableResult
  public func set(_ newValue: Value) -> Bool {
    guard let bits = newValue.encodeLiveBits() else {
      return false
    }
    let nextPair = WordPair(first: UInt(bits.low), second: UInt(bits.high))
    let previous = storage.exchange(nextPair, ordering: .acquiringAndReleasing)
    if previous.first == nextPair.first && previous.second == nextPair.second {
      return false
    }
    generation.wrappingAdd(1, ordering: .releasing)
    return true
  }
}

/// Thread-safe latest-wins string binding backed by Swift's cross-platform `Synchronization.Mutex`
/// (futex-backed on Linux).
public final class LiveText: Sendable {
  private struct State: Sendable {
    var text: String
    var version: UInt64
  }

  private let state: Mutex<State>

  public init(_ initialValue: String = "") {
    self.state = Mutex(State(text: initialValue, version: 1))
  }

  public var value: String {
    state.withLock { $0.text }
  }

  @discardableResult
  public func set(_ newValue: String) -> Bool {
    state.withLock { current in
      if current.text == newValue {
        return false
      }
      current.text = newValue
      current.version &+= 1
      return true
    }
  }

  /// Returns the latest text only if its version advanced past `seenVersion`.
  public func readIfChanged(since seenVersion: inout UInt64) -> String? {
    state.withLock { current in
      guard current.version != seenVersion else {
        return nil
      }
      seenVersion = current.version
      return current.text
    }
  }
}
