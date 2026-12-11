internal import SerenaHost
package import SerenaHostSPI

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory returning the platform-native `GlobalShortcutDriver`.
package enum GlobalShortcutDriverFactory {
  package static func makeDefault() -> any GlobalShortcutDriver {
    #if os(macOS)
      return MacGlobalShortcutDriver()
    #else
      return UnsupportedGlobalShortcutDriver()
    #endif
  }
}
