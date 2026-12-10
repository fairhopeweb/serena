private import Synchronization

/// Point-in-time snapshot of process physical footprint and named external memory gauges.
public struct MemorySnapshot: Sendable, Equatable {
  public let gpuBuffersBytes: UInt64
  public let gpuTexturesBytes: UInt64
  public let glyphAtlasBytes: UInt64
  public let imageAtlasBytes: UInt64
  public let retainedTreesBytes: UInt64
  public let customGauges: [String: UInt64]
  public let physFootprintBytes: UInt64
  public let peakFootprintBytes: UInt64
  public let residentBytes: UInt64

  public init(
    gpuBuffersBytes: UInt64 = 0,
    gpuTexturesBytes: UInt64 = 0,
    glyphAtlasBytes: UInt64 = 0,
    imageAtlasBytes: UInt64 = 0,
    retainedTreesBytes: UInt64 = 0,
    customGauges: [String: UInt64] = [:],
    physFootprintBytes: UInt64 = 0,
    peakFootprintBytes: UInt64 = 0,
    residentBytes: UInt64 = 0
  ) {
    self.gpuBuffersBytes = gpuBuffersBytes
    self.gpuTexturesBytes = gpuTexturesBytes
    self.glyphAtlasBytes = glyphAtlasBytes
    self.imageAtlasBytes = imageAtlasBytes
    self.retainedTreesBytes = retainedTreesBytes
    self.customGauges = customGauges
    self.physFootprintBytes = physFootprintBytes
    self.peakFootprintBytes = peakFootprintBytes
    self.residentBytes = residentBytes
  }

  /// Sum of all tracked built-in and custom external gauges (overflow-clamped to `UInt64.max`).
  public var totalAccountedBytes: UInt64 {
    var total = Self.saturatingAdd(gpuBuffersBytes, gpuTexturesBytes)
    total = Self.saturatingAdd(total, glyphAtlasBytes)
    total = Self.saturatingAdd(total, imageAtlasBytes)
    total = Self.saturatingAdd(total, retainedTreesBytes)
    for bytes in customGauges.values {
      total = Self.saturatingAdd(total, bytes)
    }
    return total
  }

  /// Unaccounted process physical footprint (`physFootprintBytes - totalAccountedBytes`, saturating
  /// at `0`) for leak and regression detection.
  public func unaccountedBytes() -> UInt64 {
    let accounted = totalAccountedBytes
    return physFootprintBytes > accounted ? (physFootprintBytes - accounted) : 0
  }

  private static func saturatingAdd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? UInt64.max : sum
  }
}

