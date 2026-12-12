import SerenaCore
import SerenaHostSPI
import SerenaLayout
import Testing

@Suite("SerenaHostSPI — NativeSurface & WebViewHostValidator")
struct NativeSurfaceSPITests {
  @Test("NativeSurfaceID generates monotonic non-zero IDs and EmbeddedSurfaceHandle validity")
  func nativeSurfaceIDAndHandleSemantics() {
    let first = NativeSurfaceID.next()
    let second = NativeSurfaceID.next()
    let third = NativeSurfaceID.next()
    #expect(first.rawValue > 0)
    #expect(second.rawValue > first.rawValue)
    #expect(third.rawValue > second.rawValue)

    #expect(!EmbeddedSurfaceHandle.invalid.isValid)
    #expect(EmbeddedSurfaceHandle.invalid.rawValue == 0)
    #expect(EmbeddedSurfaceHandle(rawValue: 42).isValid)
  }

  @Test("NativeSurfacePlacement sanitizes non-finite values and enforces visibility rules")
  func placementSanitizationAndVisibilityRules() {
    let id = NativeSurfaceID.next()
    let dirty = NativeSurfacePlacement(
      id: id,
      rect: LayoutRect(x: .nan, y: .infinity, width: -10, height: .nan),
      clipRect: LayoutRect(x: -.infinity, y: 12, width: 200, height: -5),
      cornerRadius: -4,
      opacity: .nan,
      scaleFactor: .infinity
    )
    #expect(dirty.rect == LayoutRect(x: 0, y: 0, width: 0, height: 0))
    #expect(dirty.clipRect == LayoutRect(x: 0, y: 12, width: 200, height: 0))
    #expect(dirty.cornerRadius == 0)
    #expect(dirty.opacity == 0)
    #expect(dirty.scaleFactor == 1)
    #expect(!dirty.isEffectivelyVisible)

    let visible = NativeSurfacePlacement(
      id: id,
      rect: LayoutRect(x: 10, y: 20, width: 320, height: 240),
      clipRect: LayoutRect(x: 10, y: 20, width: 300, height: 200),
      cornerRadius: 8,
      opacity: 1.5,
      scaleFactor: 2.0
    )
    #expect(visible.opacity == 1.0)
    #expect(visible.scaleFactor == 2.0)
    #expect(visible.isEffectivelyVisible)

    var hidden = visible
    hidden.isHidden = true
    #expect(!hidden.isEffectivelyVisible)

    var occluded = visible
    occluded.isOccludedByOverlay = true
    #expect(!occluded.isEffectivelyVisible)

    var zeroOpacity = visible
    zeroOpacity.opacity = 0
    #expect(!zeroOpacity.isEffectivelyVisible)

    var clippedOut = visible
    clippedOut.clipRect = LayoutRect(x: 10, y: 20, width: 0, height: 200)
    #expect(!clippedOut.isEffectivelyVisible)
  }

  @Test("NativeSurfaceSnapshot validates RGBA byte count, overflow, and 16M pixel cap")
  func snapshotValidation() {
    let validRGBA = [UInt8](repeating: 255, count: 4 * 3 * 4)
    let snap = NativeSurfaceSnapshot(width: 4, height: 3, rgba: validRGBA)
    #expect(snap != nil)
    #expect(snap?.width == 4)
    #expect(snap?.height == 3)
    #expect(snap?.rgba.count == 48)

    #expect(NativeSurfaceSnapshot(width: 0, height: 3, rgba: []) == nil)
    #expect(NativeSurfaceSnapshot(width: -2, height: 3, rgba: []) == nil)
    #expect(NativeSurfaceSnapshot(width: 4, height: 3, rgba: [0, 0, 0]) == nil)
    #expect(NativeSurfaceSnapshot(width: 5_000, height: 5_000, rgba: []) == nil)
    #expect(NativeSurfaceSnapshot(width: Int.max, height: 2, rgba: []) == nil)
  }

