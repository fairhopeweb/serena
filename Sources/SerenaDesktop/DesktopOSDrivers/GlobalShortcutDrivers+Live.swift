internal import SerenaHost
public import SerenaHostSPI

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory returning the platform-native `GlobalShortcutDriver`.
public enum GlobalShortcutDriverFactory {
  public static func makeDefault() -> any GlobalShortcutDriver {
    #if os(macOS)
      return MacGlobalShortcutDriver()
    #else
      return UnsupportedGlobalShortcutDriver()
    #endif
  }
}