/// Thread-safe external memory gauge registry pairing named subsystem byte counters with live OS
/// physical footprint metrics (`ProcessMetrics`).
///
/// Updates to built-in gauges (`gpuBuffers`, `gpuTextures`, `glyphAtlas`, `imageAtlas`,
/// `retainedTrees`) execute with zero heap allocations.
public final class MemoryRegistry: Sendable {
  /// Well-known built-in external memory gauges.
  @frozen
  public enum Gauge: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
    case gpuBuffers = 0
    case gpuTextures = 1
    case glyphAtlas = 2
    case imageAtlas = 3
    case retainedTrees = 4
  }

  private struct State: Sendable {
    var gpuBuffers: UInt64 = 0
    var gpuTextures: UInt64 = 0
    var glyphAtlas: UInt64 = 0
    var imageAtlas: UInt64 = 0
    var retainedTrees: UInt64 = 0
    var custom: [String: UInt64] = [:]

    func value(for gauge: Gauge) -> UInt64 {
      switch gauge {
      case .gpuBuffers: gpuBuffers
      case .gpuTextures: gpuTextures
      case .glyphAtlas: glyphAtlas
      case .imageAtlas: imageAtlas
      case .retainedTrees: retainedTrees
      }
    }

    mutating func set(_ gauge: Gauge, to bytes: UInt64) {
      switch gauge {
      case .gpuBuffers: gpuBuffers = bytes
      case .gpuTextures: gpuTextures = bytes
      case .glyphAtlas: glyphAtlas = bytes
      case .imageAtlas: imageAtlas = bytes
      case .retainedTrees: retainedTrees = bytes
      }
    }
  }

  /// Process-wide shared memory registry.
  public static let shared = MemoryRegistry()

  private let state = Mutex(State())

  public init() {}

  /// Sets built-in `gauge` to `bytes` with zero heap allocation.
  public func set(_ gauge: Gauge, bytes: UInt64) {
    state.withLock { current in
      current.set(gauge, to: bytes)
    }
  }

  /// Adds `bytes` to built-in `gauge` using saturating addition.
  public func add(_ gauge: Gauge, bytes: UInt64) {
    guard bytes > 0 else { return }
    state.withLock { current in
      let prev = current.value(for: gauge)
      let (next, overflow) = prev.addingReportingOverflow(bytes)
      current.set(gauge, to: overflow ? UInt64.max : next)
    }
  }

  /// Subtracts `bytes` from built-in `gauge` using saturating subtraction.
  public func subtract(_ gauge: Gauge, bytes: UInt64) {
    guard bytes > 0 else { return }
    state.withLock { current in
      let prev = current.value(for: gauge)
      current.set(gauge, to: prev > bytes ? (prev - bytes) : 0)
    }
  }

  /// Adjusts built-in `gauge` from `previous` to `next` atomically with zero heap allocation.
  public func update(_ gauge: Gauge, from previous: UInt64, to next: UInt64) {
    guard previous != next else { return }
    state.withLock { current in
      let cur = current.value(for: gauge)
      if next > previous {
        let (sum, overflow) = cur.addingReportingOverflow(next - previous)
        current.set(gauge, to: overflow ? UInt64.max : sum)
      } else {
        let diff = previous - next
        current.set(gauge, to: cur > diff ? (cur - diff) : 0)
      }
    }
  }

  /// Returns the current byte count recorded for built-in `gauge`.
  public func bytes(for gauge: Gauge) -> UInt64 {
    state.withLock { $0.value(for: gauge) }
  }

  /// Sets custom named gauge `key` to `bytes`.
  public func set(custom key: String, bytes: UInt64) {
    state.withLock { current in
      current.custom[key] = bytes
    }
  }

  /// Adds `bytes` to custom named gauge `key` using saturating addition.
  public func add(custom key: String, bytes: UInt64) {
    guard bytes > 0 else { return }
    state.withLock { current in
      let prev = current.custom[key] ?? 0
      let (next, overflow) = prev.addingReportingOverflow(bytes)
      current.custom[key] = overflow ? UInt64.max : next
    }
  }

  /// Subtracts `bytes` from custom named gauge `key` using saturating subtraction.
  public func subtract(custom key: String, bytes: UInt64) {
    guard bytes > 0 else { return }
    state.withLock { current in
      let prev = current.custom[key] ?? 0
      current.custom[key] = prev > bytes ? (prev - bytes) : 0
    }
  }

  /// Returns the current byte count recorded for custom gauge `key` (`0` if unset).
  public func bytes(forCustom key: String) -> UInt64 {
    state.withLock { $0.custom[key] ?? 0 }
  }

  /// Removes custom gauge `key` from the registry.
  public func remove(custom key: String) {
    state.withLock { current in
      _ = current.custom.removeValue(forKey: key)
    }
  }

  /// Resets all built-in gauges to `0` and clears all custom gauges.
  public func reset() {
    state.withLock { current in
      current = State()
    }
  }

  /// Captures a coherent snapshot of all gauges alongside live OS process footprint metrics.
  public func snapshot() -> MemorySnapshot {
    let captured = state.withLock { $0 }
    return MemorySnapshot(
      gpuBuffersBytes: captured.gpuBuffers,
      gpuTexturesBytes: captured.gpuTextures,
      glyphAtlasBytes: captured.glyphAtlas,
      imageAtlasBytes: captured.imageAtlas,
      retainedTreesBytes: captured.retainedTrees,
      customGauges: captured.custom,
      physFootprintBytes: ProcessMetrics.physFootprintBytes(),
      peakFootprintBytes: ProcessMetrics.peakFootprintBytes(),
      residentBytes: ProcessMetrics.residentBytes()
    )
  }
}