  @Test("WebViewHostValidator enforces schemes, RFC 3986 hosts, IPv6, & exact/subdomain allowlists")
  func hostValidatorSchemesAndAllowlist() throws {
    let urlA = "https://example.com/path?a=1#b"
    let urlB = "http://localhost:8080/health"
    let urlC = "https://[::1]:8443/api"
    #expect(try WebViewHostValidator.validateURL(urlA) == urlA)
    #expect(try WebViewHostValidator.validateURL(urlB) == urlB)
    #expect(try WebViewHostValidator.validateURL(urlC) == urlC)
    #expect(try WebViewHostValidator.validateURL("about:blank") == "about:blank")
    #expect(
      try WebViewHostValidator.validateURL("about:blank", allowedHosts: ["example.com"])
        == "about:blank"
    )
    #expect(try WebViewHostValidator.validateURL(urlC, allowedHosts: ["[::1]"]) == urlC)

    let allow = [" Example.COM ", ".docs.swift.org"]
    #expect(
      try WebViewHostValidator.validateURL("https://example.com/login", allowedHosts: allow)
        == "https://example.com/login"
    )
    #expect(
      try WebViewHostValidator.validateURL("https://api.example.com/v2", allowedHosts: allow)
        == "https://api.example.com/v2"
    )
    #expect(
      try WebViewHostValidator.validateURL("https://A.B.DOCS.SWIFT.ORG/", allowedHosts: allow)
        == "https://A.B.DOCS.SWIFT.ORG/"
    )

    #expect(throws: NativeSurfaceError.hostNotAllowed("evil-example.com")) {
      try WebViewHostValidator.validateURL("https://evil-example.com/login", allowedHosts: allow)
    }
    #expect(throws: NativeSurfaceError.hostNotAllowed("other.org")) {
      try WebViewHostValidator.validateURL("https://other.org/", allowedHosts: allow)
    }

    #expect(WebViewHostValidator.isHostAllowed("example.com", allowedHosts: []))
    #expect(WebViewHostValidator.isHostAllowed("[::1]", allowedHosts: ["[::1]"]))
    #expect(!WebViewHostValidator.isHostAllowed("", allowedHosts: []))
    #expect(!WebViewHostValidator.isHostAllowed("bad host!", allowedHosts: []))
    #expect(!WebViewHostValidator.isHostAllowed("example.com.", allowedHosts: []))
    #expect(!WebViewHostValidator.isHostAllowed("..example.com", allowedHosts: ["example.com"]))
  }

  @Test("WebViewHostValidator blocks dangerous schemes, userinfo, control chars, & bad baseURLs")
  func hostValidatorSpoofingAndBaseURLDefenses() throws {
    let allow = ["Example.COM", ".docs.swift.org"]
    let invalidSamples: [String] = [
      "",
      "javascript:alert(1)",
      "JAVASCRIPT:void(0)",
      "vbscript:msgbox(1)",
      "data:text/html,<h1>hi</h1>",
      "file:///etc/passwd",
      "about:srcdoc",
      "https://user@example.com/",
      "https://evil\\@example.com/",
      "https://example.com:99999/",
      "https://example.com\n/evil",
    ]
    for bad in invalidSamples {
      #expect(throws: (any Error).self) {
        try WebViewHostValidator.validateURL(bad, allowedHosts: allow)
      }
      #expect(throws: (any Error).self) {
        try WebViewHostValidator.validateURL(bad, allowedHosts: [])
      }
    }

    #expect(try WebViewHostValidator.validateBaseURL(nil, allowedHosts: allow) == nil)
    #expect(
      try WebViewHostValidator.validateBaseURL("https://example.com/", allowedHosts: allow)
        == "https://example.com/"
    )
    #expect(throws: (any Error).self) {
      try WebViewHostValidator.validateBaseURL("about:blank", allowedHosts: [])
    }
    #expect(throws: NativeSurfaceError.hostNotAllowed("evil.com")) {
      try WebViewHostValidator.validateBaseURL("https://evil.com/", allowedHosts: allow)
    }
  }
}
