internal import CSerenaAlloc
private import Synchronization

/// Point-in-time snapshot of live process heap usage and resident set size.
@frozen
public struct HeapSnapshot: BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Number of live heap allocations reported by the allocator (`0` when unavailable).
  public let blocksInUse: UInt64
  /// Number of live allocated heap bytes reported by the allocator (`0` when unavailable).
  public let bytesInUse: UInt64
  /// Live process resident set size (RSS) in bytes.
  public let residentBytes: UInt64
  /// Whether `blocksInUse` is backed by a live allocator counter on the current platform.
  public let hasBlockCounter: Bool
  /// Whether `bytesInUse` is backed by a live allocator counter on the current platform.
  public let hasByteCounter: Bool

  @inlinable
  public init(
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

/// Net heap and RSS change observed across a steady-state measurement window.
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

  @inlinable
  public init(
    blocksDelta: Int64,
    bytesDelta: Int64,
    residentDelta: Int64,
    hasBlockCounter: Bool,
    hasByteCounter: Bool
  ) {
    self.blocksDelta = blocksDelta
    self.bytesDelta = bytesDelta
    self.residentDelta = residentDelta
    self.hasBlockCounter = hasBlockCounter
    self.hasByteCounter = hasByteCounter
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
}

/// Cross-platform heap counter and steady-frame zero-allocation measurement gate.
///
/// Wraps `CSerenaAlloc` (`malloc_zone_statistics` + `mach_task_basic_info` on macOS,
/// `mallinfo2` + zero-alloc `/proc/self/statm` on Linux) behind a strictly internal C boundary
/// and serializes measurement windows with `Synchronization.Mutex`.
public enum AllocationGate {
  private static let measurementLock = Mutex<UInt64>(0)

  /// Captures a point-in-time snapshot of live heap counters and process RSS.
  public static func snapshot() -> HeapSnapshot {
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
  public static func processRSSBytes() -> UInt64 {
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
      for _ in 0..<safeWarmup {
        body()
      }
      // Prime any one-time OS/libc snapshot paths before taking the baseline reading.
      _ = snapshot()
      let before = snapshot()
      for _ in 0..<safeIterations {
        body()
      }
      let after = snapshot()
      return delta(from: before, to: after)
    }
  }

  /// Computes an overflow-safe signed `AllocationDelta` between two `HeapSnapshot` readings.
  public static func delta(from before: HeapSnapshot, to after: HeapSnapshot) -> AllocationDelta {
    AllocationDelta(
      blocksDelta: saturatingDelta(after: after.blocksInUse, before: before.blocksInUse),
      bytesDelta: saturatingDelta(after: after.bytesInUse, before: before.bytesInUse),
      residentDelta: saturatingDelta(after: after.residentBytes, before: before.residentBytes),
      hasBlockCounter: before.hasBlockCounter && after.hasBlockCounter,
      hasByteCounter: before.hasByteCounter && after.hasByteCounter
    )
  }

  internal static func saturatingDelta(after: UInt64, before: UInt64) -> Int64 {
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
