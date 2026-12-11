#if os(macOS)
  private import AppKit
  private import SerenaCore

  /// Pure-Swift macOS `NSWorkspace` external URL, file-open, and Finder-reveal helpers.
  @safe
  package enum MacDesktopLauncher {
    /// Validates that `urlString` contains no control/whitespace chars and uses an external scheme.
    package static func validateExternalURL(_ urlString: String) -> Bool {
      guard !urlString.isEmpty && !urlString.utf8.contains(0) else { return false }
      for scalar in urlString.unicodeScalars {
        let v = scalar.value
        if v <= 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
          return false
        }
      }
      let lowered = urlString.lowercasedASCII()
      return lowered.hasPrefix("https://")
        || lowered.hasPrefix("http://")
        || lowered.hasPrefix("mailto:")
    }

    /// Opens an external `http`/`https`/`mailto` URL via `NSWorkspace.shared`.
    @discardableResult
    package static func openURL(_ urlString: String) -> Bool {
      guard validateExternalURL(urlString), let url = URL(string: urlString) else {
        return false
      }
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
