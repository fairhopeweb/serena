import Synchronization

/// Lock-free 128-bit atomic `SIMD4<Float>` uniform binding for 120 Hz GPU shader parameters
/// with zero steady-state allocations and direct `@RenderActor` wake notifications.
@safe
public final class LiveUniforms: Sendable {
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

  public init(_ initialValue: SIMD4<Float> = .zero, onWake: (@Sendable () -> Void)? = nil) {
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

  /// Atomically reads the latest coherent `SIMD4<Float>` uniform vector.
  public var value: SIMD4<Float> {
    #if _pointerBitWidth(_64)
      let pair = storage.load(ordering: .acquiring)
      return SIMD4<Float>.decodeLiveBits(
        LiveBits(low: UInt64(pair.first), high: UInt64(pair.second))
      )
    #else
      let bits = storage.withLock { $0.bits }
      return SIMD4<Float>.decodeLiveBits(bits)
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

  /// Registers a lightweight wake callback invoked outside internal locks when `set(_:)` changes
  /// the stored bit pattern.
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

  /// Unregisters the wake observer matching `token`.
  public func removeWakeObserver(_ token: LiveWakeToken) {
    wakeState.withLock { current in
      current.observers.removeAll { $0.token == token }
      if current.observers.isEmpty {
        hasWakeObservers.store(false, ordering: .sequentiallyConsistent)
      }
    }
  }

  /// Atomically publishes a new `SIMD4<Float>`. Rejects NaN, clamps infinities, normalizes `-0.0`.
  @discardableResult
  public func set(_ newValue: SIMD4<Float>) -> Bool {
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

  /// Atomically updates a single lane (`0..<4`) while preserving the other lanes via CAS loop.
  @discardableResult
  public func setLane(_ index: Int, to laneValue: Float) -> Bool {
    guard index >= 0 && index < 4, sanitizeLiveFloat(laneValue) != nil else {
      return false
    }
    let changed: Bool
    #if _pointerBitWidth(_64)
      var didChange = false
      while true {
        let currentPair = storage.load(ordering: .acquiring)
        let currentBits = LiveBits(
          low: UInt64(currentPair.first), high: UInt64(currentPair.second)
        )
        var updated = SIMD4<Float>.decodeLiveBits(currentBits)
        updated[index] = laneValue
        guard let nextBits = updated.encodeLiveBits() else { return false }
        let nextPair = WordPair(first: UInt(nextBits.low), second: UInt(nextBits.high))
        if currentPair.first == nextPair.first && currentPair.second == nextPair.second {
          didChange = false
          break
        }
        let (exchanged, _) = storage.compareExchange(
          expected: currentPair,
          desired: nextPair,
          ordering: .sequentiallyConsistent
        )
        if exchanged {
          generation.wrappingAdd(1, ordering: .releasing)
          didChange = true
          break
        }
      }
      changed = didChange
    #else
      changed = storage.withLock { current in
        var updated = SIMD4<Float>.decodeLiveBits(current.bits)
        updated[index] = laneValue
        guard let nextBits = updated.encodeLiveBits(), current.bits != nextBits else {
          return false
        }
        current.bits = nextBits
        current.version &+= 1
        return true
      }
    #endif
    if changed && hasWakeObservers.load(ordering: .sequentiallyConsistent) {
      notifyWakeObservers()
    }
    return changed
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

/// Zero-allocation 16-bar fixed-size audio/telemetry waveform buffer shared between background
/// audio callbacks and `@RenderActor` at 120 Hz with direct wake notifications.
@safe
public final class LiveBars: Sendable {
  public static let capacity = 16

  private struct WakeObserver: Sendable {
    let token: LiveWakeToken
    let handler: @Sendable () -> Void
  }

  private struct WakeState: Sendable {
    var nextToken: UInt64 = 0
    var observers: [WakeObserver] = []
  }

  private struct BarsState: Sendable {
    var bars: InlineArray<16, Float>
    var version: UInt64
  }

  private let state: Mutex<BarsState>
  private let hasWakeObservers = Atomic<Bool>(false)
  private let wakeState = Mutex(WakeState())

  public init(
    _ initialBars: InlineArray<16, Float> = InlineArray(repeating: 0.0),
    onWake: (@Sendable () -> Void)? = nil
  ) {
    var sanitized = InlineArray<16, Float>(repeating: 0.0)
    for idx in 0..<16 {
      sanitized[idx] = Self.clampBar(initialBars[idx])
    }
    self.state = Mutex(BarsState(bars: sanitized, version: 1))
    if let onWake {
      _ = addWakeObserver(onWake)
    }
  }

  public convenience init(levels: [Float], onWake: (@Sendable () -> Void)? = nil) {
    var initial = InlineArray<16, Float>(repeating: 0.0)
    let count = min(levels.count, 16)
    for idx in 0..<count {
      initial[idx] = Self.clampBar(levels[idx])
    }
    self.init(initial, onWake: onWake)
  }

  /// Monotonically increasing write counter for render-side change detection.
  public var version: UInt64 {
    state.withLock { $0.version }
  }

  /// Reads all 16 bar levels as a value-type `InlineArray<16, Float>` with zero heap allocation.
  public func snapshot() -> InlineArray<16, Float> {
    state.withLock { $0.bars }
  }

  /// Reads all 16 bar levels packed into four `SIMD4<Float>` vectors for `GPUEffectPayload`.
  public func snapshotSIMD() -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
    state.withLock { current in
      let b = current.bars
      return (
        SIMD4(b[0], b[1], b[2], b[3]),
        SIMD4(b[4], b[5], b[6], b[7]),
        SIMD4(b[8], b[9], b[10], b[11]),
        SIMD4(b[12], b[13], b[14], b[15])
      )
    }
  }

  /// Reads a single bar level in `[0, 1]` (`0` when `index` is out of bounds).
  public subscript(index: Int) -> Float {
    guard index >= 0 && index < 16 else { return 0.0 }
    return state.withLock { $0.bars[index] }
  }

  /// Registers a lightweight wake callback invoked strictly outside internal locks when bar levels
  /// change.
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

  /// Unregisters the wake observer matching `token`.
  public func removeWakeObserver(_ token: LiveWakeToken) {
    wakeState.withLock { current in
      current.observers.removeAll { $0.token == token }
      if current.observers.isEmpty {
        hasWakeObservers.store(false, ordering: .sequentiallyConsistent)
      }
    }
  }

  /// Atomically replaces all 16 bars from a fixed `InlineArray<16, Float>`.
  @discardableResult
  public func set(_ bars: InlineArray<16, Float>) -> Bool {
    let changed = state.withLock { current -> Bool in
      var didChange = false
      for idx in 0..<16 {
        let clamped = Self.clampBar(bars[idx])
        if current.bars[idx].bitPattern != clamped.bitPattern {
          current.bars[idx] = clamped
          didChange = true
        }
      }
      if didChange {
        current.version &+= 1
      }
      return didChange
    }
    if changed && hasWakeObservers.load(ordering: .sequentiallyConsistent) {
      notifyWakeObservers()
    }
    return changed
  }

  /// Atomically updates bar levels from a contiguous `Span<Float>` with zero heap allocation.
  @discardableResult
  public func set(levels: Span<Float>) -> Bool {
    let count = min(levels.count, 16)
    let changed = state.withLock { current -> Bool in
      var didChange = false
      for idx in 0..<16 {
        let clamped = idx < count ? Self.clampBar(levels[idx]) : 0.0
        if current.bars[idx].bitPattern != clamped.bitPattern {
          current.bars[idx] = clamped
          didChange = true
        }
      }
      if didChange {
        current.version &+= 1
      }
      return didChange
    }
    if changed && hasWakeObservers.load(ordering: .sequentiallyConsistent) {
      notifyWakeObservers()
    }
    return changed
  }

  /// Convenience overload updating bar levels from a `[Float]` slice.
  @discardableResult
  public func set(levels: [Float]) -> Bool {
    set(levels: levels.span)
  }

  /// Atomically updates all 16 bar levels from four `SIMD4<Float>` vectors.
  @discardableResult
  public func setSIMD(
    _ b0: SIMD4<Float>,
    _ b1: SIMD4<Float>,
    _ b2: SIMD4<Float>,
    _ b3: SIMD4<Float>
  ) -> Bool {
    var inlineBars = InlineArray<16, Float>(repeating: 0.0)
    inlineBars[0] = b0.x
    inlineBars[1] = b0.y
    inlineBars[2] = b0.z
    inlineBars[3] = b0.w
    inlineBars[4] = b1.x
    inlineBars[5] = b1.y
    inlineBars[6] = b1.z
    inlineBars[7] = b1.w
    inlineBars[8] = b2.x
    inlineBars[9] = b2.y
    inlineBars[10] = b2.z
    inlineBars[11] = b2.w
    inlineBars[12] = b3.x
    inlineBars[13] = b3.y
    inlineBars[14] = b3.z
    inlineBars[15] = b3.w
    return set(inlineBars)
  }

  /// Atomically updates a single bar in `0..<16` clamped to `[0, 1]`.
  @discardableResult
  public func setBar(_ index: Int, level: Float) -> Bool {
    guard index >= 0 && index < 16 else { return false }
    let clamped = Self.clampBar(level)
    let changed = state.withLock { current -> Bool in
      guard current.bars[index].bitPattern != clamped.bitPattern else {
        return false
      }
      current.bars[index] = clamped
      current.version &+= 1
      return true
    }
    if changed && hasWakeObservers.load(ordering: .sequentiallyConsistent) {
      notifyWakeObservers()
    }
    return changed
  }

  @inline(__always)
  private static func clampBar(_ raw: Float) -> Float {
    guard raw.isFinite else {
      return raw == .infinity ? 1.0 : 0.0
    }
    if raw <= 0.0 {
      return 0.0
    }
    return min(raw, 1.0)
  }

  private func notifyWakeObservers() {
    let snapshot = wakeState.withLock { $0.observers }
    for observer in snapshot {
      observer.handler()
    }
  }
}
