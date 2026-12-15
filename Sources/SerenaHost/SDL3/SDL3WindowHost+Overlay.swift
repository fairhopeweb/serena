private import SerenaCore
package import SerenaHostSPI
package import SerenaLayout
import Synchronization

#if os(macOS)
  internal import SerenaMacWindow
#endif

extension SDL3WindowHost {
  /// Atomically updates logical window position and size.
  package func setFrame(_ frame: LayoutRect) {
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
      #if os(macOS)
        if let nsWindow = current.nsWindow {
          appliedMac = MacOverlayPanel.setFrame(
            LayoutRect(x: sanitized.x, y: sanitized.y, width: w, height: h),
            on: nsWindow
          )
        }
      #endif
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
  package func setVisible(_ visible: Bool) {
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
      #if os(macOS)
        let overlay = current.windowState.overlaySpec
        if let nsWindow = current.nsWindow {
          appliedMac = MacOverlayPanel.setVisible(
            visible, nonActivating: overlay?.nonActivating ?? false,
            canBecomeKey: overlay?.canBecomeKey ?? true, on: nsWindow
          )
        }
      #endif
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
  package func setInputRegions(_ regions: [LayoutRect]) {
    let sanitized = InputRegionRects(regions)
    let macUpdate = state.withLock {
      current -> (NativeSurfaceHandle, Bool, (any MacInputRegionHandle)?)? in
      guard current.windowState.isOpen, !current.closeRequested else { return nil }
      current.inputRegions = sanitized
      guard let nsWindow = current.nsWindow else { return nil }
      let passThrough = current.windowState.overlaySpec?.passThroughPointer ?? false
      return (nsWindow, passThrough, current.macInputRegionHandle)
    }
    #if os(macOS)
      if let (nsWindow, passThrough, existing) = macUpdate {
        let updated = MacOverlayPanel.setInputRegions(
          sanitized,
          passThroughDefault: passThrough,
          existing: existing,
          on: nsWindow
        )
        let orphaned: (any MacInputRegionHandle)? = state.withLock { current in
          guard current.windowState.isOpen, !current.closeRequested else { return updated }
          current.macInputRegionHandle = updated
          return nil
        }
        orphaned?.invalidate()
      }
    #else
      _ = macUpdate
    #endif
  }

  /// Applies floating overlay & non-activating panel settings live.
  package func setOverlaySpec(_ spec: OverlaySpec) {
    let macUpdate = state.withLock {
      current -> (NativeSurfaceHandle, InputRegionRects, (any MacInputRegionHandle)?)? in
      guard current.windowState.isOpen, !current.closeRequested else { return nil }
      current.windowState.overlaySpec = spec
      guard let nsWindow = current.nsWindow else { return nil }
      return (nsWindow, current.inputRegions, current.macInputRegionHandle)
    }
    #if os(macOS)
      if let (nsWindow, regions, existing) = macUpdate {
        _ = MacOverlayPanel.configureOverlay(spec, on: nsWindow)
        let updated = MacOverlayPanel.setInputRegions(
          regions,
          passThroughDefault: spec.passThroughPointer,
          existing: existing,
          on: nsWindow
        )
        let orphaned: (any MacInputRegionHandle)? = state.withLock { current in
          guard current.windowState.isOpen, !current.closeRequested else { return updated }
          current.macInputRegionHandle = updated
          return nil
        }
        orphaned?.invalidate()
      }
    #else
      _ = macUpdate
    #endif
  }

  #if os(macOS)
    package func scheduleWindowUpdate(
      _ update: @escaping @Sendable (SDL3WindowHost) -> Void
    ) {
      MacThread0Trampoline.performOnMainThread { [weak self] in
        if let self, self.windowState.isOpen { update(self) }
      }
    }
  #endif

  /// Configures native behind-window blur / glass material behind the swapchain layer.
  package func setBehindWindowMaterial(
    _ material: BehindWindowMaterial, cornerRadius: Float, mask: BackdropMask?, transparent: Bool
  ) -> Bool {
    let safeR = cornerRadius.isFinite ? max(cornerRadius, 0.0) : 0.0
    let nsWindow = state.withLock { current -> NativeSurfaceHandle? in
      guard current.windowState.isOpen, !current.closeRequested else { return nil }
      if var spec = current.windowState.overlaySpec {
        spec.behindWindowMaterial = material
        spec.cornerRadius = safeR
        current.windowState.overlaySpec = spec
      }
      return current.nsWindow
    }
    #if os(macOS)
      if let nsWindow {
        return MacOverlayPanel.setBehindWindowMaterial(
          material, cornerRadius: safeR, mask: mask, transparent: transparent, on: nsWindow)
      }
    #else
      _ = nsWindow
    #endif
    return false
  }

  /// Returns the current logical window frame in top-left desktop coordinates.
  package func windowFrame() -> LayoutRect {
    state.withLock { current in
      guard current.windowState.isOpen, !current.closeRequested else {
        return current.windowState.frame
      }
      #if os(macOS)
        if let nsWindow = current.nsWindow, let macFrame = MacOverlayPanel.getFrame(of: nsWindow) {
          current.windowState.frameOrigin = SIMD2(macFrame.x, macFrame.y)
          return macFrame
        }
      #endif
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
  package func setFrameAutosaveName(_ name: String) {
    let nsWindow = state.withLock { current -> NativeSurfaceHandle? in
      guard current.windowState.isOpen, !current.closeRequested else { return nil }
      current.windowState.frameAutosaveName = name.isEmpty ? nil : name
      return current.nsWindow
    }
    #if os(macOS)
      if let nsWindow {
        _ = MacWindowChrome.setFrameAutosaveName(name, on: nsWindow)
      }
    #else
      _ = nsWindow
    #endif
  }

  /// Toggles native fullscreen via `SerenaMacWindow` on macOS or SDL3 fullscreen flag elsewhere.
  package func toggleFullScreen() {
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
    #if os(macOS)
      if let macHandle {
        _ = MacWindowChrome.toggleFullScreen(on: macHandle)
        let isFS = MacWindowChrome.isFullScreen(window: macHandle)
        state.withLock { current in
          if current.windowState.isOpen && !current.closeRequested {
            current.windowState.isFullScreen = isFS
          }
        }
      }
    #else
      _ = macHandle
    #endif
  }

  /// Returns whether this window is currently in native fullscreen mode.
  package var isFullScreen: Bool {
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
    #if os(macOS)
      if let nsWindow = snapshot.nsWindow {
        return MacWindowChrome.isFullScreen(window: nsWindow)
      }
    #endif
    return snapshot.fallback
  }
}
