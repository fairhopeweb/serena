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

/// Cross-platform `@safe` dynamic shared library loader wrapping POSIX `dlopen`/`dlsym`/`dlclose`
/// and Windows `LoadLibraryExW`/`GetProcAddress`/`FreeLibrary`.
///
/// The loaded module handle is retained for the lifetime of the `DynamicLibrary` instance and
/// automatically closed in `deinit` unless `closeOnDeinit` is `false`.
@safe
package final class DynamicLibrary: @unchecked Sendable {
  /// Path or library name passed when opening this dynamic library.
  package let path: String
  /// Whether `deinit` closes the underlying OS library handle.
  package let closeOnDeinit: Bool

  #if os(Windows)
    private let module: HMODULE
  #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private let handle: UnsafeMutableRawPointer
  #endif

  /// Opens a dynamic library at `path`, returning `nil` if `path` is invalid or cannot be loaded.
  package init?(path: String, closeOnDeinit: Bool = true) {
    guard !path.isEmpty, !path.utf8.contains(0) else {
      return nil
    }
    self.path = path
    self.closeOnDeinit = closeOnDeinit
    #if os(Windows)
      let flags = Self.windowsLoadFlags(for: path)
      let loaded: HMODULE? = path.withCString(encodedAs: UTF16.self) { wide in
        if flags != 0, let altered = unsafe LoadLibraryExW(wide, nil, flags) {
          return unsafe altered
        }
        return unsafe LoadLibraryExW(wide, nil, 0)
      }
      guard let module = unsafe loaded else {
        return nil
      }
      unsafe self.module = module
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let opened: UnsafeMutableRawPointer? = path.withCString { cPath in
        unsafe dlopen(cPath, RTLD_NOW | RTLD_LOCAL)
      }
      guard let handle = unsafe opened else {
        return nil
      }
      unsafe self.handle = handle
    #else
      return nil
    #endif
  }

  /// Attempts to open each candidate path in order and returns the first successfully loaded
  /// `DynamicLibrary`.
  package static func openFirst(
    in candidates: [String],
    closeOnDeinit: Bool = true
  ) -> DynamicLibrary? {
    for candidate in candidates {
      if let lib = DynamicLibrary(path: candidate, closeOnDeinit: closeOnDeinit) {
        return lib
      }
    }
    return nil
  }

  deinit {
    guard closeOnDeinit else { return }
    #if os(Windows)
      _ = unsafe FreeLibrary(module)
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = unsafe dlclose(handle)
    #endif
  }

  /// Resolves a C symbol by name and returns its non-zero address, or `nil` when absent.
  package func symbolAddress(named name: String) -> UInt? {
    guard let raw = unsafe symbolPointer(named: name) else {
      return nil
    }
    let address = UInt(bitPattern: raw)
    return address == 0 ? nil : address
  }

  /// Returns `true` when `name` resolves to a non-null symbol in this library.
  package func hasSymbol(named name: String) -> Bool {
    symbolAddress(named: name) != nil
  }

  /// Resolves a C symbol by name as a raw pointer for typed FFI binding inside `@safe` leaves.
  @unsafe
  package func symbolPointer(named name: String) -> UnsafeMutableRawPointer? {
    guard !name.isEmpty, !name.utf8.contains(0) else {
      return nil
    }
    return unsafe withExtendedLifetime(self) {
      #if os(Windows)
        return name.withCString { cName in
          guard let proc = unsafe GetProcAddress(module, cName) else {
            return nil
          }
          return unsafe unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
        }
      #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        return name.withCString { cName in
          unsafe dlsym(handle, cName)
        }
      #else
        return nil
      #endif
    }
  }

  /// Resolves a C symbol by name and casts it to the requested C function pointer or pointer type.
  @unsafe
  package func unsafeSymbol<T>(named name: String, as type: T.Type = T.self) -> T? {
    guard let raw = unsafe symbolPointer(named: name) else {
      return nil
    }
    return unsafe unsafeBitCast(raw, to: type)
  }

  #if canImport(Glibc)
    /// Glibc's `RTLD_DEFAULT` is a null handle. The caller must match the symbol's ABI and
    /// ensure its defining library stays loaded while the function pointer is in use.
    @unsafe
    package static func unsafeProcessSymbol<T>(named name: String, as type: T.Type = T.self) -> T? {
      guard !name.isEmpty, !name.utf8.contains(0) else { return nil }
      let symbol = name.withCString { unsafe dlsym(nil, $0) }
      guard let raw = unsafe symbol else { return nil }
      return unsafe unsafeBitCast(raw, to: type)
    }
  #endif

  #if os(Windows)
    private static func windowsLoadFlags(for path: String) -> DWORD {
      if path.contains("\\") || path.contains("/") || path.contains(":") {
        return DWORD(LOAD_WITH_ALTERED_SEARCH_PATH)
      }
      return 0
    }
  #endif
}
