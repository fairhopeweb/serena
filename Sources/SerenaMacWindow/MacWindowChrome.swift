#if os(macOS)
  private import AppKit
  package import SerenaCore
  package import SerenaHostSPI
  package import SerenaLayout

  /// Pure-Swift macOS `NSWindow` chrome, safe-area inset, live-resize, fullscreen, frame autosave,
  /// and `NSScreen` EDR headroom helpers.
  @safe
  package enum MacWindowChrome {
    /// Applies `style` onto `window` while keeping traffic lights and window shadow intact.
    package static func applyTitlebarStyle(
      _ style: TitlebarStyle,
      to window: NativeSurfaceHandle
    ) {
      _ = MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return }
        switch style {
        case .standard:
          win.styleMask.remove(.fullSizeContentView)
          win.titlebarAppearsTransparent = false
          win.titleVisibility = .visible
          win.toolbarStyle = .automatic
        case .unified:
          win.styleMask.insert(.fullSizeContentView)
          win.titlebarAppearsTransparent = true
          win.titleVisibility = .hidden
          win.toolbarStyle = .unified
        case .hiddenTitleBar:
          win.styleMask.insert(.fullSizeContentView)
          win.titlebarAppearsTransparent = true
          win.titleVisibility = .hidden
          win.toolbarStyle = .automatic
        }
      }
    }

    /// Queries real macOS titlebar and traffic-light safe-area insets in logical points, or `nil`
    /// when called off Thread 0 or for an invalid window handle.
    package static func safeAreaInsets(for window: NativeSurfaceHandle) -> EdgeInsets? {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return nil }
        guard win.styleMask.contains(.fullSizeContentView) else {
          return .zero
        }
        let frame = win.frame
        let contentLayout = win.contentLayoutRect
        var topInset = Double(frame.size.height - contentLayout.maxY)
        if topInset <= 0.0 {
          topInset = Double(frame.size.height - contentLayout.size.height)
        }
        let bottomInset = Double(contentLayout.origin.y)
        var leadingInset = 0.0
        var trailingInset = 0.0

        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for buttonType in buttons {
          guard let btn = win.standardWindowButton(buttonType),
            !btn.isHidden,
            unsafe btn.window === win
          else {
            continue
          }
          let btnRect = btn.convert(btn.bounds, to: nil)
          guard btnRect.size.width > 0.0 && btnRect.size.height > 0.0 else { continue }
          let btnBottom = Double(frame.size.height - btnRect.minY)
          if btnBottom > topInset { topInset = btnBottom }
          if btnRect.minX > frame.size.width * 0.5 {
            let rightSpan = Double(frame.size.width - btnRect.minX)
            if rightSpan > trailingInset { trailingInset = rightSpan }
          } else {
            let leftSpan = Double(btnRect.maxX)
            if leftSpan > leadingInset { leadingInset = leftSpan }
          }
        }
        return EdgeInsets(
          top: sanitizeInset(topInset),
          leading: sanitizeInset(leadingInset),
          bottom: sanitizeInset(bottomInset),
          trailing: sanitizeInset(trailingInset)
        )
      } ?? nil
    }

    /// Returns whether `window` is currently inside a macOS interactive live-resize tracking loop.
    package static func isInLiveResize(window: NativeSurfaceHandle) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return false }
        return win.inLiveResize
      } ?? false
    }

    /// Configures the `NSWindow` frame autosave name on Thread 0.
    @discardableResult
    package static func setFrameAutosaveName(
      _ name: String,
      on window: NativeSurfaceHandle
    ) -> Bool {
      guard !name.utf8.contains(0) else { return false }
      return MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return false }
        if name.isEmpty {
          _ = win.setFrameAutosaveName("")
          return true
        }
        return win.setFrameAutosaveName(name)
      } ?? false
    }

    /// Toggles native macOS fullscreen on `window`.
    @discardableResult
    package static func toggleFullScreen(on window: NativeSurfaceHandle) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return false }
        win.toggleFullScreen(nil)
        return true
      } ?? false
    }

    /// Returns whether `window` is currently in native macOS fullscreen mode.
    package static func isFullScreen(window: NativeSurfaceHandle) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return false }
        return win.styleMask.contains(.fullScreen)
      } ?? false
    }

    /// Queries the current EDR headroom (`>= 1.0`) for `window`'s screen or the main screen.
    package static func queryEDRHeadroom(for window: NativeSurfaceHandle? = nil) -> Float {
      MacThread0Trampoline.runIfMainThread {
        let winScreen: NSScreen? = window.flatMap {
          MacThread0Trampoline.checkedNSWindow(from: $0)?.screen
        }
        guard let screen = winScreen ?? NSScreen.main ?? NSScreen.screens.first else {
          return 1.0
        }
        let raw = screen.maximumExtendedDynamicRangeColorComponentValue
        return (raw.isFinite && raw >= 1.0) ? Float(raw) : 1.0
      } ?? 1.0
    }

    /// Verifies that non-`NSWindow` Objective-C pointers are defensively rejected on Thread 0.
    package static func verifyNonWindowSafety() -> Bool {
      MacThread0Trampoline.runIfMainThread {
        let obj = NSObject()
        let bad = MacThread0Trampoline.passUnretainedHandle(obj)
        applyTitlebarStyle(.unified, to: bad)
        let insets = safeAreaInsets(for: bad)
        let live = isInLiveResize(window: bad)
        let autosave = setFrameAutosaveName("test", on: bad)
        let toggle = toggleFullScreen(on: bad)
        let full = isFullScreen(window: bad)
        return withExtendedLifetime(obj) {
          insets == nil && !live && !autosave && !toggle && !full
        }
      } ?? false
    }

    private static func sanitizeInset(_ value: Double) -> Float {
      (value.isFinite && value > 0.0) ? Float(value) : 0.0
    }
  }
#endif
