public import SerenaCore
public import SerenaLayout

#if os(Windows)
  internal import WinSDK
#endif

/// Portable Win32 extended window style flags computed from Serena's `OverlaySpec`.
@frozen
public struct Win32OverlayStyleFlags: BitwiseCopyable, Sendable, Equatable, Hashable {
  public static let wsExTopMost: UInt32 = 0x0000_0008
  public static let wsExTransparent: UInt32 = 0x0000_0020
  public static let wsExToolWindow: UInt32 = 0x0000_0080
  public static let wsExLayered: UInt32 = 0x0008_0000
  public static let wsExNoActivate: UInt32 = 0x0800_0000

  /// Bitmask of all overlay-managed `WS_EX_*` bits cleared before merging updated overlay styles.
  public static let managedOverlayMask: UInt32 =
    wsExTopMost | wsExTransparent | wsExToolWindow | wsExLayered | wsExNoActivate

  public let exStyle: UInt32

  @inlinable
  public init(exStyle: UInt32) {
    self.exStyle = exStyle
  }

  /// Derives Win32 `GWL_EXSTYLE` bits for an overlay window and optional click-through state.
  public init(spec: OverlaySpec, transparentSwapchain: Bool = true) {
    var bits: UInt32 = Self.wsExToolWindow
    if spec.windowLevel == .overlay || spec.windowLevel == .status || spec.windowLevel == .floating
    {
      bits |= Self.wsExTopMost
    }
    if spec.nonActivating {
      bits |= Self.wsExNoActivate
    }
    if transparentSwapchain || spec.passThroughPointer {
      bits |= Self.wsExLayered
    }
    if spec.passThroughPointer {
      bits |= Self.wsExTransparent
    }
    self.exStyle = bits
  }

  /// Clears overlay-managed `WS_EX_*` bits from `existingExStyle` before ORing `exStyle`, ensuring
  /// previously set bits (like `WS_EX_TRANSPARENT` or `WS_EX_NOACTIVATE`) do not stick on update.
  @inlinable
  public func merged(into existingExStyle: UInt32) -> UInt32 {
    (existingExStyle & ~Self.managedOverlayMask) | exStyle
  }
}

/// Portable Win32 `RegisterHotKey` virtual-key and modifier-flag translation.
@frozen
public struct Win32HotKeySpec: BitwiseCopyable, Sendable, Equatable, Hashable {
  public static let modAlt: UInt32 = 0x0001
  public static let modControl: UInt32 = 0x0002
  public static let modShift: UInt32 = 0x0004
  public static let modWin: UInt32 = 0x0008
  public static let modNoRepeat: UInt32 = 0x4000

  public let modifiers: UInt32
  public let virtualKey: UInt32

  public init?(key: KeyCode, modifiers: KeyModifiers, noRepeat: Bool = true) {
    guard let vk = Self.virtualKeyCode(for: key) else { return nil }
    var mask: UInt32 = noRepeat ? Self.modNoRepeat : 0
    if modifiers.contains(.alt) { mask |= Self.modAlt }
    if modifiers.contains(.control) { mask |= Self.modControl }
    if modifiers.contains(.shift) { mask |= Self.modShift }
    if modifiers.contains(.meta) { mask |= Self.modWin }
    self.modifiers = mask
    self.virtualKey = vk
  }

  public static func virtualKeyCode(for key: KeyCode) -> UInt32? {
    let raw = key.rawValue
    if raw <= KeyCode.z.rawValue {
      return 0x41 + UInt32(raw)
    }
    if raw >= KeyCode.digit0.rawValue && raw <= KeyCode.digit9.rawValue {
      return 0x30 + UInt32(raw - KeyCode.digit0.rawValue)
    }
    if raw >= KeyCode.f1.rawValue && raw <= KeyCode.f12.rawValue {
      return 0x70 + UInt32(raw - KeyCode.f1.rawValue)
    }
    switch key {
    case .arrowLeft: return 0x25
    case .arrowUp: return 0x26
    case .arrowRight: return 0x27
    case .arrowDown: return 0x28
    case .enter: return 0x0D
    case .escape: return 0x1B
    case .tab: return 0x09
    case .backspace: return 0x08
    case .delete: return 0x2E
    case .home: return 0x24
    case .end: return 0x23
    case .pageUp: return 0x21
    case .pageDown: return 0x22
    case .space: return 0x20
    default: return nil
    }
  }
}

