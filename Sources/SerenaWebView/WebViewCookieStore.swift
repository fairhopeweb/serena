public import SerenaHostSPI

#if os(macOS)
  private import SerenaMacWebView
#endif

extension WebViewDataStore {
  /// Access the shared session before its first visible tab is mounted.
  public var cookieStore: WebViewCookieStore { WebViewCookieStore(token: self) }
}

public struct WebViewCookieStore: Sendable {
  fileprivate let token: WebViewDataStore

  public func allCookies() async -> [WebViewCookie] {
    #if os(macOS)
      await WebKitSession.cookies(token)
    #else
      token.portableCookies()
    #endif
  }

  public func setCookie(_ cookie: WebViewCookie) async throws {
    try Task.checkCancellation()
    #if os(macOS)
      try await WebKitSession.update(cookie, token: token, delete: false)
    #else
      token.updatePortableCookie(cookie, delete: false)
    #endif
  }

  public func deleteCookie(_ cookie: WebViewCookie) async throws {
    try Task.checkCancellation()
    #if os(macOS)
      try await WebKitSession.update(cookie, token: token, delete: true)
    #else
      token.updatePortableCookie(cookie, delete: true)
    #endif
  }
}
