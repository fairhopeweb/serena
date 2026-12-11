#if os(macOS)
  private import AppKit
  private import QuartzCore
  package import SerenaCore
  package import SerenaHostSPI
  package import SerenaLayout
  private import Synchronization

  // MARK: - Native Overlay Panel Subclasses

  @MainActor
  private final class SerenaOverlayPanel: NSPanel {
    var serenaCanBecomeKey: Bool = false

    override var canBecomeKey: Bool { serenaCanBecomeKey }
    override var canBecomeMain: Bool { false }
  }

  @MainActor
  private final class SerenaMetalHostView: NSView {
    override func makeBackingLayer() -> CALayer {
      CAMetalLayer()
    }
  }

  /// `@safe` lazily installed `CFRunLoopSource` registered in both `.defaultMode` (for real
  /// windowless daemon loops) and a private re-entrant wait mode (so nested calls inside an active
  /// `CFMainExecutor` runloop wake cleanly without polluting `kCFRunLoopDefaultMode`).
  @safe
  private final class MainRunLoopWakeSource: Sendable {
    static let reentrantMode = CFRunLoopMode("com.serena.daemonWait" as CFString)

    private let sourceMutex = Mutex<CFRunLoopSource?>(nil)

    func ensureInstalled() {
      sourceMutex.withLock { current in
        guard current == nil else { return }
        var context = unsafe CFRunLoopSourceContext()
        unsafe context.version = 0
        unsafe context.perform = { _ in }
        guard let created = unsafe CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context) else {
          return
        }
        let mainLoop = CFRunLoopGetMain()
        CFRunLoopAddSource(mainLoop, created, CFRunLoopMode.defaultMode)
        CFRunLoopAddSource(mainLoop, created, Self.reentrantMode)
        current = created
      }
    }

    func signalAndWake() {
      sourceMutex.withLock { current in
        if let src = current {
          CFRunLoopSourceSignal(src)
        }
      }
      if let mainLoop = CFRunLoopGetMain() {
        CFRunLoopWakeUp(mainLoop)
      }
    }
  }

  // MARK: - Overlay Panel, Atomic Frame, Behind-Window Material, & Daemon RunLoop

  /// Pure-Swift macOS floating overlay panel, atomic `CATransaction` frame positioning, typed
  /// `NSGlassEffectView` / `NSVisualEffectView` backdrop, and daemon RunLoop helpers.
  @safe
  package enum MacOverlayPanel {
    private static let backdropViewID = NSUserInterfaceItemIdentifier(
      "com.serena.behindWindowMaterial"
    )
    private static let metalHostViewID = NSUserInterfaceItemIdentifier(
      "com.serena.metalHostView"
    )
    private static let runLoopWoken = Atomic<Bool>(false)
    private static let mainWakeSource = MainRunLoopWakeSource()

    /// Creates a native non-activating `NSPanel` subclass with a `CAMetalLayer`-backed view.
    package static func createNativePanel(
      frame: LayoutRect,
      spec: OverlaySpec
    ) -> NativeSurfaceHandle? {
      guard frame.x.isFinite, frame.y.isFinite, frame.width.isFinite, frame.height.isFinite,
        frame.width >= 1.0, frame.height >= 1.0
      else {
        return nil
      }
      return MacThread0Trampoline.runIfMainThread {
        let screenH = primaryScreenHeight()
        let nsY =
          (screenH > 0.0)
          ? (screenH - (CGFloat(frame.y) + CGFloat(frame.height)))
          : CGFloat(frame.y)
        let nsRect = NSRect(
          x: CGFloat(frame.x),
          y: nsY,
          width: CGFloat(frame.width),
          height: CGFloat(frame.height)
        )
        var mask: NSWindow.StyleMask = [.borderless]
        if spec.nonActivating { mask.insert(.nonactivatingPanel) }
        let panel = SerenaOverlayPanel(
          contentRect: nsRect,
          styleMask: mask,
          backing: .buffered,
          defer: false
        )
        panel.serenaCanBecomeKey = spec.canBecomeKey
        panel.isReleasedWhenClosed = false
        let bounds = NSRect(x: 0, y: 0, width: CGFloat(frame.width), height: CGFloat(frame.height))
        let container = NSView(frame: bounds)
        container.wantsLayer = true
        container.autoresizingMask = [.width, .height]
        let metalView = SerenaMetalHostView(frame: bounds)
        metalView.identifier = metalHostViewID
        metalView.wantsLayer = true
        metalView.autoresizingMask = [.width, .height]
        container.addSubview(metalView)
        panel.contentView = container
        let handle = MacThread0Trampoline.passRetainedWindow(panel)
        _ = configureOverlay(spec, on: handle)
        return handle
      } ?? nil
    }

    /// Extracts the backing `CAMetalLayer` handle from a panel or Cocoa window.
    package static func metalLayer(for window: NativeSurfaceHandle) -> NativeSurfaceHandle? {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window),
          let cv = win.contentView
        else {
          return nil
        }
        if let metalView = findMetalSubview(in: cv) {
          if !metalView.wantsLayer { metalView.wantsLayer = true }
          if let metalLayer = metalView.layer as? CAMetalLayer {
            return MacThread0Trampoline.passUnretainedHandle(metalLayer)
          }
        }
        if !cv.wantsLayer { cv.wantsLayer = true }
        if let rootMetal = cv.layer as? CAMetalLayer {
          return MacThread0Trampoline.passUnretainedHandle(rootMetal)
        }
        return nil
      } ?? nil
    }

    /// Closes and releases a panel created via `createNativePanel`.
    package static func destroyNativePanel(_ window: NativeSurfaceHandle) {
      _ = MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return }
        win.orderOut(nil)
        win.close()
        MacThread0Trampoline.releaseRetainedWindow(window)
      }
    }

    /// Applies floating overlay & non-activating panel settings onto a macOS `NSWindow`.
    @discardableResult
    package static func configureOverlay(
      _ spec: OverlaySpec,
      on window: NativeSurfaceHandle
    ) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return false }
        win.level = mapWindowLevel(spec.windowLevel)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.hidesOnDeactivate = false
        win.animationBehavior = .none
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        win.ignoresMouseEvents = spec.passThroughPointer
        if let panel = win as? NSPanel {
          panel.isFloatingPanel = true
          panel.becomesKeyOnlyIfNeeded = !spec.canBecomeKey
          if spec.nonActivating {
            panel.styleMask.insert(.nonactivatingPanel)
          } else {
            panel.styleMask.remove(.nonactivatingPanel)
          }
        }
        if let serenaPanel = win as? SerenaOverlayPanel {
          serenaPanel.serenaCanBecomeKey = spec.canBecomeKey
        }
        if let cv = win.contentView {
          cv.wantsLayer = true
          if let layer = cv.layer {
            let safeR =
              (spec.cornerRadius.isFinite && spec.cornerRadius > 0.0)
              ? CGFloat(spec.cornerRadius) : 0.0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.isOpaque = false
            layer.backgroundColor = NSColor.clear.cgColor
            layer.cornerRadius = safeR
            layer.masksToBounds = safeR > 0.0
            CATransaction.commit()
          }
        }
        if spec.behindWindowMaterial != .none {
          _ = setBehindWindowMaterial(
            spec.behindWindowMaterial, cornerRadius: spec.cornerRadius, on: window
          )
        }
        return true
      } ?? false
    }

    /// Atomically updates position & size of `window` inside a disabled-action `CATransaction`.
    @discardableResult
    package static func setFrame(_ frame: LayoutRect, on window: NativeSurfaceHandle) -> Bool {
      guard frame.x.isFinite, frame.y.isFinite, frame.width.isFinite, frame.height.isFinite,
        frame.width >= 1.0, frame.height >= 1.0
      else {
        return false
      }
      return MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return false }
        let screenH = primaryScreenHeight()
        let nsY =
          (screenH > 0.0)
          ? (screenH - (CGFloat(frame.y) + CGFloat(frame.height)))
          : CGFloat(frame.y)
        let rect = NSRect(
          x: CGFloat(frame.x),
          y: nsY,
          width: CGFloat(frame.width),
          height: CGFloat(frame.height)
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        win.setFrame(rect, display: false)
        CATransaction.commit()
        return true
      } ?? false
    }

    /// Reads the current window frame in logical top-left desktop coordinates.
    package static func getFrame(of window: NativeSurfaceHandle) -> LayoutRect? {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return nil }
        let frame = win.frame
        let screenH = primaryScreenHeight()
        let topY =
          (screenH > 0.0)
          ? (screenH - (frame.origin.y + frame.size.height))
          : frame.origin.y
        return LayoutRect(
          x: Float(frame.origin.x),
          y: Float(topY),
          width: Float(frame.size.width),
          height: Float(frame.size.height)
        )
      } ?? nil
    }

    /// Shows or hides `window` without destroying its backing swapchain.
    @discardableResult
    package static func setVisible(
      _ visible: Bool,
      nonActivating: Bool,
      canBecomeKey: Bool = false,
      on window: NativeSurfaceHandle
    ) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return false }
        if visible {
          if nonActivating {
            win.orderFrontRegardless()
            if canBecomeKey && win.canBecomeKey { win.makeKey() }
          } else {
            win.makeKeyAndOrderFront(nil)
          }
        } else {
          win.orderOut(nil)
        }
        return true
      } ?? false
    }

    /// Updates regional click-through hit-test rectangles, returning the active monitor handle.
    package static func setInputRegions(
      _ regions: InputRegionRects,
      passThroughDefault: Bool,
      existing: (any MacInputRegionHandle)?,
      on window: NativeSurfaceHandle
    ) -> (any MacInputRegionHandle)? {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else {
          return existing
        }
        if regions.isEmpty {
          existing?.invalidate()
          win.ignoresMouseEvents = passThroughDefault
          return nil
        }
        if let existing {
          existing.update(regions: regions, passThroughDefault: passThroughDefault, on: window)
          return existing
        }
        return MacInputRegionMonitor.install(
          window: win, regions: regions, passThroughDefault: passThroughDefault
        )
      } ?? existing
    }

    /// Installs or removes a behind-window `NSGlassEffectView` / `NSVisualEffectView` backdrop.
    @discardableResult
    package static func setBehindWindowMaterial(
      _ material: BehindWindowMaterial,
      cornerRadius: Float,
      on window: NativeSurfaceHandle
    ) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window),
          let cv = win.contentView
        else {
          return false
        }
        let existing = findSubview(in: cv, identifier: backdropViewID)
        if material == .none {
          existing?.removeFromSuperview()
          return true
        }
        let safeR = (cornerRadius.isFinite && cornerRadius > 0.0) ? CGFloat(cornerRadius) : 0.0
        let backdrop: NSView
        if material == .glass {
          let glassView: NSGlassEffectView
          if let reused = existing as? NSGlassEffectView {
            glassView = reused
          } else {
            existing?.removeFromSuperview()
            glassView = NSGlassEffectView(frame: cv.bounds)
          }
          glassView.cornerRadius = safeR
          backdrop = glassView
        } else {
          let effectView: NSVisualEffectView
          if let reused = existing as? NSVisualEffectView {
            effectView = reused
          } else {
            existing?.removeFromSuperview()
            effectView = NSVisualEffectView(frame: cv.bounds)
          }
          effectView.material = mapEffectMaterial(material)
          effectView.blendingMode = .behindWindow
          effectView.state = .active
          backdrop = effectView
        }
        backdrop.identifier = backdropViewID
        backdrop.autoresizingMask = [.width, .height]
        backdrop.frame = cv.bounds
        backdrop.wantsLayer = true
        if let layer = backdrop.layer {
          layer.cornerRadius = safeR
          layer.masksToBounds = safeR > 0.0
        }
        if unsafe backdrop.superview == nil {
          if let anchor = findMetalSubview(in: cv) ?? cv.subviews.first {
            cv.addSubview(backdrop, positioned: .below, relativeTo: anchor)
          } else {
            cv.addSubview(backdrop)
          }
        }
        return true
      } ?? false
    }

    /// Switches the macOS application between accessory (no Dock icon) and regular policy.
    @discardableResult
    package static func setAccessoryPolicy(_ accessory: Bool) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        NSApplication.shared.setActivationPolicy(accessory ? .accessory : .regular)
      } ?? false
    }

    /// Pumps the macOS main RunLoop / `NSApplication` event queue in windowless daemon mode.
    @discardableResult
    package static func waitAppEvents(timeoutMilliseconds: Int32) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        let app = NSApplication.shared
        mainWakeSource.ensureInstalled()
        let isNestedInRunLoop = CFRunLoopCopyCurrentMode(CFRunLoopGetMain()) != nil
        let mode: CFRunLoopMode =
          isNestedInRunLoop ? MainRunLoopWakeSource.reentrantMode : CFRunLoopMode.defaultMode
        if runLoopWoken.exchange(false, ordering: .acquiringAndReleasing) {
          _ = CFRunLoopRunInMode(mode, 0.0, true)
          if !isNestedInRunLoop { drainAppEvents(app) }
          return true
        }
        let seconds: CFTimeInterval =
          timeoutMilliseconds < 0 ? 86_400.0 : (Double(timeoutMilliseconds) / 1000.0)
        let result = CFRunLoopRunInMode(mode, seconds, true)
        let wasWoken = runLoopWoken.exchange(false, ordering: .acquiringAndReleasing)
        if !isNestedInRunLoop { drainAppEvents(app) }
        return wasWoken || result != .timedOut
      } ?? false
    }

    /// Wakes the macOS main RunLoop cleanly from any thread.
    package static func wakeAppRunLoop() {
      runLoopWoken.store(true, ordering: .releasing)
      mainWakeSource.signalAndWake()
    }

    /// Verifies backdrop view z-ordering below the Metal host view and `becomesKeyOnlyIfNeeded`.
    package static func verifyPanelLayoutState(
      on window: NativeSurfaceHandle,
      expectBackdropBelowMetal: Bool,
      expectBecomesKeyOnlyIfNeeded: Bool
    ) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window) else { return false }
        if let panel = win as? NSPanel {
          guard panel.becomesKeyOnlyIfNeeded == expectBecomesKeyOnlyIfNeeded else { return false }
        }
        if expectBackdropBelowMetal {
          guard let cv = win.contentView,
            let backdrop = findSubview(in: cv, identifier: backdropViewID),
            let metalView = findMetalSubview(in: cv),
            let bIdx = cv.subviews.firstIndex(where: { $0 === backdrop }),
            let mIdx = cv.subviews.firstIndex(where: { $0 === metalView }),
            bIdx < mIdx
          else {
            return false
          }
        }
        return true
      } ?? false
    }

    /// Verifies defensive rejection of non-`NSWindow` pointers on Thread 0.
    package static func verifyNonWindowSafety() -> Bool {
      MacThread0Trampoline.runIfMainThread {
        let notWindow = NSObject()
        let bad = MacThread0Trampoline.passUnretainedHandle(notWindow)
        let cfg = configureOverlay(.floatingHUD, on: bad)
        let setF = setFrame(LayoutRect(x: 10, y: 10, width: 100, height: 100), on: bad)
        let getF = getFrame(of: bad)
        let vis = setVisible(true, nonActivating: true, on: bad)
        let mat = setBehindWindowMaterial(.hudWindow, cornerRadius: 12.0, on: bad)
        let layer = metalLayer(for: bad)
        let reg = setInputRegions(
          [LayoutRect(x: 0, y: 0, width: 10, height: 10)],
          passThroughDefault: true,
          existing: nil,
          on: bad
        )
        return withExtendedLifetime(notWindow) {
          !cfg && !setF && getF == nil && !vis && !mat && layer == nil && reg == nil
        }
      } ?? false
    }

    // MARK: - Private Helpers

    @MainActor
    private static func drainAppEvents(_ app: NSApplication) {
      while let event = app.nextEvent(
        matching: .any, until: nil, inMode: .default, dequeue: true
      ) {
        app.sendEvent(event)
      }
    }

    @MainActor
    private static func primaryScreenHeight() -> CGFloat {
      if let first = NSScreen.screens.first { return first.frame.size.height }
      return NSScreen.main?.frame.size.height ?? 0.0
    }

    @MainActor
    private static func findSubview(
      in parent: NSView,
      identifier: NSUserInterfaceItemIdentifier
    ) -> NSView? {
      parent.subviews.first { $0.identifier == identifier }
    }

    @MainActor
    private static func findMetalSubview(in parent: NSView) -> NSView? {
      if let byID = findSubview(in: parent, identifier: metalHostViewID) {
        return byID
      }
      return parent.subviews.first { $0.layer is CAMetalLayer }
    }

    private static func mapWindowLevel(_ level: OverlayWindowLevel) -> NSWindow.Level {
      switch level {
      case .floating: return .floating
      case .status: return .statusBar
      case .overlay: return NSWindow.Level(rawValue: 27)
      }
    }

    private static func mapEffectMaterial(
      _ material: BehindWindowMaterial
    ) -> NSVisualEffectView.Material {
      switch material {
      case .sidebar: return .sidebar
      case .popover: return .popover
      case .menu: return .menu
      case .none, .hudWindow, .glass: return .hudWindow
      }
    }
  }
#endif
