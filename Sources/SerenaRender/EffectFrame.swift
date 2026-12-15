package import SerenaCore
private import Synchronization

/// A live, coherent block of up to 64 float4 vectors. One block may drive multiple views.
/// Writes preserve all 32 bits of each lane, including packed integers. Publish a complete
/// block in one call to wake mounted renderers without a scene commit.
public final class EffectUniforms: Sendable {
  public static let capacity = 64

  private struct Block: Sendable {
    var count = 0
    var values = InlineArray<64, SIMD4<Float>>(repeating: .zero)
  }

  private let block = Mutex(Block())
  package let wake = LiveWakeObservers(nil)

  public init() {}

  /// Fails if the initial block would exceed 1,024 bytes.
  public convenience init?(_ values: Span<SIMD4<Float>>) {
    guard values.count <= Self.capacity else { return nil }
    self.init()
    set(values)
  }

  public var count: Int { block.withLock { $0.count } }

  /// Returns false for unchanged or oversized blocks, leaving the current values intact.
  @discardableResult
  public func set(_ values: Span<SIMD4<Float>>) -> Bool {
    guard values.count <= Self.capacity else { return false }
    let changed = block.withLock { state in
      var changed = state.count != values.count
      var i = 0
      while i < values.count {
        let value = values[i]
        if !changed {
          let previous = state.values[i]
          changed =
            value.x.bitPattern != previous.x.bitPattern
            || value.y.bitPattern != previous.y.bitPattern
            || value.z.bitPattern != previous.z.bitPattern
            || value.w.bitPattern != previous.w.bitPattern
        }
        state.values[i] = value
        i += 1
      }
      state.count = values.count
      return changed
    }
    if changed { wake.notify() }
    return changed
  }

  fileprivate func write(to frame: EffectFrame, at index: Int) {
    block.withLock { state in
      _ = frame.writeUniforms(state.values.span.extracting(0..<state.count), at: index)
    }
  }
}

