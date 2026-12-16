#if os(macOS)
  private import AppKit
  package import SerenaCore
  package import SerenaHostSPI

  /// Window-specific registrations have the same lifetime as the SDL window. Never
  /// cache AppKit's container or buttons across a fullscreen or screen transition.
  @MainActor
  package final class MacTrafficLights {
    private weak var window: NSWindow?
    private let offset: SIMD2<Float>
    private var observers: [any NSObjectProtocol] = []
    private var spacing: [NSWindow.ButtonType: CGFloat] = [:]

    package nonisolated static func install(
      _ chrome: WindowChrome, on handle: NativeSurfaceHandle
    ) -> MacTrafficLights? {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: handle) else { return nil }
        win.titlebarSeparatorStyle = chrome.separator == .none ? .none : .automatic
        guard let offset = chrome.trafficLightOffset, offset.x.isFinite, offset.y.isFinite
        else { return nil }
        return MacTrafficLights(window: win, offset: offset)
      } ?? nil
    }

    private init(window: NSWindow, offset: SIMD2<Float>) {
      self.window = window
      self.offset = offset
      for name in [
        // AppKit can lay out the titlebar after key acquisition without resizing the window.
        NSWindow.didUpdateNotification,
        NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
        NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
        NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
        NSWindow.didDeminiaturizeNotification, NSWindow.didChangeScreenNotification,
        NSWindow.didChangeBackingPropertiesNotification, NSWindow.willCloseNotification,
      ] {
        let token = NotificationCenter.default.addObserver(
          forName: name, object: window, queue: nil
        ) { [weak self] _ in
          MacThread0Trampoline.performOnMainThread { [weak self] in
            if name == NSWindow.willCloseNotification {
              self?.remove()
            } else {
              self?.apply()
            }
          }
        }
        observers.append(token)
      }
      apply()
    }

    package nonisolated func invalidate() {
      MacThread0Trampoline.performOnMainThread { self.remove() }
    }

    isolated deinit { remove() }

    private func remove() {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
      observers.removeAll()
      window = nil
    }

    private func apply() {
      guard let window, !window.styleMask.contains(.fullScreen),
        let close = window.standardWindowButton(.closeButton),
        let row = unsafe close.superview, let container = unsafe row.superview
      else { return }
      let height = window.frame.height
      let y = min(max(CGFloat(offset.y), 0), max(0, height - close.frame.height))
      let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
      let first = close.convert(close.bounds, to: nil)
      var span = first.width
      for type in types {
        guard let button = window.standardWindowButton(type) else { continue }
        let buttonFrame = button.convert(button.bounds, to: nil)
        if spacing[type] == nil { spacing[type] = buttonFrame.minX - first.minX }
        span = max(span, (spacing[type] ?? 0) + buttonFrame.width)
      }
      let x = min(max(CGFloat(offset.x), 0), max(0, window.frame.width - span))
      let desiredHeight = min(height, close.frame.height + 2 * y)
      if container.frame.height < desiredHeight {
        var frame = container.frame
        if unsafe container.superview?.isFlipped != true {
          frame.origin.y = frame.maxY - desiredHeight
        }
        frame.size.height = desiredHeight
        container.frame = frame
      }

      // Position relative to the window so repeated notifications never accumulate offsets.
      for buttonType in types {
        guard let button = window.standardWindowButton(buttonType),
          let parent = unsafe button.superview
        else { continue }
        let current = button.convert(button.bounds, to: nil)
        let dx = x + (spacing[buttonType] ?? 0) - current.minX
        let dy = height - y - current.maxY
        // A settled window update must leave AppKit's layout and display state untouched.
        guard dx != 0 || dy != 0 else { continue }
        var origin = button.frame.origin
        origin.x += dx
        origin.y += parent.isFlipped ? -dy : dy
        button.setFrameOrigin(origin)
      }
    }
  }
#endif
