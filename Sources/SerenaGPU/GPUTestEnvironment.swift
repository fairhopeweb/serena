#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Hardware GPU policy shared across package test suites exercising WebGPU and Metal paths.
///
/// By default, GPU suites tolerate hosts without a usable hardware adapter. Setting
/// `SERENA_REQUIRE_GPU=1` (or `true`/`TRUE`) requires a real hardware adapter.
package enum GPUTestEnvironment {
  /// `true` when `SERENA_REQUIRE_GPU` is set to `1`, `true`, or `TRUE`.
  package static var requiresGPU: Bool {
    guard let value = ProcessInfo.processInfo.environment["SERENA_REQUIRE_GPU"] else {
      return false
    }
    return value == "1" || value == "true" || value == "TRUE"
  }
}