/// One encoder owns this storage through synchronous submission and surface replay. Hardware
/// copies the arena once before drawing. Software workers receive an immutable snapshot.
package final class EffectFrame: ExpressibleByArrayLiteral {
  private var payloads = UniqueArray<GPUEffectPayload>()
  package private(set) var arena = UniqueArray<SIMD4<Float>>()

  package init() {}

  package convenience init(arrayLiteral elements: GPUEffectPayload...) {
    self.init(elements)
  }

  package convenience init(_ elements: [GPUEffectPayload]) {
    self.init()
    for payload in elements { append(payload) }
  }

  package var count: Int { payloads.count }

  package subscript(index: Int) -> GPUEffectPayload { payloads[index] }

  package var hasCustomShaders: Bool {
    for i in 0..<count where payloads[i].customShaderID != 0 { return true }
    return false
  }

  /// Hardware backends reserve each referenced producer before encoding any render pass.
  package func visitTextures(
    in instances: Span<GPUInstance>, _ visit: (ExternalTextureID) throws(SerenaGPUError) -> Void
  ) throws(SerenaGPUError) {
    var index = 0
    while index < instances.count {
      let instance = instances[index]
      index += 1
      if let id = instance.externalTextureID {
        try visit(id)
      } else if instance.params.y == PrimitiveKind.effect.shaderValue,
        let slot = instance.effectSlot(count: count)
      {
        let payload = payloads[slot]
        if let id = payload.auxiliary(0) { try visit(id) }
        if let id = payload.auxiliary(1) { try visit(id) }
      }
    }
  }

  package func reset() {
    payloads.removeAll()
    arena.removeAll()
  }

  /// Offsets are in vectors. Only this writer can issue a slice, including for raw payloads.
  @discardableResult
  package func append(
    _ payload: GPUEffectPayload, uniforms: EffectUniforms? = nil,
    auxiliary0: ExternalTextureID? = nil, auxiliary1: ExternalTextureID? = nil
  ) -> Int {
    var record = payload
    if record.kind != .audioBars {
      record.bars3.x = 0
      record.bars3.y = 0
      if record.kind == .custom {
        record.bars0 = auxiliary0?.encoded ?? .zero
        record.bars1 = auxiliary1?.encoded ?? .zero
      }
    }
    let index = count
    payloads.append(record)
    uniforms?.write(to: self, at: index)
    return index
  }

  /// Bind render-generated values such as a group of glass siblings. Rewrites preserve the
  /// other slices, even when grouping interleaved effects. A growing interior slice moves
  /// to the tail. Reset reclaims the entire arena without releasing its capacity.
  @discardableResult
  package func writeUniforms(_ values: Span<SIMD4<Float>>, at index: Int) -> Bool {
    guard index >= 0, index < count, payloads[index].kind != .audioBars,
      values.count <= EffectUniforms.capacity
    else { return false }
    let previous = Int(payloads[index].arenaCount)
    let start = Int(payloads[index].arenaOffset)
    let isTail = start + previous == arena.count
    let offset = isTail || previous >= values.count ? start : arena.count
    guard UInt64(offset) + UInt64(values.count) <= UInt64(UInt32.max) else { return false }
    let end = offset + values.count
    if isTail {
      while arena.count > end { _ = arena.removeLast() }
    }
    var i = 0
    while i < values.count {
      if offset + i < arena.count {
        arena[offset + i] = values[i]
      } else {
        arena.append(values[i])
      }
      i += 1
    }
    payloads[index].bars3.x = Float(bitPattern: values.isEmpty ? 0 : UInt32(offset))
    payloads[index].bars3.y = Float(bitPattern: UInt32(values.count))
    return true
  }

  /// Preserve the validated arena slice when expanding a glass group.
  package func updateGlass(at index: Int, with payload: GPUEffectPayload) {
    precondition(payload.kind == .liquidGlass && payloads[index].kind == .liquidGlass)
    var record = payload
    record.bars3 = payloads[index].bars3
    payloads[index] = record
  }

  package func snapshotPayloads() -> [GPUEffectPayload] {
    var result: [GPUEffectPayload] = []
    result.reserveCapacity(count)
    for i in 0..<count { result.append(payloads[i]) }
    return result
  }
}

extension GPUEffectPayload {
  package var arenaOffset: UInt32 { kind == .audioBars ? 0 : bars3.x.bitPattern }
  package var arenaCount: UInt16 {
    kind == .audioBars ? 0 : UInt16(truncatingIfNeeded: bars3.y.bitPattern)
  }

  package func auxiliary(_ slot: Int) -> ExternalTextureID? {
    guard kind == .custom else { return nil }
    switch slot {
    case 0: return ExternalTextureID(encoded: bars0)
    case 1: return ExternalTextureID(encoded: bars1)
    default: return nil
    }
  }
}

/// Immutable copy for parallel software tiling, independent of the next encoder reset.
package final class EffectArenaSnapshot: Sendable {
  private let vectors: UniqueArray<SIMD4<Float>>

  package init?(_ source: borrowing UniqueArray<SIMD4<Float>>) {
    guard !source.isEmpty else { return nil }
    var copy = UniqueArray<SIMD4<Float>>(capacity: source.count)
    for i in 0..<source.count { copy.append(source[i]) }
    vectors = consume copy
  }

  package func withUniforms<Result>(
    for payload: GPUEffectPayload, _ body: (Span<SIMD4<Float>>) -> Result
  ) -> Result {
    func read(_ values: borrowing UniqueArray<SIMD4<Float>>) -> Result {
      body(values.span.extracting(range(for: payload)))
    }
    return read(vectors)
  }

  private func range(for payload: GPUEffectPayload) -> Range<Int> {
    let length = Int(payload.arenaCount)
    guard payload.kind != .audioBars, payload.bars3.y.bitPattern <= EffectUniforms.capacity,
      let start = Int(exactly: payload.arenaOffset), start <= vectors.count - length
    else { return 0..<0 }
    return start..<(start + length)
  }
}
