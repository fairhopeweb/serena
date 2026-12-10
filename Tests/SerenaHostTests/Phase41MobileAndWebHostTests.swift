import SerenaCore
import SerenaGPU
import SerenaLayout
import Synchronization
import Testing

@testable import SerenaHost

@Suite("Phase 41 — Portable Mobile (iOS/Android) & Web (Wasm32) Host Adapters")
struct Phase41MobileAndWebHostTests {
  // MARK: - MobileHostAdapter Tests

  @Test("MobileHostAdapter translates taps, double-taps, drags, cancels, and 2-finger pinch")
  func mobileMultiTouchTranslation() {
    let host = MobileHostAdapter(platform: .iOS)
    #expect(host.videoDriverName == "ios-metal")

    // Single tap & drag on primary finger.
    host.deliverTouches([
      MobileTouchPoint(id: 1, position: SIMD2(100, 200), phase: .began, timestamp: 1.0),
      MobileTouchPoint(id: 1, position: SIMD2(120, 210), phase: .moved, timestamp: 1.02),
      MobileTouchPoint(id: 1, position: SIMD2(120, 210), phase: .ended, timestamp: 1.05),
    ])
    let firstEvents = host.pollEvents()
    #expect(firstEvents.count == 3)
    if case .pointer(let down) = firstEvents[0] {
      #expect(down.phase == .down && down.button == .primary && down.clickCount == 1)
    } else {
      Issue.record("Expected pointer down")
    }
    if case .pointer(let moved) = firstEvents[1] {
      #expect(moved.phase == .moved && moved.position == SIMD2(120, 210))
    } else {
      Issue.record("Expected pointer moved")
    }
    if case .pointer(let up) = firstEvents[2] {
      #expect(up.phase == .up && up.clickCount == 1)
    } else {
      Issue.record("Expected pointer up")
    }

    // Rapid second tap near same coordinates yields clickCount == 2, then cancelled.
    host.deliverTouch(
      MobileTouchPoint(id: 2, position: SIMD2(104, 202), phase: .began, timestamp: 1.2))
    host.deliverTouch(
      MobileTouchPoint(id: 2, position: SIMD2(104, 202), phase: .cancelled, timestamp: 1.25))
    let tap2 = host.pollEvents()
    #expect(tap2.count == 2)
    if case .pointer(let down2) = tap2[0] {
      #expect(down2.clickCount == 2)
    } else {
      Issue.record("Expected double-tap down")
    }
    if case .pointer(let cancel) = tap2[1] {
      #expect(cancel.phase == .cancelled)
    } else {
      Issue.record("Expected pointer cancelled")
    }

    // Two-finger pinch spreading apart emits positive .magnify around midpoint.
    host.deliverTouches([
      MobileTouchPoint(id: 10, position: SIMD2(100, 100), phase: .began, timestamp: 2.0),
      MobileTouchPoint(id: 11, position: SIMD2(200, 100), phase: .began, timestamp: 2.0),
      MobileTouchPoint(id: 11, position: SIMD2(250, 100), phase: .moved, timestamp: 2.02),
    ])
    #expect(host.activeTouchCount == 2)
    let pinchEvents = host.pollEvents()
    let magnifies = pinchEvents.compactMap { event -> MagnifyEvent? in
      if case .magnify(let m) = event { return m }
      return nil
    }
    #expect(magnifies.count == 1)
    #expect(abs((magnifies.first?.delta ?? 0) - 0.5) < 0.001)
    #expect(magnifies.first?.position == SIMD2(175, 100))
  }

