#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

/// Hardware GPU policy shared by test suites that exercise the WebGPU path.
///
/// By default, GPU suites tolerate machines without a usable hardware adapter: hardware backend
/// helpers return `nil` so tests exit early, and runtime sessions render through the `SerenaRef`
/// software fallback. Setting `SERENA_REQUIRE_GPU=1` makes those suites demand a real hardware
/// adapter and fail when none is available.
@safe
public enum GPUTestEnvironment {
  /// `true` when `SERENA_REQUIRE_GPU` is set to `1`, `true`, or `TRUE`.
  public static var requiresGPU: Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard let raw = "SERENA_REQUIRE_GPU".withCString({ unsafe getenv($0) }) else {
        return false
      }
      let value = unsafe String(cString: raw)
      return value == "1" || value == "true" || value == "TRUE"
    #else
      return false
    #endif
  }
}
