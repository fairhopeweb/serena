internal import SerenaHost
public import SerenaHostSPI

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory creating the default platform-appropriate `NativeMenuDriver`.
public enum NativeMenuDriverFactory {
  public static func makeDefault() -> any NativeMenuDriver {
    #if os(macOS)
      return MacNativeMenuDriver()
    #else
      return UnsupportedNativeMenuDriver()
    #endif
  }
}
