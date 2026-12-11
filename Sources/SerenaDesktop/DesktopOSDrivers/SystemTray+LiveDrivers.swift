internal import SerenaHost
package import SerenaHostSPI

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory creating the default platform-appropriate `SystemTrayDriver`.
package enum SystemTrayDriverFactory {
  package static func makeDefault() -> any SystemTrayDriver {
    #if os(macOS)
      return MacSystemTrayDriver()
    #else
      return UnsupportedSystemTrayDriver()
    #endif
  }
}
