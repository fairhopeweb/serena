private import SerenaCore
public import SerenaLayout
import Synchronization

extension SDL3WindowHost {
  /// Atomically updates logical window position and size.
  public func setFrame(_ frame: LayoutRect) {
    let sanitized = WindowFrame(frame)
    let w = max(sanitized.width, 1.0)
    let h = max(sanitized.height, 1.0)
    let shouldWake = state.withLock { current -> Bool in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return false
      }
      var appliedMac = false
      if let nsWindow = current.nsWindow {
        appliedMac = MacPanelBridge.setFrame(
          LayoutRect(x: sanitized.x, y: sanitized.y, width: w, height: h),
          on: nsWindow
        )
      }
      if !appliedMac {
        _ = driver.setWindowPosition(
          for: window,
          x: Self.clampToInt32(sanitized.x),
          y: Self.clampToInt32(sanitized.y)
        )
        _ = driver.setWindowSize(
          for: window,
          width: max(Self.clampToInt32(w), 1),
          height: max(Self.clampToInt32(h), 1)
        )
      }
      let sizeChanged = current.windowState.width != w || current.windowState.height != h
      current.windowState.frameOrigin = SIMD2(sanitized.x, sanitized.y)
      current.windowState.width = w
      current.windowState.height = h
      if sizeChanged {
        current.windowState.needsRedraw = true
        current.syntheticQueue.append(.resize(width: w, height: h))
      }
      return sizeChanged
    }
    if shouldWake {
      wakeShared.wake()
    }
  }

  /// Shows or hides the window without destroying its swapchain surface.
  public func setVisible(_ visible: Bool) {
    let shouldWake = state.withLock { current -> Bool in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        return false
      }
      let nonActivating = current.windowState.overlaySpec?.nonActivating ?? false
      var appliedMac = false
      if let nsWindow = current.nsWindow {
        appliedMac = MacPanelBridge.setVisible(
          visible, nonActivating: nonActivating, on: nsWindow
        )
      }
      if !appliedMac {
        if visible {
          driver.showWindow(window)
        } else {
          driver.hideWindow(window)
        }
      }
      let changed = current.windowState.isVisible != visible
      current.windowState.isVisible = visible
      if visible {
        current.windowState.needsRedraw = true
      }
      return changed && visible
    }
    if shouldWake {
      wakeShared.wake()
    }
  }

  /// Updates regional click-through interactive hit-test rectangles on overlay windows.
  public func setInputRegions(_ regions: [LayoutRect]) {
    let sanitized = InputRegionRects(regions)
    state.withLock { current in
      guard current.windowState.isOpen, !current.closeRequested else { return }
      current.inputRegions = sanitized
      if let nsWindow = current.nsWindow {
        let passThrough = current.windowState.overlaySpec?.passThroughPointer ?? false
        current.macInputRegionMonitorBits = MacPanelBridge.setInputRegions(
          sanitized,
          passThroughDefault: passThrough,
          existingMonitorBits: current.macInputRegionMonitorBits,
          on: nsWindow
        )
      }
    }
  }

  /// Applies floating overlay & non-activating panel settings live.
  public func setOverlaySpec(_ spec: OverlaySpec) {
    state.withLock { current in
      guard current.windowState.isOpen, !current.closeRequested else { return }
      current.windowState.overlaySpec = spec
      if let nsWindow = current.nsWindow {
        _ = MacPanelBridge.configureOverlay(spec, on: nsWindow)
        current.macInputRegionMonitorBits = MacPanelBridge.setInputRegions(
          current.inputRegions,
          passThroughDefault: spec.passThroughPointer,
          existingMonitorBits: current.macInputRegionMonitorBits,
          on: nsWindow
        )
      }
    }
  }

  /// Configures native behind-window blur / glass material behind the swapchain layer.
  public func setBehindWindowMaterial(_ material: BehindWindowMaterial, cornerRadius: Float) {
    let safeR = cornerRadius.isFinite ? max(cornerRadius, 0.0) : 0.0
    state.withLock { current in
      guard current.windowState.isOpen, !current.closeRequested else { return }
      if var spec = current.windowState.overlaySpec {
        spec.behindWindowMaterial = material
        spec.cornerRadius = safeR
        current.windowState.overlaySpec = spec
      }
      if let nsWindow = current.nsWindow {
        _ = MacPanelBridge.setBehindWindowMaterial(material, cornerRadius: safeR, on: nsWindow)
      }
    }
  }

  /// Returns the current logical window frame in top-left desktop coordinates.
  public func windowFrame() -> LayoutRect {
    state.withLock { current in
      guard current.windowState.isOpen, !current.closeRequested else {
        return current.windowState.frame
      }
      if let nsWindow = current.nsWindow, let macFrame = MacPanelBridge.getFrame(of: nsWindow) {
        current.windowState.frameOrigin = SIMD2(macFrame.x, macFrame.y)
        return macFrame
      }
      if let driver = current.driver, let window = current.window,
        let pos = driver.windowPosition(for: window)
      {
        let origin = SIMD2<Float>(Float(pos.x), Float(pos.y))
        current.windowState.frameOrigin = origin
        return LayoutRect(
          x: origin.x,
          y: origin.y,
          width: current.windowState.width,
          height: current.windowState.height
        )
      }
      return current.windowState.frame
    }
  }

  /// Configures the macOS `NSWindow` frame autosave identifier (and records it in `windowState`).
  public func setFrameAutosaveName(_ name: String) {
    let nsWindow = state.withLock { current -> NativeSurfaceHandle? in
      guard current.windowState.isOpen, !current.closeRequested else { return nil }
      current.windowState.frameAutosaveName = name.isEmpty ? nil : name
      return current.nsWindow
    }
    if let nsWindow {
      _ = MacShellBridge.setWindowFrameAutosaveName(name, on: nsWindow)
    }
  }

  /// Toggles native fullscreen via `CSerenaMacDesktop` on macOS or SDL3 fullscreen flag elsewhere.
  public func toggleFullScreen() {
    let macHandle = state.withLock { current -> NativeSurfaceHandle? in
      guard current.windowState.isOpen, !current.closeRequested else { return nil }
      if let nsWindow = current.nsWindow {
        return nsWindow
      }
      let next = !current.windowState.isFullScreen
      if let driver = current.driver, let window = current.window,
        driver.setWindowFullscreen(next, for: window)
      {
        let queried = driver.isWindowFullscreen(for: window)
        current.windowState.isFullScreen = queried || (driver.videoDriverName == "dummy" && next)
      } else {
        current.windowState.isFullScreen = next
      }
      return nil
    }
    if let macHandle {
      _ = MacShellBridge.toggleWindowFullScreen(on: macHandle)
      let isFS = MacShellBridge.isWindowFullScreen(macHandle)
      state.withLock { current in
        if current.windowState.isOpen && !current.closeRequested {
          current.windowState.isFullScreen = isFS
        }
      }
    }
  }

  /// Returns whether this window is currently in native fullscreen mode.
  public var isFullScreen: Bool {
    let snapshot = state.withLock { current -> (nsWindow: NativeSurfaceHandle?, fallback: Bool) in
      guard current.windowState.isOpen, !current.closeRequested else { return (nil, false) }
      if let nsWindow = current.nsWindow {
        return (nsWindow, false)
      }
      if let driver = current.driver, let window = current.window,
        driver.videoDriverName != "dummy"
      {
        return (nil, driver.isWindowFullscreen(for: window))
      }
      return (nil, current.windowState.isFullScreen)
    }
    if let nsWindow = snapshot.nsWindow {
      return MacShellBridge.isWindowFullScreen(nsWindow)
    }
    return snapshot.fallback
  }
}
