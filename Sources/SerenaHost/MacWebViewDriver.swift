public import SerenaCore
private import Synchronization

#if os(macOS) && canImport(CSerenaMacDesktop)
  internal import CSerenaMacDesktop
  private import SerenaLayout
#endif

/// `@safe` macOS `WKWebView` driver bridging `CSerenaMacDesktop` `serena_mac_webview_*` with
/// quiesced wake-callback lifecycle, strict URL/host pre-validation, and graceful non-macOS
/// fallback.
@safe
public final class MacWebViewDriver: WebViewDriver {
  #if os(macOS) && canImport(CSerenaMacDesktop)
    private struct SurfaceEntry: Sendable {
      let lease: NativeHandleLease
      let configuration: WebViewConfiguration
      let wakeBox: MacWakeCallbackBox
    }

    private struct TableState: Sendable {
      var nextRawHandle: UInt64 = 1
      var entries: [EmbeddedSurfaceHandle: SurfaceEntry] = [:]
    }

    private let table = Mutex(TableState())
  #endif

  public init() {}

  deinit {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      let remaining = table.withLock { current -> [SurfaceEntry] in
        let values = Array(current.entries.values)
        current.entries.removeAll()
        return values
      }
      for entry in remaining {
        Self.closeEntry(entry)
      }
    #endif
  }

  public var backendName: String { "macos-wkwebview" }

