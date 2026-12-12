private import Synchronization

/// Point-in-time snapshot of process physical footprint and named external memory gauges.
package struct MemorySnapshot: Sendable, Equatable {
  package let gpuOwners: [UInt64: GPUMemoryBytes]
  package let gpuBuffersBytes: UInt64
  package let gpuTexturesBytes: UInt64
  package let glyphAtlasBytes: UInt64
  package let imageAtlasBytes: UInt64
  package let retainedTreesBytes: UInt64
  package let customGauges: [String: UInt64]
  package let physFootprintBytes: UInt64
  package let peakFootprintBytes: UInt64
  package let residentBytes: UInt64

  package init(
    gpuOwners: [UInt64: GPUMemoryBytes] = [:],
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
    self.gpuOwners = gpuOwners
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

  /// Logical resource capacity, not a measure of process footprint or physical VRAM.
  package var logicalGPUBytes: UInt64 {
    Self.saturatingAdd(gpuBuffersBytes, gpuTexturesBytes)
  }

  /// Host gauges only. GPU resources may reside in dedicated or unified memory; their logical
  /// size cannot be subtracted from a process's physical footprint.
  package var totalAccountedBytes: UInt64 {
    var total = glyphAtlasBytes
    total = Self.saturatingAdd(total, imageAtlasBytes)
    total = Self.saturatingAdd(total, retainedTreesBytes)
    for bytes in customGauges.values {
      total = Self.saturatingAdd(total, bytes)
    }
    return total
  }

  /// Unaccounted process physical footprint (`physFootprintBytes - totalAccountedBytes`, saturating
  /// at `0`) for leak and regression detection.
  package func unaccountedBytes() -> UInt64 {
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
package final class MemoryRegistry: Sendable {
  /// Well-known built-in external memory gauges.
  @frozen
  package enum Gauge: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
    case gpuBuffers = 0
    case gpuTextures = 1
    case glyphAtlas = 2
    case imageAtlas = 3
    case retainedTrees = 4
  }

  private struct State: Sendable {
    var gpuOwners: [UInt64: GPUMemoryBytes] = [:]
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
  package static let shared = MemoryRegistry()

  private let state = Mutex(State())

  package init() {}

  /// Sets built-in `gauge` to `bytes` with zero heap allocation.
  package func set(_ gauge: Gauge, bytes: UInt64) {
    state.withLock { current in
      current.set(gauge, to: bytes)
    }
  }

  /// Adds `bytes` to built-in `gauge` using saturating addition.
  package func add(_ gauge: Gauge, bytes: UInt64) {
    guard bytes > 0 else { return }
    state.withLock { current in
      let prev = current.value(for: gauge)
      let (next, overflow) = prev.addingReportingOverflow(bytes)
      current.set(gauge, to: overflow ? UInt64.max : next)
    }
  }

  /// Subtracts `bytes` from built-in `gauge` using saturating subtraction.
  package func subtract(_ gauge: Gauge, bytes: UInt64) {
    guard bytes > 0 else { return }
    state.withLock { current in
      let prev = current.value(for: gauge)
      current.set(gauge, to: prev > bytes ? (prev - bytes) : 0)
    }
  }

  /// Adjusts built-in `gauge` from `previous` to `next` atomically with zero heap allocation.
  package func update(_ gauge: Gauge, from previous: UInt64, to next: UInt64) {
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
  package func bytes(for gauge: Gauge) -> UInt64 {
    state.withLock { $0.value(for: gauge) }
  }

  /// Sets custom named gauge `key` to `bytes`.
  package func set(custom key: String, bytes: UInt64) {
    state.withLock { current in
      current.custom[key] = bytes
    }
  }

  /// Adds `bytes` to custom named gauge `key` using saturating addition.
  package func add(custom key: String, bytes: UInt64) {
    guard bytes > 0 else { return }
    state.withLock { current in
      let prev = current.custom[key] ?? 0
      let (next, overflow) = prev.addingReportingOverflow(bytes)
      current.custom[key] = overflow ? UInt64.max : next
    }
  }

  /// Subtracts `bytes` from custom named gauge `key` using saturating subtraction.
  package func subtract(custom key: String, bytes: UInt64) {
    guard bytes > 0 else { return }
    state.withLock { current in
      let prev = current.custom[key] ?? 0
      current.custom[key] = prev > bytes ? (prev - bytes) : 0
    }
  }

  /// Returns the current byte count recorded for custom gauge `key` (`0` if unset).
  package func bytes(forCustom key: String) -> UInt64 {
    state.withLock { $0.custom[key] ?? 0 }
  }

  /// Removes custom gauge `key` from the registry.
  package func remove(custom key: String) {
    state.withLock { current in
      _ = current.custom.removeValue(forKey: key)
    }
  }

  /// Resets all built-in gauges to `0` and clears all custom gauges.
  package func reset() {
    state.withLock { current in
      current = State()
    }
  }

  /// Captures a coherent snapshot of all gauges alongside live OS process footprint metrics.
  package func snapshot() -> MemorySnapshot {
    let captured = state.withLock { $0 }
    return MemorySnapshot(
      gpuOwners: captured.gpuOwners,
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

/// Logical bytes owned by one renderer, including its resources awaiting GPU completion.
package struct GPUMemoryBytes: Sendable, Equatable {
  package var buffers: UInt64
  package var textures: UInt64

  package init(buffers: UInt64 = 0, textures: UInt64 = 0) {
    self.buffers = buffers
    self.textures = textures
  }
}

/// One ID per window's renderer pool, not per device or texture view. Allocation wrappers
/// retain this value, so a delayed release is always charged to the original pool.
package struct GPUResourceOwner: Sendable {
  private static let nextID = Atomic<UInt64>(0)
  package let id: UInt64
  private let registry: MemoryRegistry

  package init(registry: MemoryRegistry = .shared) {
    self.id = Self.nextID.wrappingAdd(1, ordering: .relaxed).newValue
    self.registry = registry
  }

  package func allocate(_ bytes: GPUMemoryBytes) {
    registry.adjustGPU(owner: id, bytes: bytes, allocating: true)
  }

  package func release(_ bytes: GPUMemoryBytes) {
    registry.adjustGPU(owner: id, bytes: bytes, allocating: false)
  }
}

extension MemoryRegistry {
  fileprivate func adjustGPU(owner: UInt64, bytes: GPUMemoryBytes, allocating: Bool) {
    func adjust(_ value: UInt64, by delta: UInt64) -> UInt64 {
      if !allocating { return value - min(value, delta) }
      let (next, overflow) = value.addingReportingOverflow(delta)
      return overflow ? .max : next
    }
    state.withLock { current in
      var balance = current.gpuOwners[owner] ?? GPUMemoryBytes()
      let buffers = allocating ? bytes.buffers : min(bytes.buffers, balance.buffers)
      let textures = allocating ? bytes.textures : min(bytes.textures, balance.textures)
      balance.buffers = adjust(balance.buffers, by: buffers)
      balance.textures = adjust(balance.textures, by: textures)
      current.gpuBuffers = adjust(current.gpuBuffers, by: buffers)
      current.gpuTextures = adjust(current.gpuTextures, by: textures)
      current.gpuOwners[owner] = balance == GPUMemoryBytes() ? nil : balance
    }
  }
}
