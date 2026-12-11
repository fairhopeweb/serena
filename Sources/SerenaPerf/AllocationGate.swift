internal import CSerenaAlloc
private import Synchronization

/// Point-in-time snapshot of live process heap usage and resident set size.
@frozen
package struct HeapSnapshot: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Number of live heap allocations reported by the allocator (`0` when unavailable).
  package let blocksInUse: UInt64
  /// Number of live allocated heap bytes reported by the allocator (`0` when unavailable).
  package let bytesInUse: UInt64
  /// Live process resident set size (RSS) in bytes.
  package let residentBytes: UInt64
  /// Whether `blocksInUse` is backed by a live allocator counter on the current platform.
  package let hasBlockCounter: Bool
  /// Whether `bytesInUse` is backed by a live allocator counter on the current platform.
  package let hasByteCounter: Bool

  @inlinable
  package init(
    blocksInUse: UInt64,
    bytesInUse: UInt64,
    residentBytes: UInt64,
    hasBlockCounter: Bool,
    hasByteCounter: Bool
  ) {
    self.blocksInUse = blocksInUse
    self.bytesInUse = bytesInUse
    self.residentBytes = residentBytes
    self.hasBlockCounter = hasBlockCounter
    self.hasByteCounter = hasByteCounter
  }
}

/// Net heap, RSS, and cumulative allocation telemetry across a steady-state measurement window.
@frozen
public struct AllocationDelta: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Net change in live heap blocks (`after - before`).
  public let blocksDelta: Int64
  /// Net change in live allocated bytes (`after - before`).
  public let bytesDelta: Int64
  /// Net change in process resident set size (`after - before`).
  public let residentDelta: Int64
  /// Whether the platform allocator reported live block counts during measurement.
  public let hasBlockCounter: Bool
  /// Whether the platform allocator reported live byte counts during measurement.
  public let hasByteCounter: Bool
  /// Total allocation events observed on the calling thread during the measured window.
  public let cumulativeAllocations: UInt64
  /// Total allocated bytes observed on the calling thread during the measured window.
  public let cumulativeAllocatedBytes: UInt64
  /// Whether the platform supports thread-filtered cumulative allocation measurement.
  public let hasCumulativeCounter: Bool

  @inlinable
  public init(
    blocksDelta: Int64,
    bytesDelta: Int64,
    residentDelta: Int64,
    hasBlockCounter: Bool,
    hasByteCounter: Bool,
    cumulativeAllocations: UInt64 = 0,
    cumulativeAllocatedBytes: UInt64 = 0,
    hasCumulativeCounter: Bool = false
  ) {
    self.blocksDelta = blocksDelta
    self.bytesDelta = bytesDelta
    self.residentDelta = residentDelta
    self.hasBlockCounter = hasBlockCounter
    self.hasByteCounter = hasByteCounter
    self.cumulativeAllocations = cumulativeAllocations
    self.cumulativeAllocatedBytes = cumulativeAllocatedBytes
    self.hasCumulativeCounter = hasCumulativeCounter
  }

  /// `true` when at least one live heap allocator counter was active during measurement.
  @inlinable
  public var hasAnyAllocatorCounter: Bool {
    hasBlockCounter || hasByteCounter
  }

  /// `true` when at least one live allocator counter is active and every active counter
  /// reports zero or negative net growth across the measured iterations.
  @inlinable
  public var isZeroNetAllocation: Bool {
    guard hasAnyAllocatorCounter else {
      return false
    }
    let blocksOK = !hasBlockCounter || blocksDelta <= 0
    let bytesOK = !hasByteCounter || bytesDelta <= 0
    return blocksOK && bytesOK
  }

  /// `true` when the measured window incurred zero cumulative allocations (when supported by the
  /// platform) and zero net live heap growth.
  @inlinable
  public var isZeroAllocation: Bool {
    if hasCumulativeCounter && (cumulativeAllocations > 0 || cumulativeAllocatedBytes > 0) {
      return false
    }
    return isZeroNetAllocation
  }
}

/// Safe leaf wrapper isolating C pointer FFI for cumulative allocation windows.
@safe
private enum CumulativeWindowBridge {
  static var isAvailable: Bool {
    serena_alloc_has_cumulative_counter()
  }

  static func begin() {
    serena_alloc_begin_cumulative_window()
  }

  static func end() -> (count: UInt64, bytes: UInt64) {
    var count: UInt64 = 0
    var bytes: UInt64 = 0
    unsafe serena_alloc_end_cumulative_window(&count, &bytes)
    return (count, bytes)
  }
}

