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
    setFrame(frame, animated: false)
  }

  // Native sizing and key-window transitions synchronously notify observers. Lease the
  // handles instead of holding the state mutex across those reentrant platform calls.
  package func setFrame(_ frame: LayoutRect, animated: Bool) {
    guard let lease = beginEventPump() else { return }
    defer { endEventPump() }
    var target = WindowFrame(frame).layoutRect
    target.width = min(max(target.width, 1), 16_384)
    target.height = min(max(target.height, 1), 16_384)
    var appliedMac = false
    #if os(macOS)
      if let nsWindow = lease.nsWindow {
        appliedMac = MacOverlayPanel.setFrame(target, animated: animated, on: nsWindow)
        if appliedMac, let content = MacWindowChrome.contentSize(of: nsWindow) {
          target.width = content.x
          target.height = content.y
        }
      }
    #endif
    if !appliedMac {
      _ = lease.driver.setWindowPosition(
        for: lease.window, x: Self.clampToInt32(target.x), y: Self.clampToInt32(target.y))
      _ = lease.driver.setWindowSize(
        for: lease.window, width: Self.clampToInt32(target.width),
        height: Self.clampToInt32(target.height))
    }
    let shouldWake = state.withLock { current in
      guard !current.closeRequested else { return false }
      current.windowState.frameOrigin = target.origin
      guard current.windowState.viewport != target.size else { return false }
      current.windowState.width = target.width
      current.windowState.height = target.height
      current.windowState.needsRedraw = true
      current.syntheticQueue.append(.resize(width: target.width, height: target.height))
      return true
    }
    if shouldWake { wakeShared.wake() }
  }

  /// Shows or hides the window without destroying its swapchain surface.
  package func setVisible(_ visible: Bool) {
    guard let lease = beginEventPump() else { return }
    defer { endEventPump() }
    var appliedMac = false
    #if os(macOS)
      if let nsWindow = lease.nsWindow {
        let overlay = windowState.overlaySpec
        appliedMac = MacOverlayPanel.setVisible(
          visible, nonActivating: overlay?.nonActivating ?? false,
          canBecomeKey: overlay?.canBecomeKey ?? true, on: nsWindow
        )
      }
    #endif
    if !appliedMac {
      if visible {
        lease.driver.showWindow(lease.window)
      } else {
        lease.driver.hideWindow(lease.window)
      }
    }
    publishVisibility(visible)
  }

  internal func publishVisibility(_ visible: Bool) {
    let shouldWake = state.withLock { current in
      guard !current.closeRequested else { return false }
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
      current.fade.send(.cancel)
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
