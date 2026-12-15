#if os(macOS)
  internal import SerenaHostSPI
  private import SerenaMacWindow
  private import Synchronization
  internal import WebKit

  extension WebViewContentWorld {
    @MainActor
    internal var native: WKContentWorld {
      switch self {
      case .page: .page
      case .defaultClient: .defaultClient
      case .named(let name): .world(name: name)
      }
    }
  }

  extension WebViewJSValue {
    /// Walk the bridged object graph synchronously. NSNumber also bridges 0 and 1 to Bool.
    @MainActor
    internal static func convert(_ value: Any?, depth: Int = 0) throws -> Self {
      guard depth <= 64 else { throw NativeSurfaceError.creationFailed("JavaScript nesting limit") }
      guard let value, !(value as AnyObject is NSNull) else { return .null }
      if let number = value as? NSNumber {
        if type(of: number) == type(of: NSNumber(value: true)) { return .bool(number.boolValue) }
        if let integer = Int(exactly: number.doubleValue) { return .int(integer) }
        return .double(number.doubleValue)
      }
      if let string = value as? String { return .string(string) }
      if let items = value as? [Any] {
        return .array(try items.map { try convert($0, depth: depth + 1) })
      }
      if let items = value as? [String: Any] {
        return .object(try items.mapValues { try convert($0, depth: depth + 1) })
      }
      throw NativeSurfaceError.creationFailed("Unsupported JavaScript value")
    }

    @MainActor
    internal var native: Any {
      switch self {
      case .null: NSNull()
      case .bool(let value): value
      case .int(let value): value
      case .double(let value): value
      case .string(let value): value
      case .array(let values): values.map(\.native)
      case .object(let values): values.mapValues(\.native)
      }
    }
  }

  extension WKFrameInfo {
    internal var portable: WebViewFrameInfo {
      let origin = securityOrigin
      let port = origin.port > 0 ? ":\(origin.port)" : ""
      return .init(
        isMainFrame: isMainFrame, origin: "\(origin.protocol)://\(origin.host)\(port)",
        url: request.url
      )
    }
  }

  /// Own each completion independently of the task doing the work. WebKit requires exactly one
  /// reply even if the task ignores cancellation or the tab is destroyed while it is suspended.
  @MainActor
  internal final class ReplyOnceGate {
    typealias Completion = @MainActor (Result<WebViewJSValue, any Error>) -> Void
    private var completion: Completion?
    private weak var surface: MacWebViewSurface?
    private var task: Task<Void, Never>?

    init(surface: MacWebViewSurface, completion: @escaping Completion) {
      self.surface = surface
      self.completion = completion
      let registered = surface.state.withLock { state in
        guard !state.isDestroyed else { return false }
        state.replies[ObjectIdentifier(self)] = self
        return true
      }
      if !registered { cancel() }
    }

    func finish(_ result: Result<WebViewJSValue, any Error>) {
      guard let completion else { return }
      self.completion = nil
      task = nil
      surface?.state.withLock { _ = $0.replies.removeValue(forKey: ObjectIdentifier(self)) }
      completion(result)
    }

    func cancel() {
      task?.cancel()
      finish(.failure(CancellationError()))
    }

    func run(_ handler: WebViewScriptMessageHandler, request: WebViewScriptRequest) {
      guard completion != nil else { return }
      task = Task { [weak self] in
        do {
          try Task.checkCancellation()
          let value = try await handler.handler(request)
          try Task.checkCancellation()
          self?.finish(.success(value))
        } catch { self?.finish(.failure(error)) }
      }
    }
  }

  @MainActor
  internal final class WebKitReplyHandler: NSObject, WKScriptMessageHandlerWithReply {
    private weak var surface: MacWebViewSurface?
    private let registration: WebViewScriptMessageHandler

    init(surface: MacWebViewSurface, registration: WebViewScriptMessageHandler) {
      self.surface = surface
      self.registration = registration
    }

    func userContentController(
      _: WKUserContentController, didReceive message: WKScriptMessage,
      replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
      guard let surface else { return replyHandler(nil, "WebView closed") }
      let gate = ReplyOnceGate(surface: surface) { result in
        switch result {
        case .success(let value): replyHandler(value.native, nil)
        case .failure(let error): replyHandler(nil, String(describing: error))
        }
      }
      do {
        let request = WebViewScriptRequest(
          name: message.name, body: try .convert(message.body),
          frameInfo: message.frameInfo.portable
        )
        gate.run(registration, request: request)
      } catch { gate.finish(.failure(error)) }
    }
  }

  private final class Evaluation: Sendable {
    @MainActor private var gate: ReplyOnceGate?
    @MainActor private var cancelled = false

    @MainActor
    func cancel() {
      cancelled = true
      gate?.cancel()
    }

    @MainActor
    func begin(
      _ surface: MacWebViewSurface, script: String, arguments: [String: WebViewJSValue]?,
      world: WebViewContentWorld, continuation: CheckedContinuation<WebViewJSValue, any Error>
    ) {
      guard !cancelled, !surface.isDestroyed, surface.configuration.javaScriptEnabled,
        let view = surface.uiBox.resources?.webView
      else { return continuation.resume(throwing: CancellationError()) }
      let pending = ReplyOnceGate(surface: surface) { continuation.resume(with: $0) }
      gate = pending
      let complete: @MainActor (Result<Any, any Error>) -> Void = { result in
        do { pending.finish(.success(try .convert(result.get()))) } catch {
          pending.finish(.failure(error))
        }
      }
      if let arguments {
        view.callAsyncJavaScript(
          script, arguments: arguments.mapValues(\.native), in: nil, in: world.native,
          completionHandler: complete
        )
      } else {
        view.evaluateJavaScript(script, in: nil, in: world.native, completionHandler: complete)
      }
    }
  }

  extension MacWebViewSurface {
    internal func evaluate(
      _ script: String, arguments: [String: WebViewJSValue]?, world: WebViewContentWorld
    ) async throws -> WebViewJSValue {
      let operation = Evaluation()
      return try await withTaskCancellationHandler {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
          MacThread0Trampoline.performOnMainThread {
            operation.begin(
              self, script: script, arguments: arguments, world: world, continuation: continuation
            )
          }
        }
      } onCancel: {
        MacThread0Trampoline.performOnMainThread { operation.cancel() }
      }
    }
  }
#endif