/// Cross-platform heap counter and steady-frame zero-allocation measurement gate.
///
/// Wraps `CSerenaAlloc` (`malloc_zone_statistics`, `malloc_logger` cumulative counters, and
/// `mach_task_basic_info` on macOS; `mallinfo2` + zero-alloc `/proc/self/statm` on Linux) behind
/// a strictly internal C boundary and serializes measurement windows with `Synchronization.Mutex`.
public enum AllocationGate {
  private static let measurementLock = Mutex<UInt64>(0)

  /// `true` when the current platform supports thread-filtered cumulative allocation counting.
  public static var hasCumulativeAllocationCounter: Bool {
    CumulativeWindowBridge.isAvailable
  }

  /// Captures a point-in-time snapshot of live heap counters and process RSS.
  package static func snapshot() -> HeapSnapshot {
    let raw = serena_read_heap_stats()
    return HeapSnapshot(
      blocksInUse: raw.blocks_in_use,
      bytesInUse: raw.bytes_in_use,
      residentBytes: raw.resident_bytes,
      hasBlockCounter: raw.has_block_counter,
      hasByteCounter: raw.has_byte_counter
    )
  }

  /// Reads the live process resident set size (RSS) in bytes.
  package static func processRSSBytes() -> UInt64 {
    serena_read_process_rss_bytes()
  }

  /// Optimization barrier preventing `-O` dead-code elimination of computed benchmark values.
  @inline(never)
  public static func blackBox(_ value: UInt64) {
    serena_black_box_u64(value)
  }

  /// Optimization barrier preventing `-O` dead-code elimination of floating-point checksums.
  @inline(never)
  public static func blackBox(_ value: Float) {
    serena_black_box_u64(UInt64(value.bitPattern))
  }

  /// Runs `warmup` iterations to prime steady-state arenas and pools, snapshots heap stats,
  /// executes at least 1 (`max(iterations, 1)`) steady-state runs, snapshots again, and returns
  /// the exact net delta.
  ///
  /// Serialized with an internal `Mutex` so concurrent tasks in the same process do not overlap
  /// process-wide allocator counters during a zero-allocation check.
  public static func measure(
    warmup: Int = 4,
    iterations: Int = 60,
    _ body: () -> Void
  ) -> AllocationDelta {
    let safeWarmup = max(warmup, 0)
    let safeIterations = max(iterations, 1)
    return measurementLock.withLock { _ in
      var warmupIndex = 0
      while warmupIndex < safeWarmup {
        body()
        warmupIndex &+= 1
      }
      // Prime any one-time OS/libc snapshot paths before taking the baseline reading.
      _ = snapshot()
      let hasCumulative = CumulativeWindowBridge.isAvailable
      let before = snapshot()
      if hasCumulative {
        CumulativeWindowBridge.begin()
      }
      var iteration = 0
      while iteration < safeIterations {
        body()
        iteration &+= 1
      }
      let cumulative = hasCumulative ? CumulativeWindowBridge.end() : (count: 0, bytes: 0)
      let after = snapshot()
      return delta(
        from: before,
        to: after,
        cumulativeAllocations: cumulative.count,
        cumulativeAllocatedBytes: cumulative.bytes,
        hasCumulativeCounter: hasCumulative
      )
    }
  }

  /// Computes an overflow-safe signed `AllocationDelta` between two `HeapSnapshot` readings.
  package static func delta(
    from before: HeapSnapshot,
    to after: HeapSnapshot,
    cumulativeAllocations: UInt64 = 0,
    cumulativeAllocatedBytes: UInt64 = 0,
    hasCumulativeCounter: Bool = false
  ) -> AllocationDelta {
    AllocationDelta(
      blocksDelta: saturatingDelta(after: after.blocksInUse, before: before.blocksInUse),
      bytesDelta: saturatingDelta(after: after.bytesInUse, before: before.bytesInUse),
      residentDelta: saturatingDelta(after: after.residentBytes, before: before.residentBytes),
      hasBlockCounter: before.hasBlockCounter && after.hasBlockCounter,
      hasByteCounter: before.hasByteCounter && after.hasByteCounter,
      cumulativeAllocations: cumulativeAllocations,
      cumulativeAllocatedBytes: cumulativeAllocatedBytes,
      hasCumulativeCounter: hasCumulativeCounter
    )
  }

  package static func saturatingDelta(after: UInt64, before: UInt64) -> Int64 {
    if after >= before {
      let diff = after - before
      return diff > UInt64(Int64.max) ? Int64.max : Int64(diff)
    }
    let diff = before - after
    let maxNegativeMagnitude = UInt64(Int64.max) + 1
    if diff >= maxNegativeMagnitude {
      return Int64.min
    }
    return -Int64(diff)
  }
}
