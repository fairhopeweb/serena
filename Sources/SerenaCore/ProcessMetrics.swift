internal import CSerenaAlloc

/// Cross-platform process memory metrics and secure memory zeroization backed by `CSerenaAlloc`.
@safe
package enum ProcessMetrics {
  /// Returns live process resident set size (RSS) in bytes (`0` when unavailable).
  package static func residentBytes() -> UInt64 {
    serena_read_process_rss_bytes()
  }

  /// Returns live process physical memory footprint in bytes (`task_vm_info.phys_footprint` on
  /// Apple, `/proc/self/status` `VmRSS`/`RssAnon` on Linux, `PrivateUsage` on Windows).
  package static func physFootprintBytes() -> UInt64 {
    serena_read_process_phys_footprint_bytes()
  }

  /// Returns peak process physical footprint in bytes (`ledger_phys_footprint_peak` on Apple,
  /// `/proc/self/status` `VmHWM` on Linux, `PeakWorkingSetSize` on Windows).
  package static func peakFootprintBytes() -> UInt64 {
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
