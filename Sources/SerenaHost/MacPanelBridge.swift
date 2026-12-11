package import SerenaCore
package import SerenaLayout

#if os(macOS) && canImport(CSerenaMacDesktop)
  internal import CSerenaMacDesktop
#endif

/// `@safe` pure-Swift leaf wrapping `CSerenaMacDesktop` overlay panel, atomic frame, regional
/// click-through, behind-window material, and accessory policy helpers.
@safe
package enum MacPanelBridge {
  #if os(macOS) && canImport(CSerenaMacDesktop)
    package static func mapLevel(_ level: OverlayWindowLevel) -> UInt8 {
      switch level {
      case .floating: return UInt8(SERENA_MAC_LEVEL_FLOATING)
      case .status: return UInt8(SERENA_MAC_LEVEL_STATUS)
      case .overlay: return UInt8(SERENA_MAC_LEVEL_OVERLAY)
      }
    }

    package static func mapMaterial(_ material: BehindWindowMaterial) -> UInt8 {
      switch material {
      case .none: return UInt8(SERENA_MAC_MATERIAL_NONE)
      case .sidebar: return UInt8(SERENA_MAC_MATERIAL_SIDEBAR)
      case .hudWindow: return UInt8(SERENA_MAC_MATERIAL_HUD_WINDOW)
      case .popover: return UInt8(SERENA_MAC_MATERIAL_POPOVER)
      case .menu: return UInt8(SERENA_MAC_MATERIAL_MENU)
      case .glass: return UInt8(SERENA_MAC_MATERIAL_GLASS)
      }
    }
  #endif

  /// Creates a native non-activating `NSPanel` subclass with a `CAMetalLayer`-backed content view.
  package static func createNativePanel(
    frame: LayoutRect,
    spec: OverlaySpec
  ) -> NativeSurfaceHandle? {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      let raw = unsafe serena_mac_panel_create_native(
        frame.x,
        frame.y,
        frame.width,
        frame.height,
        mapLevel(spec.windowLevel),
        spec.nonActivating ? 1 : 0,
        spec.canBecomeKey ? 1 : 0
      )
      guard let ptr = unsafe raw else { return nil }
      return unsafe NativeSurfaceHandle(ptr)
    #else
      _ = frame
      _ = spec
      return nil
    #endif
  }

  /// Extracts the backing `CAMetalLayer*` from a native panel created via `createNativePanel`.
  package static func metalLayer(for nsWindow: NativeSurfaceHandle) -> NativeSurfaceHandle? {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern),
        let layer = unsafe serena_mac_panel_get_metal_layer(raw)
      else {
        return nil
      }
      return unsafe NativeSurfaceHandle(layer)
    #else
      _ = nsWindow
      return nil
    #endif
  }

  /// Destroys a native panel created via `createNativePanel`.
  package static func destroyNativePanel(_ nsWindow: NativeSurfaceHandle) {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return
      }
      unsafe serena_mac_panel_destroy_native(raw)
    #else
      _ = nsWindow
    #endif
  }

  /// Applies floating overlay & non-activating panel settings onto a macOS `NSWindow`.
  @discardableResult
  package static func configureOverlay(
    _ spec: OverlaySpec,
    on nsWindow: NativeSurfaceHandle
  ) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return false
      }
      let ok = unsafe serena_mac_panel_configure_overlay(
        raw,
        mapLevel(spec.windowLevel),
        spec.nonActivating ? 1 : 0,
        spec.passThroughPointer ? 1 : 0,
        spec.canBecomeKey ? 1 : 0,
        spec.cornerRadius
      )
      if spec.behindWindowMaterial != .none {
        _ = setBehindWindowMaterial(
          spec.behindWindowMaterial, cornerRadius: spec.cornerRadius, on: nsWindow
        )
      }
      return ok != 0
    #else
      _ = spec
      _ = nsWindow
      return false
    #endif
  }

  /// Atomically updates position & size of `nsWindow` inside a disabled-action `CATransaction`.
  @discardableResult
  package static func setFrame(_ frame: LayoutRect, on nsWindow: NativeSurfaceHandle) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return false
      }
      return unsafe serena_mac_panel_set_frame(raw, frame.x, frame.y, frame.width, frame.height)
        != 0
    #else
      _ = frame
      _ = nsWindow
      return false
    #endif
  }

  /// Reads the current window frame in logical top-left desktop coordinates.
  package static func getFrame(of nsWindow: NativeSurfaceHandle) -> LayoutRect? {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return nil
      }
      var rect = SerenaMacRect(x: 0, y: 0, width: 0, height: 0)
      guard unsafe serena_mac_panel_get_frame(raw, &rect) != 0 else { return nil }
      return LayoutRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    #else
      _ = nsWindow
      return nil
    #endif
  }

  /// Shows or hides `nsWindow` without destroying its backing swapchain.
  @discardableResult
  package static func setVisible(
    _ visible: Bool,
    nonActivating: Bool,
    on nsWindow: NativeSurfaceHandle
  ) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return false
      }
      return unsafe serena_mac_panel_set_visible(raw, visible ? 1 : 0, nonActivating ? 1 : 0) != 0
    #else
      _ = visible
      _ = nonActivating
      _ = nsWindow
      return false
    #endif
  }

  /// Updates regional click-through interactive rectangles and returns the retained monitor handle
  /// bit pattern (`0` if cleared).
  package static func setInputRegions(
    _ regions: InputRegionRects,
    passThroughDefault: Bool,
    existingMonitorBits: UInt,
    on nsWindow: NativeSurfaceHandle
  ) -> UInt {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        let rawWin = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return existingMonitorBits
      }
      let existingPtr = unsafe UnsafeMutableRawPointer(bitPattern: existingMonitorBits)
      if regions.isEmpty {
        let updated = unsafe serena_mac_panel_set_input_regions(
          rawWin, existingPtr, nil, 0, passThroughDefault ? 1 : 0
        )
        return unsafe updated.map { UInt(bitPattern: $0) } ?? 0
      }
      let cRects = regions.rects.map {
        SerenaMacRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
      }
      let updated: UnsafeMutableRawPointer? = cRects.withUnsafeBufferPointer { buf in
        unsafe serena_mac_panel_set_input_regions(
          rawWin,
          existingPtr,
          buf.baseAddress,
          buf.count,
          passThroughDefault ? 1 : 0
        )
      }
      return unsafe updated.map { UInt(bitPattern: $0) } ?? 0
    #else
      _ = regions
      _ = passThroughDefault
      _ = existingMonitorBits
      _ = nsWindow
      return 0
    #endif
  }

  /// Destroys an active regional click-through monitor handle.
  package static func destroyInputRegions(monitorBits: UInt) {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard monitorBits != 0,
        let ptr = unsafe UnsafeMutableRawPointer(bitPattern: monitorBits)
      else {
        return
      }
      unsafe serena_mac_panel_destroy_input_regions(ptr)
    #else
      _ = monitorBits
    #endif
  }

  /// Installs or removes a behind-window `NSVisualEffectView` / `NSGlassEffectView` backdrop.
  @discardableResult
  package static func setBehindWindowMaterial(
    _ material: BehindWindowMaterial,
    cornerRadius: Float,
    on nsWindow: NativeSurfaceHandle
  ) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return false
      }
      let safeR = cornerRadius.isFinite ? max(cornerRadius, 0.0) : 0.0
      return unsafe serena_mac_panel_set_behind_window_material(raw, mapMaterial(material), safeR)
        != 0
    #else
      _ = material
      _ = cornerRadius
      _ = nsWindow
      return false
    #endif
  }

  /// Switches the macOS application between accessory (no Dock icon) and regular activation policy.
  @discardableResult
  package static func setAccessoryPolicy(_ accessory: Bool) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return serena_mac_app_set_accessory_policy(accessory ? 1 : 0) != 0
    #else
      _ = accessory
      return false
    #endif
  }

  /// Pumps the macOS main RunLoop/NSApplication event queue in windowless daemon mode without CPU
  /// spin, returning `true` when woken by an event or `wakeAppRunLoop()`.
  @discardableResult
  package static func waitAppEvents(timeoutMilliseconds: Int32) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return serena_mac_app_wait_events(timeoutMilliseconds) != 0
    #else
      _ = timeoutMilliseconds
      return false
    #endif
  }

  /// Wakes the macOS main RunLoop cleanly from any thread.
  package static func wakeAppRunLoop() {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      serena_mac_app_wake_runloop()
    #endif
  }
}

