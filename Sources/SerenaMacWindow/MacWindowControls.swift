#if os(macOS)
  internal import AppKit
  package import SerenaCore
  package import SerenaHostSPI
  private import SerenaLayout

  extension MacOverlayPanel {
    internal static func behavior(_ flags: OverlayCollectionBehavior)
      -> NSWindow.CollectionBehavior
    {
      var behavior: NSWindow.CollectionBehavior = []
      if flags.contains(.canJoinAllSpaces) {
        behavior.insert(.canJoinAllSpaces)
      } else if flags.contains(.moveToActiveSpace) {
        behavior.insert(.moveToActiveSpace)
      }
      if flags.contains(.fullScreenAuxiliary) { behavior.insert(.fullScreenAuxiliary) }
      if flags.contains(.stationary) {
        behavior.insert(.stationary)
      } else if flags.contains(.transient) {
        behavior.insert(.transient)
      }
      if flags.contains(.ignoresCycle) { behavior.insert(.ignoresCycle) }
      return behavior
    }

    package static func setAlpha(_ alpha: Float, on handle: NativeSurfaceHandle) {
      _ = MacThread0Trampoline.runIfMainThread {
        guard let window = MacThread0Trampoline.checkedNSWindow(from: handle) else { return }
        window.alphaValue = alpha.isFinite ? CGFloat(min(max(alpha, 0), 1)) : 1
      }
    }

    package static func setParentWindow(
      _ parent: NativeSurfaceHandle?, on child: NativeSurfaceHandle
    ) {
      _ = MacThread0Trampoline.runIfMainThread {
        guard let panel = MacThread0Trampoline.checkedNSWindow(from: child) else { return }
        let owner = parent.flatMap { MacThread0Trampoline.checkedNSWindow(from: $0) }
        guard panel.parent !== owner else { return }
        var ancestor = owner
        while let candidate = ancestor {
          guard candidate !== panel else { return }
          ancestor = candidate.parent
        }
        panel.parent?.removeChildWindow(panel)
        owner?.addChildWindow(panel, ordered: .above)
      }
    }
  }

  extension MacWindowChrome {
    package static func contentSize(of handle: NativeSurfaceHandle) -> SIMD2<Float>? {
      MacThread0Trampoline.runIfMainThread {
        guard let window = MacThread0Trampoline.checkedNSWindow(from: handle),
          let content = window.contentView
        else { return nil }
        return SIMD2(Float(content.bounds.width), Float(content.bounds.height))
      } ?? nil
    }

    package static func geometry(of handle: NativeSurfaceHandle) -> WindowGeometry? {
      MacThread0Trampoline.runIfMainThread {
        guard let window = MacThread0Trampoline.checkedNSWindow(from: handle) else { return nil }
        let screens = NSScreen.screens
        let height = screens.first?.frame.height ?? 0
        func desktop(_ rect: NSRect) -> LayoutRect {
          LayoutRect(
            x: Float(rect.minX), y: Float(height - rect.maxY),
            width: Float(rect.width), height: Float(rect.height))
        }
        var geometry = WindowGeometry(
          frame: desktop(window.frame), isFullScreen: window.styleMask.contains(.fullScreen),
          isKeyWindow: window.isKeyWindow, hasAttachedSheet: window.attachedSheet != nil)
        if let content = window.contentView {
          let local = content.convert(content.bounds, to: nil)
          geometry.contentOrigin = desktop(window.convertToScreen(local)).origin
        }
        let current = window.screen ?? NSScreen.main ?? screens.first
        let point = NSEvent.mouseLocation
        let pointer = screens.first { $0.frame.contains(point) } ?? current
        if let current { geometry.screenVisibleFrame = desktop(current.visibleFrame) }
        if let pointer {
          geometry.pointerScreenFrame = desktop(pointer.frame)
          geometry.pointerScreenVisibleFrame = desktop(pointer.visibleFrame)
        }
        if !screens.isEmpty {
          geometry.desktopFrame = desktop(screens.reduce(NSRect.null) { $0.union($1.frame) })
        }
        return geometry
      } ?? nil
    }

    package static func bringToFront(
      _ handle: NativeSurfaceHandle, unhide: Bool, deminiaturize: Bool, overlay: OverlaySpec?
    ) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        guard let window = MacThread0Trampoline.checkedNSWindow(from: handle) else { return false }
        let app = NSApplication.shared
        guard unhide || !app.isHidden, deminiaturize || !window.isMiniaturized else {
          return false
        }
        // AppKit can finish unhiding on a later turn. Order the window now so a single
        // bring-to-front request survives an asynchronous activation-policy change.
        if app.isHidden { app.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if overlay?.nonActivating != true { app.activate() }
        MacOverlayPanel.setVisible(
          true, nonActivating: overlay?.nonActivating ?? false,
          canBecomeKey: overlay?.canBecomeKey ?? true, on: handle)
        return window.isVisible && !window.isMiniaturized
      } ?? false
    }

    package static func endEditing(_ handle: NativeSurfaceHandle) {
      _ = MacThread0Trampoline.runIfMainThread {
        guard let window = MacThread0Trampoline.checkedNSWindow(from: handle) else { return }
        window.endEditing(for: nil)
        _ = window.makeFirstResponder(nil)
      }
    }
  }
#endif
