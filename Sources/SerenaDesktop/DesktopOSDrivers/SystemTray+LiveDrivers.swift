internal import SerenaHost
public import SerenaHostSPI

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory creating the default platform-appropriate `SystemTrayDriver`.
public enum SystemTrayDriverFactory {
  public static func makeDefault() -> any SystemTrayDriver {
    #if os(macOS)
      return MacSystemTrayDriver()
    #else
      return UnsupportedSystemTrayDriver()
    #endif
  }
}