/// Cross-platform `@safe` Win32 overlay, hotkey, and notification-icon bridge.
/// Compiles cleanly on macOS, Linux, and Windows, running live Win32 APIs under `#if os(Windows)`.
@safe
public enum Win32OverlaySupport {
  @discardableResult
  public static func applyOverlayStyle(
    hwnd: NativeSurfaceHandle,
    spec: OverlaySpec,
    transparentSwapchain: Bool = true
  ) -> Bool {
    #if os(Windows)
      guard !hwnd.isNull,
        let rawPtr = unsafe UnsafeMutableRawPointer(bitPattern: hwnd.bitPattern)
      else {
        return false
      }
      let winHandle = unsafe rawPtr.assumingMemoryBound(to: HWND__.self)
      let flags = Win32OverlayStyleFlags(spec: spec, transparentSwapchain: transparentSwapchain)
      let current = unsafe GetWindowLongPtrW(winHandle, GWL_EXSTYLE)
      let merged = flags.merged(into: UInt32(truncatingIfNeeded: current))
      _ = unsafe SetWindowLongPtrW(winHandle, GWL_EXSTYLE, LONG_PTR(merged))
      // HWND_TOPMOST (-1) vs HWND_NOTOPMOST (-2)
      let zOrder = (flags.exStyle & Win32OverlayStyleFlags.wsExTopMost) != 0 ? -1 : -2
      let insertAfter = unsafe HWND(bitPattern: zOrder)
      let swpFlags = UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED)
      return unsafe SetWindowPos(winHandle, insertAfter, 0, 0, 0, 0, swpFlags)
    #else
      _ = hwnd
      _ = spec
      _ = transparentSwapchain
      return false
    #endif
  }

  @discardableResult
  public static func setFrame(hwnd: NativeSurfaceHandle, frame: LayoutRect) -> Bool {
    let sanitized = WindowFrame(frame)
    #if os(Windows)
      guard !hwnd.isNull,
        let rawPtr = unsafe UnsafeMutableRawPointer(bitPattern: hwnd.bitPattern)
      else {
        return false
      }
      let winHandle = unsafe rawPtr.assumingMemoryBound(to: HWND__.self)
      let swpFlags = UINT(SWP_NOZORDER | SWP_NOACTIVATE)
      return unsafe SetWindowPos(
        winHandle,
        nil,
        Int32(sanitized.x.rounded()),
        Int32(sanitized.y.rounded()),
        max(Int32(sanitized.width.rounded()), 1),
        max(Int32(sanitized.height.rounded()), 1),
        swpFlags
      )
    #else
      _ = hwnd
      _ = sanitized
      return false
    #endif
  }

  @discardableResult
  public static func registerHotKey(
    hwnd: NativeSurfaceHandle?,
    id: Int32,
    spec: Win32HotKeySpec
  ) -> Bool {
    #if os(Windows)
      let winHandle: HWND?
      if let hwnd, !hwnd.isNull,
        let rawPtr = unsafe UnsafeMutableRawPointer(bitPattern: hwnd.bitPattern)
      {
        winHandle = unsafe rawPtr.assumingMemoryBound(to: HWND__.self)
      } else {
        winHandle = nil
      }
      return unsafe RegisterHotKey(winHandle, id, UINT(spec.modifiers), UINT(spec.virtualKey))
    #else
      _ = hwnd
      _ = id
      _ = spec
      return false
    #endif
  }

  @discardableResult
  public static func unregisterHotKey(hwnd: NativeSurfaceHandle?, id: Int32) -> Bool {
    #if os(Windows)
      let winHandle: HWND?
      if let hwnd, !hwnd.isNull,
        let rawPtr = unsafe UnsafeMutableRawPointer(bitPattern: hwnd.bitPattern)
      {
        winHandle = unsafe rawPtr.assumingMemoryBound(to: HWND__.self)
      } else {
        winHandle = nil
      }
      return unsafe UnregisterHotKey(winHandle, id)
    #else
      _ = hwnd
      _ = id
      return false
    #endif
  }

  @discardableResult
  public static func installTrayIcon(
    hwnd: NativeSurfaceHandle,
    uid: UInt32,
    tooltip: String
  ) -> Bool {
    #if os(Windows)
      guard !hwnd.isNull,
        let rawPtr = unsafe UnsafeMutableRawPointer(bitPattern: hwnd.bitPattern)
      else {
        return false
      }
      var data = NOTIFYICONDATAW()
      data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
      data.hWnd = unsafe rawPtr.assumingMemoryBound(to: HWND__.self)
      data.uID = UINT(uid)
      data.uFlags = UINT(NIF_TIP)
      let utf16 = Array(tooltip.utf16.prefix(127))
      withUnsafeMutableBytes(of: &data.szTip) { rawBuf in
        let tipBuf = unsafe rawBuf.bindMemory(to: UInt16.self)
        for (idx, codeUnit) in utf16.enumerated() where idx < tipBuf.count - 1 {
          unsafe tipBuf[idx] = codeUnit
        }
      }
      return unsafe Shell_NotifyIconW(DWORD(NIM_ADD), &data)
    #else
      _ = hwnd
      _ = uid
      _ = tooltip
      return false
    #endif
  }
}
