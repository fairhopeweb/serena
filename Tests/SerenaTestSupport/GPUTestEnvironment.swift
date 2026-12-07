#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  private import WinSDK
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
    guard let value = Self.envString("SERENA_REQUIRE_GPU") else {
      return false
    }
    return value == "1" || value == "true" || value == "TRUE"
  }

  private static func envString(_ name: String) -> String? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return name.withCString { cName in
        guard let raw = unsafe getenv(cName) else { return nil }
        return unsafe String(cString: raw)
      }
    #elseif os(Windows)
      return name.withCString(encodedAs: UTF16.self) { wideName in
        let required = unsafe GetEnvironmentVariableW(wideName, nil, 0)
        guard required > 0 else { return nil }
        var buffer = [WCHAR](repeating: 0, count: Int(required))
        let written = buffer.withUnsafeMutableBufferPointer { buf in
          guard let base = buf.baseAddress else { return DWORD(0) }
          return unsafe GetEnvironmentVariableW(wideName, base, DWORD(buf.count))
        }
        guard written < DWORD(buffer.count) else { return nil }
        if written == 0 && GetLastError() != 0 { return nil }
        return String(decoding: buffer[0..<Int(written)], as: UTF16.self)
      }
    #else
      return nil
    #endif
  }
}