extension MacPanelBridge {
  /// Verifies backdrop view z-ordering below the Metal host view and `becomesKeyOnlyIfNeeded`.
  package static func verifyPanelLayoutState(
    on nsWindow: NativeSurfaceHandle,
    expectBackdropBelowMetal: Bool,
    expectBecomesKeyOnlyIfNeeded: Bool
  ) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return false
      }
      return unsafe serena_mac_panel_verify_layout_state(
        raw,
        expectBackdropBelowMetal ? 1 : 0,
        expectBecomesKeyOnlyIfNeeded ? 1 : 0
      ) != 0
    #else
      _ = nsWindow
      _ = expectBackdropBelowMetal
      _ = expectBecomesKeyOnlyIfNeeded
      return false
    #endif
  }

  #if os(macOS) && canImport(CSerenaMacDesktop)
    /// Verifies defensive NULL handling across panel, tray, shortcut, and displaylink bridges.
    package static func verifyNullPointerSafety() -> Bool {
      let cfg = serena_mac_panel_configure_overlay(nil, 1, 1, 1, 0, 8.0)
      let frame = serena_mac_panel_set_frame(nil, 0, 0, 100, 100)
      var outRect = SerenaMacRect(x: -1, y: -1, width: -1, height: -1)
      let getF = unsafe serena_mac_panel_get_frame(nil, &outRect)
      let vis = serena_mac_panel_set_visible(nil, 1, 1)
      let mat = serena_mac_panel_set_behind_window_material(nil, 2, 12.0)
      let layer = unsafe serena_mac_panel_get_metal_layer(nil)
      let reg = serena_mac_shortcuts_register_hotkey(nil, 1, 49, 0x0100)
      let unreg = serena_mac_shortcuts_unregister_hotkey(nil, 1)
      let trayUp = serena_mac_tray_update(nil, nil, nil, nil, nil, 0, 0)
      let trayMenu = serena_mac_tray_set_menu(nil, nil, 0)
      let dlStart = serena_mac_displaylink_start(nil)
      let dlStop = serena_mac_displaylink_stop(nil)
      var dlSnap = SerenaMacDisplayLinkSnapshot(
        target_scanout_seconds: -1, fired_at_seconds: -1, nominal_refresh_hz: -1, tick_count: 99
      )
      let dlRead = unsafe serena_mac_displaylink_read_snapshot(nil, &dlSnap)
      serena_mac_panel_destroy_input_regions(nil)
      serena_mac_shortcuts_destroy(nil)
      serena_mac_tray_destroy(nil)
      serena_mac_displaylink_destroy(nil)
      return cfg == 0 && frame == 0 && getF == 0 && vis == 0 && mat == 0
        && (unsafe layer == nil) && reg == 0 && unreg == 0
        && trayUp == 0 && trayMenu == 0 && dlStart == 0 && dlStop == 0 && dlRead == 0
        && outRect.width == 0 && dlSnap.tick_count == 0
    }

    /// Verifies defensive non-`NSWindow` ObjC object rejection on the main thread.
    package static func verifyNonWindowSafety() -> Bool {
      serena_mac_panel_verify_safety() != 0
    }

    /// Verifies main-thread guards reject non-null sentinel handles from background threads.
    package static func verifyOffMainThreadSafety() -> Bool {
      let sentinel = NativeSurfaceHandle(bitPattern: 0x1000)
      let cfg = configureOverlay(.floatingHUD, on: sentinel)
      let setF = setFrame(LayoutRect(x: 10, y: 10, width: 200, height: 100), on: sentinel)
      let getF = getFrame(of: sentinel)
      let vis = setVisible(true, nonActivating: true, on: sentinel)
      let mat = setBehindWindowMaterial(.hudWindow, cornerRadius: 12.0, on: sentinel)
      let created = createNativePanel(
        frame: LayoutRect(x: 0, y: 0, width: 100, height: 100), spec: .floatingHUD
      )
      let tray = unsafe serena_mac_tray_create(nil, nil, nil, nil, 0, 0, nil, nil)
      let shortcuts = unsafe serena_mac_shortcuts_create(nil, nil)
      return !cfg && !setF && getF == nil && !vis && !mat && created == nil
        && (unsafe tray == nil) && (unsafe shortcuts == nil)
    }
  #endif
}
