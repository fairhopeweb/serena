internal import CSerenaAlloc

/// Cross-platform process memory metrics backed by `CSerenaAlloc`.
@safe
package enum ProcessMetrics {
  /// Returns live process resident set size (RSS) in bytes (`0` when unavailable).
  package static func residentBytes() -> UInt64 {
    serena_read_process_rss_bytes()
  }
}
