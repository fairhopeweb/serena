import Serena
import SerenaTesting
import SerenaWebView
import Testing

@Suite("External document pane")
struct BrowserDocumentTests {
  @Test("An isolated client can exchange structured arguments and snapshot a region")
  @AppActor
  func isolatedDocument() async throws {
    let store = WebViewDataStore.ephemeral()
    let tab = WebViewController(
      content: .html("<title>Document</title>"), configuration: .init(dataStore: store))
    defer { tab.close() }
    let session = try await HeadlessSession(width: 400, height: 300) {
      WebView(controller: tab)
    }
    #expect(tab.title == "Document")
    let payload: WebViewJSValue = .object([
      "active": .bool(false), "page": .int(1), "scale": .double(1.25),
    ])
    let reply = try await tab.callAsyncJavaScript(
      "return value;", arguments: ["value": payload], in: .named("document"))
    #expect(reply == payload)
    tab.setPageZoom(1.25)
    try await session.advance(by: .milliseconds(16))
    #expect(tab.pageZoom == 1.25)
    let image = try await tab.captureSnapshot(rect: .init(x: 12, y: 24, width: 60, height: 30))
    #expect(image.width == 60 && image.height == 30)
    tab.close()
    await #expect(throws: NativeSurfaceError.self) {
      try await tab.evaluateJavaScript("true")
    }
  }
}