  public var isAvailable: Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return true
    #else
      return false
    #endif
  }

  /// Pumps the macOS main RunLoop briefly to process pending WebKit IPC / navigation callbacks
  /// without importing AppKit or Foundation in Swift. No-op on non-macOS platforms.
  public static func pumpMainRunLoop(milliseconds: Int32 = 10) {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      _ = serena_mac_app_wait_events(max(milliseconds, 0))
    #else
      _ = milliseconds
    #endif
  }

  public func createWebView(
    parentWindow: NativeSurfaceHandle?,
    configuration: WebViewConfiguration,
    wake: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      let normalizedHosts = configuration.allowedHosts.compactMap {
        WebViewHostValidator.normalizeHost($0)
      }
      let handlerNames = configuration.scriptMessageNames.filter {
        !$0.isEmpty && !$0.utf8.contains(0)
      }
      let wakeBox = MacWakeCallbackBox(wake)
      let wakePtr = unsafe Unmanaged.passRetained(wakeBox).toOpaque()
      let parentBits = parentWindow?.bitPattern ?? 0

      let handleBits = unsafe Self.invokeCreate(
        parentBits: parentBits,
        javaScriptEnabled: configuration.javaScriptEnabled,
        enforceAllowedHosts: !configuration.allowedHosts.isEmpty,
        customUserAgent: configuration.customUserAgent,
        allowedHosts: normalizedHosts,
        handlerNames: handlerNames,
        wakePtr: wakePtr
      )
      guard handleBits != 0,
        let handlePtr = unsafe UnsafeMutableRawPointer(bitPattern: handleBits)
      else {
        unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wakePtr).release()
        throw .creationFailed(
          "Failed to create macOS WKWebView (requires main thread and valid parent NSWindow or nil)"
        )
      }

      let lease = NativeHandleLease()
      let installed = lease.install(
        handleBits: handleBits,
        retainedWakeBits: UInt(bitPattern: wakePtr)
      )
      guard installed else {
        unsafe serena_mac_webview_destroy(handlePtr)
        unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wakePtr).release()
        throw .creationFailed("Failed to install macOS WKWebView handle lease")
      }

      let entry = SurfaceEntry(lease: lease, configuration: configuration, wakeBox: wakeBox)
      return table.withLock { current in
        let raw = current.nextRawHandle
        current.nextRawHandle &+= 1
        if current.nextRawHandle == 0 {
          current.nextRawHandle = 1
        }
        let handle = EmbeddedSurfaceHandle(rawValue: raw)
        current.entries[handle] = entry
        return handle
      }
    #else
      _ = parentWindow
      _ = configuration
      _ = wake
      throw .unavailable("macOS WKWebView backend is only available on macOS")
    #endif
  }

  public func updatePlacement(
    _ placement: NativeSurfacePlacement,
    for handle: EmbeddedSurfaceHandle
  ) {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard let entry = lookupEntry(handle) else { return }
      var cPlacement = SerenaMacWebViewPlacement(
        x: placement.rect.x,
        y: placement.rect.y,
        width: placement.rect.width,
        height: placement.rect.height,
        clip_x: placement.clipRect.x,
        clip_y: placement.clipRect.y,
        clip_width: placement.clipRect.width,
        clip_height: placement.clipRect.height,
        corner_radius: placement.cornerRadius,
        opacity: placement.opacity,
        is_hidden: placement.isEffectivelyVisible ? 0 : 1
      )
      _ = unsafe entry.lease.borrow { ptr in
        unsafe serena_mac_webview_update_placement(ptr, &cPlacement)
      }
    #else
      _ = placement
      _ = handle
    #endif
  }

  public func load(
    _ content: WebViewContent,
    in handle: EmbeddedSurfaceHandle
  ) throws(NativeSurfaceError) {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard let entry = lookupEntry(handle) else {
        throw .invalidHandle
      }
      let config = entry.configuration
      switch content {
      case .url(let raw):
        let valid = try WebViewHostValidator.validateURL(raw, allowedHosts: config.allowedHosts)
        let ok = unsafe entry.lease.borrow { ptr -> Bool in
          valid.withCString { cURL in
            unsafe serena_mac_webview_load_url(ptr, cURL) != 0
          }
        }
        guard ok == true else {
          throw .creationFailed("macOS WKWebView rejected URL load (must run on main thread)")
        }
      case .html(let html, let baseURL):
        guard config.allowLocalHTML else {
          throw .unavailable("Local HTML loading is disabled by WebViewConfiguration")
        }
        let validBase = try WebViewHostValidator.validateBaseURL(
          baseURL, allowedHosts: config.allowedHosts
        )
        let ok = unsafe entry.lease.borrow { ptr -> Bool in
          html.withCString { cHTML in
            if let validBase {
              return validBase.withCString { cBase in
                unsafe serena_mac_webview_load_html(ptr, cHTML, cBase) != 0
              }
            }
            return unsafe serena_mac_webview_load_html(ptr, cHTML, nil) != 0
          }
        }
        guard ok == true else {
          throw .creationFailed("macOS WKWebView rejected HTML load (must run on main thread)")
        }
      }
    #else
      _ = content
      _ = handle
      throw .unavailable("macOS WKWebView backend is only available on macOS")
    #endif
  }

  public func goBack(in handle: EmbeddedSurfaceHandle) {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard let entry = lookupEntry(handle) else { return }
      _ = unsafe entry.lease.borrow { ptr in unsafe serena_mac_webview_go_back(ptr) }
    #else
      _ = handle
    #endif
  }

  public func goForward(in handle: EmbeddedSurfaceHandle) {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard let entry = lookupEntry(handle) else { return }
      _ = unsafe entry.lease.borrow { ptr in unsafe serena_mac_webview_go_forward(ptr) }
    #else
      _ = handle
    #endif
  }

  public func reload(in handle: EmbeddedSurfaceHandle) {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard let entry = lookupEntry(handle) else { return }
      _ = unsafe entry.lease.borrow { ptr in unsafe serena_mac_webview_reload(ptr) }
    #else
      _ = handle
    #endif
  }
}

extension MacWebViewDriver {
  public func evaluateJavaScript(_ script: String, in handle: EmbeddedSurfaceHandle) {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !script.isEmpty, !script.utf8.contains(0), let entry = lookupEntry(handle) else {
        return
      }
      guard entry.configuration.javaScriptEnabled else { return }
      _ = unsafe entry.lease.borrow { ptr in
        script.withCString { cScript in
          unsafe serena_mac_webview_evaluate_js(ptr, cScript)
        }
      }
    #else
      _ = script
      _ = handle
    #endif
  }

