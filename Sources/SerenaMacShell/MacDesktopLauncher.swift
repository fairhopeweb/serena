#if os(macOS)
  private import AppKit
  package import SerenaHostSPI

  /// Pure-Swift macOS `NSWorkspace` external URL, file-open, and Finder-reveal helpers.
  @safe
  package enum MacDesktopLauncher {
    package static func validateExternalURL(
      _ urlString: String, policy: DesktopLauncherPolicy = .init()
    ) -> Bool {
      policy.sanitizeExternalURL(urlString) == urlString
    }

    /// Recheck the session policy before passing an external URL to NSWorkspace.
    @discardableResult
    package static func openURL(
      _ urlString: String, policy: DesktopLauncherPolicy = .init()
    ) -> Bool {
      guard validateExternalURL(urlString, policy: policy), let url = URL(string: urlString)
      else { return false }
      return NSWorkspace.shared.open(url)
    }

    /// Opens a local file or directory path via `NSWorkspace.shared`.
    @discardableResult
    package static func openPath(_ path: String) -> Bool {
      guard !path.isEmpty && !path.utf8.contains(0) else { return false }
      return NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// Reveals and selects a local file or directory in Finder via `NSWorkspace.shared`.
    @discardableResult
    package static func revealPath(_ path: String) -> Bool {
      guard !path.isEmpty && !path.utf8.contains(0) else { return false }
      NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
      return true
    }
  }
#endif
