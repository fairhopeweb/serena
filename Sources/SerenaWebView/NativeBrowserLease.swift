internal import SerenaCore
internal import SerenaHostSPI

#if os(Linux) || os(Windows)
  private import CSerenaWebView
  internal import SerenaLayout
#endif

/// The browser owns a callback token until shutdown fences new native callbacks.
/// Callbacks never retain the native handle. The last Swift lease schedules native teardown.
@safe
internal final class NativeBrowserLease: Sendable {
  let callbacks: NativeBrowserCallbacks
  #if os(Linux) || os(Windows)
    internal let address: UInt
  #endif

  init(
    target: NativeSurfaceDescriptor, configuration: WebViewConfiguration,
    wake: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) {
    self.callbacks = NativeBrowserCallbacks(configuration: configuration, wake: wake)
    #if os(Linux) || os(Windows)
      let backend: Int32
      let display: UInt
      let parent: UInt
      switch target {
      case .win32(_, let hwnd):
        backend = Int32(SERENA_WEB_WIN32)
        display = 0
        parent = hwnd.bitPattern
      case .xlib(let xdisplay, let window):
        backend = Int32(SERENA_WEB_X11)
        display = xdisplay.bitPattern
        parent = UInt(truncatingIfNeeded: window)
      case .xcb(let connection, let window):
        backend = Int32(SERENA_WEB_X11)
        display = connection.bitPattern
        parent = UInt(window)
      case .wayland(let wlDisplay, let surface):
        backend = Int32(SERENA_WEB_WAYLAND)
        display = wlDisplay.bitPattern
        parent = surface.bitPattern
      default: throw .creationFailed("Unsupported browser window descriptor")
      }
      let agent = configuration.customUserAgent
      guard parent != 0, agent?.utf8.contains(0) != true else {
        throw .creationFailed("Invalid window handle or user agent")
      }
      let hooks = Self.makeHooks(callbacks)
      guard
        let view = unsafe serena_web_create(
          backend, display, parent, configuration.javaScriptEnabled, agent, hooks
        )
      else {
        defer { hooks.release(hooks.token) }
        #if os(Windows)
          if let message = unsafe serena_web_creation_error_windows(),
            let detail = unsafe String(validatingCString: message), !detail.isEmpty
          {
            throw .creationFailed(detail)
          }
        #endif
        throw .creationFailed("Browser initialization failed. Check the runtime and window thread.")
      }
      self.address = UInt(bitPattern: view)
    #else
      throw .unavailable("This platform does not provide WebView2 or WebKitGTK")
    #endif
  }

  deinit {
    callbacks.cancelAll()
    #if os(Linux) || os(Windows)
      unsafe serena_web_destroy(OpaquePointer(bitPattern: address))
    #endif
  }

  func load(uri: String?, html: String?) throws(NativeSurfaceError) {
    #if os(Linux) || os(Windows)
      #if os(Windows)
        if let html, html.utf8.count > NativeBrowserCallbacks.htmlByteLimit {
          throw .invalidURL("WebView2 inline HTML exceeds 2 MiB")
        }
      #endif
      guard unsafe serena_web_load(OpaquePointer(bitPattern: address), uri, html) else {
        throw .creationFailed("The browser rejected the navigation request")
      }
    #else
      throw .invalidHandle
    #endif
  }

  func place(_ placement: NativeSurfacePlacement) {
    #if os(Linux) || os(Windows)
      let dimension = BrowserForeground.dimension
      let frame = placement.rect
      let clip = placement.clipRect
      let x = max(frame.x, clip.x)
      let y = max(frame.y, clip.y)
      let width = min(frame.x + frame.width, clip.x + clip.width) - x
      let height = min(frame.y + frame.height, clip.y + clip.height) - y
      unsafe serena_web_place(
        OpaquePointer(bitPattern: address), dimension(x), dimension(y),
        dimension(width), dimension(height), dimension(x) - dimension(frame.x),
        dimension(y) - dimension(frame.y), dimension(frame.width), dimension(frame.height),
        placement.isEffectivelyVisible
      )
    #endif
  }

  #if os(Linux) || os(Windows)
    /// Actual engine allocation relative to the clipping child window, on its owner thread.
    var viewport: (bounds: LayoutRect, mapped: Bool) {
      let value = unsafe serena_web_viewport(OpaquePointer(bitPattern: address))
      let bounds = LayoutRect(
        x: Float(value.x), y: Float(value.y), width: Float(value.width), height: Float(value.height)
      )
      return (bounds, value.mapped)
    }
  #endif

  func perform(_ command: WebViewCommand) {
    #if os(Linux) || os(Windows)
      let kind: Int
      var value: Double = 0
      switch command {
      case .back: kind = SERENA_WEB_BACK
      case .forward: kind = SERENA_WEB_FORWARD
      case .reload(let ignoreCache):
        kind = SERENA_WEB_RELOAD
        value = ignoreCache ? 1 : 0
      case .stopLoading: kind = SERENA_WEB_STOP
      case .pageZoom(let zoom):
        kind = SERENA_WEB_ZOOM
        value = zoom
        callbacks.zoom(zoom)
      case .detach: kind = SERENA_WEB_HIDE
      case .background, .obscuredInsets: return
      }
      unsafe serena_web_command(OpaquePointer(bitPattern: address), Int32(kind), value)
    #endif
  }

  func evaluate(_ script: String, token: UInt64) {
    #if os(Linux) || os(Windows)
      unsafe serena_web_evaluate(OpaquePointer(bitPattern: address), script, token)
    #endif
  }
}

#if os(Linux) || os(Windows)
  extension NativeBrowserLease {
    private static func object(_ token: UInt) -> Unmanaged<NativeBrowserCallbacks> {
      guard let raw = unsafe UnsafeRawPointer(bitPattern: token) else {
        preconditionFailure("Missing native callback token")
      }
      return unsafe Unmanaged<NativeBrowserCallbacks>.fromOpaque(raw)
    }

    private static func string(_ bytes: UnsafePointer<CChar>?) -> String? {
      guard let bytes = unsafe bytes else { return nil }
      return unsafe String(validatingCString: bytes)
    }

    private static func makeHooks(_ callbacks: NativeBrowserCallbacks) -> SerenaWebCallbacks {
      let token = unsafe UInt(bitPattern: Unmanaged.passRetained(callbacks).toOpaque())
      return unsafe SerenaWebCallbacks(
        token: token,
        release: { token in unsafe NativeBrowserLease.object(token).release() },
        prepare_html: { token, html in
          unsafe NativeBrowserLease.object(token).takeUnretainedValue().prepareHTML(
            NativeBrowserLease.string(html))
        },
        navigation: { token, url, mainFrame in
          guard let raw = unsafe NativeBrowserLease.string(url) else { return false }
          return unsafe NativeBrowserLease.object(token).takeUnretainedValue().allows(
            raw, isMainFrame: mainFrame)
        },
        changed: { token, url, title, loading, back, forward, error in
          unsafe NativeBrowserLease.object(token).takeUnretainedValue().changed(
            url: NativeBrowserLease.string(url), title: NativeBrowserLease.string(title),
            loading: loading,
            back: back, forward: forward, error: NativeBrowserLease.string(error)
          )
        },
        evaluated: { token, operation, json in
          unsafe NativeBrowserLease.object(token).takeUnretainedValue().evaluated(
            token: operation, json: NativeBrowserLease.string(json))
        }
      )
    }
  }
#endif