  public func navigationState(for handle: EmbeddedSurfaceHandle) -> WebViewNavigationState {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard let entry = lookupEntry(handle) else {
        return WebViewNavigationState()
      }
      return unsafe entry.lease.borrow { ptr -> WebViewNavigationState in
        var cState = unsafe SerenaMacWebViewState()
        guard unsafe serena_mac_webview_get_state(ptr, &cState) != 0 else {
          return WebViewNavigationState()
        }
        defer { unsafe serena_mac_webview_free_state(&cState) }
        let currentURL = unsafe cState.current_url.map { unsafe String(cString: $0) }
        let title = unsafe cState.title.map { unsafe String(cString: $0) } ?? ""
        let lastError = unsafe cState.last_error.map { unsafe String(cString: $0) }
        return WebViewNavigationState(
          currentURL: currentURL,
          title: title,
          isLoading: unsafe cState.is_loading != 0,
          canGoBack: unsafe cState.can_go_back != 0,
          canGoForward: unsafe cState.can_go_forward != 0,
          lastError: lastError
        )
      } ?? WebViewNavigationState()
    #else
      _ = handle
      return WebViewNavigationState()
    #endif
  }

  public func pollScriptMessages(for handle: EmbeddedSurfaceHandle) -> [WebViewScriptMessage] {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard let entry = lookupEntry(handle) else { return [] }
      return unsafe entry.lease.borrow { ptr -> [WebViewScriptMessage] in
        let nameCap = Int(SERENA_MAC_WEBVIEW_MSG_NAME_MAX_BYTES) + 1
        let bodyCap = Int(SERENA_MAC_WEBVIEW_MSG_BODY_MAX_BYTES) + 1
        var nameBuf = [UInt8](repeating: 0, count: nameCap)
        var bodyBuf = [UInt8](repeating: 0, count: bodyCap)
        var out: [WebViewScriptMessage] = []
        let limit = Int(SERENA_MAC_WEBVIEW_MSG_QUEUE_CAP)
        for _ in 0..<limit {
          var nameLen: Int = 0
          var bodyLen: Int = 0
          let popped = nameBuf.withUnsafeMutableBytes { nRaw -> Bool in
            bodyBuf.withUnsafeMutableBytes { bRaw -> Bool in
              guard let nBase = nRaw.baseAddress, let bBase = bRaw.baseAddress else {
                return false
              }
              let nPtr = unsafe nBase.assumingMemoryBound(to: CChar.self)
              let bPtr = unsafe bBase.assumingMemoryBound(to: CChar.self)
              return unsafe serena_mac_webview_poll_message(
                ptr, nPtr, nameCap, &nameLen, bPtr, bodyCap, &bodyLen
              ) != 0
            }
          }
          guard popped, nameLen > 0, nameLen < nameCap, bodyLen < bodyCap else { break }
          let name = String(decoding: nameBuf[0..<nameLen], as: UTF8.self)
          let body = String(decoding: bodyBuf[0..<bodyLen], as: UTF8.self)
          out.append(WebViewScriptMessage(name: name, body: body))
        }
        return out
      } ?? []
    #else
      _ = handle
      return []
    #endif
  }

  public func captureSnapshot(
    for handle: EmbeddedSurfaceHandle,
    maxWidth: Int,
    maxHeight: Int
  ) -> NativeSurfaceSnapshot? {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard let entry = lookupEntry(handle) else { return nil }
      let reqW = UInt32(max(0, min(maxWidth, Int(SERENA_MAC_WEBVIEW_SNAPSHOT_MAX_DIM))))
      let reqH = UInt32(max(0, min(maxHeight, Int(SERENA_MAC_WEBVIEW_SNAPSHOT_MAX_DIM))))
      return unsafe entry.lease.borrow { ptr -> NativeSurfaceSnapshot? in
        var cSnap = unsafe SerenaMacWebViewSnapshot()
        guard unsafe serena_mac_webview_capture_snapshot_rgba(ptr, reqW, reqH, 3_000, &cSnap) != 0
        else {
          return nil
        }
        defer { unsafe serena_mac_webview_free_snapshot(&cSnap) }
        let width = Int(unsafe cSnap.width)
        let height = Int(unsafe cSnap.height)
        let byteLen = unsafe cSnap.byte_len
        guard let base = unsafe cSnap.rgba, width > 0, height > 0, byteLen > 0 else {
          return nil
        }
        let rgba = unsafe Array(UnsafeBufferPointer(start: base, count: byteLen))
        return NativeSurfaceSnapshot(width: width, height: height, rgba: rgba)
      } ?? nil
    #else
      _ = handle
      _ = maxWidth
      _ = maxHeight
      return nil
    #endif
  }