  @Test("MobileHostAdapter merges notch safe-area insets with virtual-keyboard height")
  func mobileSafeAreaAndVirtualKeyboardInsets() {
    let notch = SafeAreaInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
    let host = MobileHostAdapter(platform: .iOS, safeAreaInsets: notch)
    #expect(host.safeAreaInsets == notch)
    #expect(host.windowState.safeAreaInsets == notch.edgeInsets)

    // Keyboard opens at 336pt -> bottom overrides 34pt home indicator.
    host.updateKeyboardHeight(336)
    #expect(host.keyboardHeightPt == 336)
    #expect(
      host.effectiveSafeAreaInsets == SafeAreaInsets(top: 59, leading: 0, bottom: 336, trailing: 0))
    let openEvents = host.pollEvents()
    #expect(
      openEvents == [.safeAreaChange(EdgeInsets(top: 59, leading: 0, bottom: 336, trailing: 0))])

    // Landscape safe-area update preserves keyboard bottom while updating side cutouts.
    host.updateSafeAreaInsets(SafeAreaInsets(top: 0, leading: 59, bottom: 21, trailing: 59))
    #expect(
      host.effectiveSafeAreaInsets.leading == 59 && host.effectiveSafeAreaInsets.bottom == 336)
    _ = host.pollEvents()

    // Dismissing keyboard restores raw home-indicator bottom inset (21pt).
    host.updateKeyboardHeight(0)
    #expect(host.effectiveSafeAreaInsets.bottom == 21)
    let closeEvents = host.pollEvents()
    #expect(
      closeEvents == [.safeAreaChange(EdgeInsets(top: 0, leading: 59, bottom: 21, trailing: 59))])
  }

  @Test("MobileHostAdapter handles lifecycle transitions, memory warnings, haptics, and surfaces")
  func mobileLifecycleMemoryHapticsAndSurfaces() throws {
    let hapticsLog = Mutex([HapticFeedbackStyle]())
    let lifecycleLog = Mutex([MobileLifecyclePhase]())
    let memCount = Mutex(0)

    let iosHost = MobileHostAdapter(
      platform: .iOS,
      surfaceHandle: NativeSurfaceHandle(bitPattern: 0xDEAD_BEEF),
      hapticHandler: { style in hapticsLog.withLock { $0.append(style) } }
    )
    iosHost.setLifecycleHandler { phase in lifecycleLog.withLock { $0.append(phase) } }
    iosHost.setMemoryWarningHandler { memCount.withLock { $0 += 1 } }

    #expect(
      try iosHost.extractNativeSurface()
        == .metalLayer(NativeSurfaceHandle(bitPattern: 0xDEAD_BEEF)))

    for style in HapticFeedbackStyle.allCases {
      iosHost.triggerHaptic(style)
    }
    #expect(hapticsLog.withLock { $0 } == HapticFeedbackStyle.allCases)
    #expect(iosHost.hapticCount == UInt64(HapticFeedbackStyle.allCases.count))
    #expect(iosHost.lastHapticStyle == .error)

    iosHost.deliverTouch(MobileTouchPoint(id: 1, position: SIMD2(10, 10), phase: .began))
    _ = iosHost.pollEvents()
    iosHost.transitionLifecycle(to: .foregroundInactive)
    iosHost.transitionLifecycle(to: .background)
    #expect(
      iosHost.activeTouchCount == 0 && !iosHost.windowState.isVisible
        && !iosHost.windowState.isFocused)
    iosHost.deliverMemoryWarning()
    #expect(iosHost.memoryWarningCount == 1 && memCount.withLock { $0 } == 1)
    iosHost.transitionLifecycle(to: .terminated)
    let events = iosHost.pollEvents()
    let hasCancelled = events.contains { event in
      if case .pointer(let p) = event {
        return p.phase == .cancelled && p.position == SIMD2(10, 10)
      }
      return false
    }
    #expect(hasCancelled)
    #expect(events.contains(.focusChange(false)))
    #expect(events.contains(.closeRequested))
    #expect(lifecycleLog.withLock { $0 } == [.foregroundInactive, .background, .terminated])

    // Android surface extraction + null/closed error diagnostics + LiveWindowHost protocol methods.
    let androidHost = MobileHostAdapter(platform: .android)
    #expect(androidHost.videoDriverName == "android-vulkan")
    #expect(throws: SDL3HostError.self) { _ = try androidHost.extractNativeSurface() }
    androidHost.setNativeSurfaceHandle(NativeSurfaceHandle(bitPattern: 0xCAFE_BABE))
    #expect(
      try androidHost.extractNativeSurface()
        == .androidNativeWindow(NativeSurfaceHandle(bitPattern: 0xCAFE_BABE))
    )
    androidHost.wakeHandle.wake()
    #expect(androidHost.wakeSignalCount == 1)
    #expect(androidHost.waitEvents(timeoutMilliseconds: 1).isEmpty)
    androidHost.present(framebuffer: HostFramebuffer(width: 2, height: 2))
    #expect(androidHost.presentedFrameCount == 1 && !androidHost.windowState.needsRedraw)
    androidHost.requestRedraw()
    #expect(androidHost.redrawRequestCount == 1 && androidHost.windowState.needsRedraw)
    androidHost.close()
    #expect(throws: SDL3HostError.alreadyClosed) { _ = try androidHost.extractNativeSurface() }
  }

  // MARK: - WebHostAdapter Tests

  @Test("WebHostAdapter translates DOM pointer, wheel modes, keyboard, IME, and clipboard sync")
  func webDOMInputWheelKeyboardAndClipboard() {
    let exportedClipboard = Mutex([String]())
    let clipboard = WebClipboardStore { payload in
      if let text = payload.plainText { exportedClipboard.withLock { $0.append(text) } }
    }
    let host = WebHostAdapter(
      metrics: WebCanvasMetrics(cssWidth: 1_000, cssHeight: 600, devicePixelRatio: 2.0),
      clipboard: clipboard
    )
    #expect(host.videoDriverName == "web-canvas")
    #expect(host.canvasMetrics.pixelWidth == 2_000 && host.canvasMetrics.pixelHeight == 1_200)

    host.startTextInput()
    host.deliverDOMEvents([
      .pointerDown(x: 40, y: 50, button: 2, clickCount: 1, modifiers: [.shift], timestampMs: 1_000),
      .pointerMove(x: 45, y: 55, timestampMs: 1_016),
      .pointerUp(x: 45, y: 55, button: 1, clickCount: 1, timestampMs: 1_032),
      .wheel(x: 45, y: 55, deltaX: 0, deltaY: 3, deltaMode: .lines, timestampMs: 1_050),
      .wheel(x: 45, y: 55, deltaX: 0, deltaY: 1, deltaMode: .pages, timestampMs: 1_060),
      .keyDown(code: "KeyK", key: "k", modifiers: [.meta], timestampMs: 1_100),
      .keyDown(code: "ArrowDown", key: "ArrowDown", isRepeat: true, timestampMs: 1_120),
      .compositionUpdate(text: "nihon", selectionStart: 0, selectionEnd: 5),
      .compositionEnd("日本"),
      .clipboardPaste("pasted-from-browser"),
    ])

    let events = host.pollEvents()
    #expect(events.count == 10)
    if case .pointer(let pDown) = events[0] {
      #expect(pDown.button == .secondary && pDown.phase == .down && pDown.modifiers == [.shift])
    } else {
      Issue.record("Expected right pointerDown")
    }
    if case .pointer(let pUp) = events[2] {
      #expect(pUp.button == .auxiliary && pUp.phase == .up)
    } else {
      Issue.record("Expected middle pointerUp")
    }
    if case .scroll(let lineWheel) = events[3] {
      #expect(!lineWheel.isPrecise && lineWheel.phase == .discrete && lineWheel.delta.y == 48.0)
    } else {
      Issue.record("Expected line wheel scroll")
    }
    if case .scroll(let pageWheel) = events[4] {
      #expect(abs(pageWheel.delta.y - 510.0) < 0.01)
    } else {
      Issue.record("Expected page wheel scroll")
    }
    if case .key(let cmdK) = events[5] {
      #expect(cmdK.code == .k && cmdK.modifiers == [.meta] && cmdK.text == nil)
    } else {
      Issue.record("Expected Cmd+K keyDown")
    }
    if case .key(let arrow) = events[6] {
      #expect(arrow.code == .arrowDown && arrow.isRepeat)
    } else {
      Issue.record("Expected ArrowDown repeat")
    }
    #expect(events[7] == .ime(.preedit("nihon", 0..<5)))
    #expect(events[8] == .ime(.commit("日本")))
    #expect(events[9] == .ime(.commit("pasted-from-browser")))
    #expect(host.clipboard.readPlainText() == "pasted-from-browser")

    host.clipboard.writePlainText("copied-from-serena")
    #expect(exportedClipboard.withLock { $0 } == ["copied-from-serena"])
  }

  @Test("WebHostAdapter manages DPR resize, dark-mode theme, CSS cursor, RAF pacing, and shutdown")
  func webResizeThemeRAFPacingAndShutdown() {
    let scheduleCount = Mutex(0)
    let cursorUpdates = Mutex([(CursorStyle, String)]())
    let host = WebHostAdapter(
      metrics: WebCanvasMetrics(
        cssWidth: 800, cssHeight: 600, devicePixelRatio: 1.0, colorScheme: .light
      ),
      rafScheduler: { scheduleCount.withLock { $0 += 1 } }
    )
    host.setCursorHandler { style, css in cursorUpdates.withLock { $0.append((style, css)) } }

    // Canvas resize + DPR change + theme change.
    host.deliverDOMEvent(
      .canvasResize(
        WebCanvasMetrics(cssWidth: 1_440, cssHeight: 900, devicePixelRatio: 2.5, colorScheme: .dark)
      )
    )
    let resizeEvents = host.pollEvents()
    #expect(
      resizeEvents == [.resize(width: 1_440, height: 900), .scaleChange(2.5), .themeChange(.dark)])
    #expect(host.windowState.pixelWidth == 3_600 && host.windowState.pixelHeight == 2_250)

    // Visibility hide blurs focused tab; colorSchemeChange updates theme.
    host.deliverDOMEvents([
      .visibilityChange(isVisible: false), .colorSchemeChange(.highContrastDark),
    ])
    let visEvents = host.pollEvents()
    #expect(
      visEvents == [
        .focusChange(false), .scenePhaseChange(.background), .themeChange(.highContrastDark),
      ]
    )

    // Cursor CSS mapping.
    host.setCursor(.pointer)
    host.setCursor(.ewResize)
    #expect(cursorUpdates.withLock { $0.map(\.1) } == ["pointer", "ew-resize"])
    #expect(WebHostAdapter.cssCursor(for: .notAllowed) == "not-allowed")

    // requestAnimationFrame coalescing, cancellation, re-entrant scheduling, and delta timing.
    let firedTimestamps = Mutex([Double]())
    let h1 = host.requestAnimationFrame { ts in
      firedTimestamps.withLock { $0.append(ts) }
      _ = host.requestAnimationFrame { nextTS in
        firedTimestamps.withLock { $0.append(nextTS) }
      }
    }
    let h2 = host.requestAnimationFrame { ts in firedTimestamps.withLock { $0.append(ts + 1.0) } }
    #expect(h1 != h2 && scheduleCount.withLock { $0 } == 1)
    host.cancelAnimationFrame(h2)
    #expect(host.deliverAnimationFrame(timestampMs: 16.0) == 1)
    #expect(host.hasPendingAnimationFrame && scheduleCount.withLock { $0 } == 2)
    #expect(host.deliverAnimationFrame(timestampMs: 32.5) == 1)
    #expect(abs(host.lastFrameDeltaMs - 16.5) < 1e-6 && host.animationFrameCount == 2)
    #expect(firedTimestamps.withLock { $0 } == [16.0, 32.5])

    // LiveWindowHost surface unsupported by default + clean shutdown.
    #expect(throws: SDL3HostError.unsupportedVideoDriver("web-canvas")) {
      _ = try host.extractNativeSurface()
    }
    host.present(framebuffer: HostFramebuffer(width: 4, height: 4))
    #expect(host.presentedFrameCount == 1)
    host.close()
    #expect(!host.windowState.isOpen && !host.hasPendingAnimationFrame)
    #expect(throws: SDL3HostError.alreadyClosed) { _ = try host.extractNativeSurface() }
  }
}
