#if os(macOS)
  import AppKit
  import Darwin
  import SerenaCore
  import SerenaHost
  import SerenaHostSPI
  import SerenaLayout
  import Testing

  @testable import SerenaMacWindow

  @Suite("Cocoa overlay window and chrome", .serialized)
  struct OverlayPanelSpikeTests {
    @Test
    func titlebarLayoutDuringPresentation() async throws {
      try await #require(processExitsWith: .exitCode(42)) {
        _ = alarm(10)
        try await MainActor.run { try Self.checkTitlebarUpdate() }
        exit(42)
      }
    }

    @MainActor
    private static func checkTitlebarUpdate() throws {
      _ = NSApplication.shared
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 440, height: 280),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      window.titlebarAppearsTransparent = true
      window.titleVisibility = .hidden
      var chrome = WindowChrome()
      chrome.trafficLightOffset = SIMD2(16, 19)
      let handle = MacThread0Trampoline.passUnretainedHandle(window)
      let lights = try #require(MacTrafficLights.install(chrome, on: handle))
      let close = try #require(window.standardWindowButton(.closeButton))
      let zoom = try #require(window.standardWindowButton(.zoomButton))
      let spacing =
        zoom.convert(zoom.bounds, to: nil).minX - close.convert(close.bounds, to: nil).minX

      // AppKit can lay out the titlebar after the window is already key, without a resize.
      close.setFrameOrigin(.zero)
      zoom.setFrameOrigin(.zero)
      window.update()
      let button = close.convert(close.bounds, to: nil)
      try #require(abs(button.minX - 16) < 0.5)
      try #require(abs(window.frame.height - button.maxY - 19) < 0.5)
      try #require(abs(zoom.convert(zoom.bounds, to: nil).minX - button.minX - spacing) < 0.5)
      window.update()
      try #require(close.convert(close.bounds, to: nil) == button)
      lights.invalidate()
      close.setFrameOrigin(.zero)
      window.update()
      try #require(close.frame.origin == .zero)
    }

    /// Cocoa's application, SDL event queue and the active video driver are process-wide.
    @Test(.enabled(if: SerenaConfiguration.environmentVariable("SERENA_OVERLAY_SPIKE") == "1"))
    func exerciseCocoa() async throws {
      try await #require(processExitsWith: .exitCode(42)) {
        _ = alarm(10)
        try await MainActor.run {
          try Self.nativePanel()
          try Self.independentDesktopPanel()
          try Self.persistentTrafficLights()
        }
        exit(42)
      }
    }

    @MainActor
    private static func native(_ host: SDL3WindowHost) throws -> NSWindow {
      let handle = try #require(host.nativeWindowHandle)
      return try #require(MacThread0Trampoline.checkedNSWindow(from: handle))
    }

    @MainActor
    private static func nativePanel() throws {
      let owner = try SDL3WindowHost(config: WindowConfig(width: 400, height: 260, visible: false))
      defer { owner.close() }
      let host = try SDL3WindowHost(
        config: WindowConfig(
          width: 220, height: 120, resizable: false, transparent: true, decorations: false,
          visible: false),
        overlaySpec: OverlaySpec(
          windowLevel: .overlay, canBecomeKey: true, hasShadow: false,
          constrainToScreen: false, collectionBehavior: [.canJoinAllSpaces, .ignoresCycle],
          alpha: 0.25))
      defer { host.close() }
      let parent = try native(owner)
      let panel = try #require(try native(host) as? NSPanel)
      try #require(!panel.hasShadow)
      try #require(panel.collectionBehavior == [.canJoinAllSpaces, .ignoresCycle])
      try #require(panel.styleMask.contains(.nonactivatingPanel))
      try #require(panel.canBecomeKey)
      try #require(!panel.isVisible)
      try #require(panel.alphaValue == 0.25)
      _ = try host.extractNativeSurface()
      owner.setVisible(true)
      host.setParentWindow(owner)
      host.setVisible(true)
      try #require(panel.parent === parent)
      try #require(parent.childWindows?.contains(panel) == true)
      let frame = host.windowGeometry().pointerScreenFrame
      try #require(frame.width > 0)
      let target = LayoutRect(x: frame.x + 40, y: frame.y - 40, width: 220, height: 120)
      host.setFrame(target, animated: false)
      try #require(host.windowFrame() == target)
      try #require(panel.constrainFrameRect(panel.frame, to: panel.screen) == panel.frame)
      host.setOverlayAlpha(0.75, animated: true)
      var intermediate = false
      let deadline = ContinuousClock.now + .seconds(1)
      while ContinuousClock.now < deadline && panel.alphaValue < 0.75 {
        _ = owner.waitEvents(timeoutMilliseconds: 10)
        _ = host.drainBufferedEvents()
        if panel.alphaValue > 0.25, panel.alphaValue < 0.75 { intermediate = true }
      }
      try #require(intermediate)
      try #require(abs(panel.alphaValue - 0.75) < 0.01)
      host.setOverlayAlpha(0.2, animated: true)
      host.setOverlayAlpha(0.5, animated: false)
      try #require(panel.alphaValue == 0.5)
      _ = owner.pollEvents()
      _ = host.pollEvents()
      NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: panel)
      try #require(host.pollEvents().contains(.focusChange(true)))
      host.setParentWindow(nil)
      try #require(panel.parent == nil)
      try #require(parent.childWindows?.contains(panel) != true)
      NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
      host.setVisible(false)
      let events = host.pollEvents()
      try #require(events.contains(.focusChange(false)))
      host.setParentWindow(owner)
      host.close()
      try #require(parent.childWindows?.contains(panel) != true)
      try #require(!panel.isVisible)
    }

    @MainActor
    private static func independentDesktopPanel() throws {
      let host = try SDL3WindowHost(
        config: WindowConfig(
          width: 220, height: 120, resizable: false, transparent: true, decorations: false,
          visible: false),
        overlaySpec: OverlaySpec(
          passThroughPointer: true, hasShadow: false, constrainToScreen: false,
          collectionBehavior: [.stationary, .ignoresCycle], alpha: 0))
      defer { host.close() }
      let panel = try #require(try native(host) as? NSPanel)
      let geometry = host.windowGeometry()
      let union = NSScreen.screens.reduce(NSRect.null) { $0.union($1.frame) }
      try #require(geometry.desktopFrame.width == Float(union.width))
      try #require(geometry.desktopFrame.height == Float(union.height))
      try #require(geometry.pointerScreenFrame.height >= geometry.pointerScreenVisibleFrame.height)
      host.setFrame(geometry.desktopFrame)
      host.setVisible(true)
      try #require(panel.frame == union)
      try #require(panel.parent == nil)
      try #require(panel.ignoresMouseEvents)
      try #require(!panel.canBecomeKey)
      try #require(!panel.hasShadow)
      try #require(!host.hasAttachedSheet)
      try #require(host.windowGeometry().contentOrigin == geometry.desktopFrame.origin)
    }

    @MainActor
    private static func persistentTrafficLights() throws {
      var config = WindowConfig(
        width: 480, height: 280, titlebarStyle: .hiddenTitleBar, visible: false)
      config.chrome.separator = .none
      config.chrome.trafficLightOffset = SIMD2(20, 18)
      let host = try SDL3WindowHost(config: config)
      defer { host.close() }
      let window = try native(host)
      host.setVisible(true)
      let frame = host.windowGeometry().frame
      host.setFrame(
        LayoutRect(x: frame.x, y: frame.y, width: frame.width + 50, height: frame.height),
        animated: true)
      try #require(window.titlebarSeparatorStyle == .none)
      try #require(host.windowFrame().width == frame.width + 50)
      let close = try #require(window.standardWindowButton(.closeButton))
      let zoom = try #require(window.standardWindowButton(.zoomButton))
      let zoomFrame = zoom.convert(zoom.bounds, to: nil)
      let row = unsafe close.superview
      let container = unsafe row?.superview
      try #require((container?.frame.height ?? 0) >= close.frame.height + 36)
      for name in [
        NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification,
        NSWindow.didChangeScreenNotification, NSWindow.didExitFullScreenNotification,
        NSWindow.didDeminiaturizeNotification,
      ] {
        close.setFrameOrigin(.zero)
        NotificationCenter.default.post(name: name, object: window)
        let button = close.convert(close.bounds, to: nil)
        try #require(abs(button.minX - 20) <= 1)
        let movedZoom = zoom.convert(zoom.bounds, to: nil)
        try #require(abs(movedZoom.minX - zoomFrame.minX) <= 1)
        try #require(abs(movedZoom.maxY - button.maxY) <= 1)
        try #require(abs(window.frame.height - button.maxY - 18) <= 1)
      }
      host.close()
      close.setFrameOrigin(.zero)
      NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: window)
      try #require(close.frame.origin == .zero)
    }
  }
#endif
