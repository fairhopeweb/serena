#if os(macOS)
  internal import AppKit
  internal import SerenaHostSPI

  extension NativeMenuRole {
    /// Return a selector whose target is resolved by AppKit at invocation time.
    @MainActor
    var responderAction: Selector? {
      switch self {
      case .about: #selector(NSApplication.orderFrontStandardAboutPanel(_:))
      case .hide: #selector(NSApplication.hide(_:))
      case .hideOthers: #selector(NSApplication.hideOtherApplications(_:))
      case .showAll: #selector(NSApplication.unhideAllApplications(_:))
      case .quit: #selector(NSApplication.terminate(_:))
      case .close: #selector(NSWindow.performClose(_:))
      case .fullScreen: #selector(NSWindow.toggleFullScreen(_:))
      case .minimize: #selector(NSWindow.performMiniaturize(_:))
      case .zoom: #selector(NSWindow.performZoom(_:))
      case .bringAllToFront: #selector(NSApplication.arrangeInFront(_:))
      case .showHelp: #selector(NSApplication.showHelp(_:))
      case .windowsMenu, .helpMenu, .services, .settings: nil
      case .undo, .redo, .copy, .cut, .paste, .selectAll: nil
      }
    }

    /// Native editors get the first opportunity to handle these. SDL's canvas uses
    /// the window's Serena input channel when there is no native text responder.
    @MainActor
    var editingAction: Selector? {
      switch self {
      case .undo: NSSelectorFromString("undo:")
      case .redo: NSSelectorFromString("redo:")
      case .cut: #selector(NSText.cut(_:))
      case .copy: #selector(NSText.copy(_:))
      case .paste: #selector(NSText.paste(_:))
      case .selectAll: #selector(NSText.selectAll(_:))
      default: nil
      }
    }
  }
#endif
