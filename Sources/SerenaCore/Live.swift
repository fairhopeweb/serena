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

/// Token identifying a wake observer registered on a `Live<Value>` binding.
@frozen
public struct LiveWakeToken: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt64

  @inlinable
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }
}

/// Types that can be atomically published into a 128-bit `Live` slot.
///
/// NaN is rejected (returns `nil`), infinities clamp to `±Float.greatestFiniteMagnitude`, and
/// `-0.0` normalizes to `+0.0` so equal bit patterns never trigger redundant wakes.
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

/// Latest-wins 128-bit atomic binding shared between `@AppActor` / background producers and
/// `@RenderActor`.
///
/// On 64-bit platforms (`arm64` / `x86_64`), storage uses lock-free `Atomic<WordPair>` with zero
/// heap allocation and zero locking when no wake observers are installed. On 32-bit platforms
/// (`wasm32` / `armv7`), storage falls back cleanly to a `Mutex`-guarded `LiveBits` payload so
/// high 32-bit lanes never truncate or trap.
public final class Live<Value: LiveValue>: Sendable {
  private struct WakeObserver: Sendable {
    let token: LiveWakeToken
    let handler: @Sendable () -> Void
  }

  private struct WakeState: Sendable {
    var nextToken: UInt64 = 0
    var observers: [WakeObserver] = []
  }

  #if _pointerBitWidth(_64)
    private let storage: Atomic<WordPair>
    private let generation: Atomic<UInt64>
  #else
    private struct FallbackState: Sendable {
      var bits: LiveBits
      var version: UInt64
    }
    private let storage: Mutex<FallbackState>
  #endif

  private let hasWakeObservers = Atomic<Bool>(false)
  private let wakeState = Mutex(WakeState())

  public init(_ initialValue: Value, onWake: (@Sendable () -> Void)? = nil) {
    let encoded = initialValue.encodeLiveBits() ?? LiveBits(low: 0, high: 0)
    #if _pointerBitWidth(_64)
      self.storage = Atomic(WordPair(first: UInt(encoded.low), second: UInt(encoded.high)))
      self.generation = Atomic(1)
    #else
      self.storage = Mutex(FallbackState(bits: encoded, version: 1))
    #endif
    if let onWake {
      _ = addWakeObserver(onWake)
    }
  }

  /// Reads the latest coherent value atomically.
  public var value: Value {
    #if _pointerBitWidth(_64)
      let pair = storage.load(ordering: .acquiring)
      return Value.decodeLiveBits(LiveBits(low: UInt64(pair.first), high: UInt64(pair.second)))
    #else
      let bits = storage.withLock { $0.bits }
      return Value.decodeLiveBits(bits)
    #endif
  }

  /// Monotonically increasing write counter for render-side change detection.
  public var version: UInt64 {
    #if _pointerBitWidth(_64)
      return generation.load(ordering: .acquiring)
    #else
      return storage.withLock { $0.version }
    #endif
  }

  /// Registers a lightweight wake callback invoked strictly outside internal locks whenever
  /// `set(_:)` publishes a changed bit pattern.
  @discardableResult
  public func addWakeObserver(_ handler: @escaping @Sendable () -> Void) -> LiveWakeToken {
    wakeState.withLock { current in
      current.nextToken &+= 1
      let token = LiveWakeToken(rawValue: current.nextToken)
      current.observers.append(WakeObserver(token: token, handler: handler))
      hasWakeObservers.store(true, ordering: .sequentiallyConsistent)
      return token
    }
  }

  /// Unregisters the wake observer matching `token`. When no observers remain, subsequent writes
  /// return to the zero-lock fast path.
  public func removeWakeObserver(_ token: LiveWakeToken) {
    wakeState.withLock { current in
      current.observers.removeAll { $0.token == token }
      if current.observers.isEmpty {
        hasWakeObservers.store(false, ordering: .sequentiallyConsistent)
      }
    }
  }

  /// Atomically publishes a new value. Returns `true` if the encoded bit pattern changed.
  @discardableResult
  public func set(_ newValue: Value) -> Bool {
    guard let bits = newValue.encodeLiveBits() else {
      return false
    }
    guard storeBits(bits) else {
      return false
    }
    if hasWakeObservers.load(ordering: .sequentiallyConsistent) {
      notifyWakeObservers()
    }
    return true
  }

  private func storeBits(_ bits: LiveBits) -> Bool {
    #if _pointerBitWidth(_64)
      let nextPair = WordPair(first: UInt(bits.low), second: UInt(bits.high))
      let previous = storage.exchange(nextPair, ordering: .sequentiallyConsistent)
      if previous.first == nextPair.first && previous.second == nextPair.second {
        return false
      }
      generation.wrappingAdd(1, ordering: .releasing)
      return true
    #else
      return storage.withLock { current in
        if current.bits == bits {
          return false
        }
        current.bits = bits
        current.version &+= 1
        return true
      }
    #endif
  }

  private func notifyWakeObservers() {
    let snapshot = wakeState.withLock { $0.observers }
    for observer in snapshot {
      observer.handler()
    }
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