  public func destroySurface(_ handle: EmbeddedSurfaceHandle) {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      let removed = table.withLock { $0.entries.removeValue(forKey: handle) }
      if let removed {
        Self.closeEntry(removed)
      }
    #else
      _ = handle
    #endif
  }
}

#if os(macOS) && canImport(CSerenaMacDesktop)
  extension MacWebViewDriver {
    private func lookupEntry(_ handle: EmbeddedSurfaceHandle) -> SurfaceEntry? {
      table.withLock { $0.entries[handle] }
    }

    private static func closeEntry(_ entry: SurfaceEntry) {
      unsafe entry.lease.close(
        destroyHandle: { ptr in
          unsafe serena_mac_webview_destroy(ptr)
        },
        releaseWake: { wPtr in
          entry.wakeBox.setHandler(nil)
          unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wPtr).release()
        }
      )
    }

    @unsafe
    private static func invokeCreate(
      parentBits: UInt,
      javaScriptEnabled: Bool,
      enforceAllowedHosts: Bool,
      customUserAgent: String?,
      allowedHosts: [String],
      handlerNames: [String],
      wakePtr: UnsafeMutableRawPointer
    ) -> UInt {
      let parentPtr = unsafe UnsafeMutableRawPointer(bitPattern: parentBits)
      return unsafe withCStringBuffer(allowedHosts) { hostPtrs, hostCount in
        unsafe withCStringBuffer(handlerNames) { namePtrs, nameCount in
          let call: (UnsafePointer<CChar>?) -> UInt = { uaPtr in
            var cfg = unsafe SerenaMacWebViewConfig(
              javascript_enabled: javaScriptEnabled ? 1 : 0,
              enforce_allowed_hosts: enforceAllowedHosts ? 1 : 0,
              custom_user_agent: uaPtr,
              allowed_hosts: hostPtrs,
              allowed_host_count: hostCount,
              script_handler_names: namePtrs,
              script_handler_count: nameCount,
              wake_fn: MacWakeCallbackBox.cWakeThunk,
              wake_ctx: wakePtr
            )
            guard let raw = unsafe serena_mac_webview_create(parentPtr, &cfg) else { return 0 }
            return UInt(bitPattern: raw)
          }
          if let customUserAgent, !customUserAgent.isEmpty, !customUserAgent.utf8.contains(0) {
            return customUserAgent.withCString { cUA in unsafe call(cUA) }
          }
          return call(nil)
        }
      }
    }

    @unsafe
    private static func withCStringBuffer<R>(
      _ strings: [String],
      _ body: (UnsafePointer<UnsafePointer<CChar>?>?, Int) -> R
    ) -> R {
      guard !strings.isEmpty else {
        return body(nil, 0)
      }
      var storage: [CChar] = []
      var offsets: [Int] = []
      offsets.reserveCapacity(strings.count)
      for item in strings {
        offsets.append(storage.count)
        for byte in item.utf8 {
          storage.append(CChar(bitPattern: byte))
        }
        storage.append(0)
      }
      return storage.withUnsafeBufferPointer { rawBuf in
        guard let base = rawBuf.baseAddress else {
          return body(nil, 0)
        }
        let pointers: [UnsafePointer<CChar>?] = unsafe offsets.map {
          unsafe base.advanced(by: $0)
        }
        return pointers.withUnsafeBufferPointer { ptrBuf in
          unsafe body(ptrBuf.baseAddress, ptrBuf.count)
        }
      }
    }
  }
#endif
