internal import CSerenaAlloc

/// Memory usage of this process and cumulative CPU usage of the calling OS thread.
@safe
public enum ProcessMetrics {
  /// Samples user and kernel CPU seconds together. Sample before and after synchronous work
  /// on the same OS thread. A task can change threads at a suspension point.
  /// Unavailable counters return zero. On Linux without per-thread resource usage, the thread
  /// clock provides combined CPU time in `userSeconds` and `systemSeconds` is zero.
  public static func threadCPUTime() -> (userSeconds: Double, systemSeconds: Double) {
    let time = serena_read_thread_cpu_time()
    return (time.user_seconds, time.system_seconds)
  }

  /// Returns cumulative user CPU seconds of the calling thread. See ``threadCPUTime()``.
  public static func threadUserSeconds() -> Double {
    threadCPUTime().userSeconds
  }

  /// Returns cumulative system CPU seconds of the calling thread. See ``threadCPUTime()``.
  public static func threadSystemSeconds() -> Double {
    threadCPUTime().systemSeconds
  }

  /// Logical buffer and texture bytes owned by Serena renderers, including pending releases.
  /// This gauge excludes driver overhead and allocations made by embedded SDKs.
  public static func logicalGPUBytes() -> UInt64 {
    MemoryRegistry.shared.snapshot().logicalGPUBytes
  }

  /// Returns live process resident set size (RSS) in bytes (`0` when unavailable).
  public static func residentBytes() -> UInt64 {
    serena_read_process_rss_bytes()
  }

  /// Returns live process physical memory footprint in bytes (`task_vm_info.phys_footprint` on
  /// Apple, `/proc/self/status` `VmRSS`/`RssAnon` on Linux, `PrivateUsage` on Windows).
  public static func physFootprintBytes() -> UInt64 {
    serena_read_process_phys_footprint_bytes()
  }

  /// Returns peak process physical footprint in bytes (`ledger_phys_footprint_peak` on Apple,
  /// `/proc/self/status` `VmHWM` on Linux, `PeakWorkingSetSize` on Windows).
  public static func peakFootprintBytes() -> UInt64 {
    serena_read_process_peak_footprint_bytes()
  }

  /// Securely zeroes every byte in `buffer`, preventing dead-store elimination.
  package static func secureZero(_ buffer: inout [UInt8]) {
    guard !buffer.isEmpty else {
      return
    }
    let count = buffer.count
    buffer.withUnsafeMutableBytes { raw in
      if let base = raw.baseAddress {
        unsafe serena_secure_zero_bytes(base, count)
      }
    }
  }

  /// Securely zeroes every byte in `buffer`, preventing dead-store elimination.
  @unsafe
  package static func secureZero(_ buffer: UnsafeMutableRawBufferPointer) {
    guard let base = buffer.baseAddress, buffer.count > 0 else {
      return
    }
    unsafe serena_secure_zero_bytes(base, buffer.count)
  }
}
