internal import SerenaHost
package import SerenaHostSPI

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory creating the default platform-appropriate `NativeMenuDriver`.
package enum NativeMenuDriverFactory {
  package static func makeDefault() -> any NativeMenuDriver {
    #if os(macOS)
      return MacNativeMenuDriver()
    #else
      return UnsupportedNativeMenuDriver()
    #endif
  }
}
