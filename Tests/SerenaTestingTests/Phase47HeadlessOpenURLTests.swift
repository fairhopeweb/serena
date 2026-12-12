import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@testable import SerenaTesting

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@AppActor
@Observable
private final class Phase47HeadlessRouterModel {
  var activeRoute: String = "home"
  var handledCount: Int = 0
}

private struct Phase47DeepLinkAppView: View {
  let model: Phase47HeadlessRouterModel

  var body: some View {
    let swatchColor: Color =
      model.activeRoute == "home"
      ? Color(red: 0.15, green: 0.20, blue: 0.75, alpha: 1.0)
      : Color(red: 0.10, green: 0.72, blue: 0.30, alpha: 1.0)

    VStack(spacing: 8) {
      Rectangle()
        .fill(swatchColor)
        .frame(width: 120, height: 60)
        .id("route-swatch")
      Text("route:\(model.activeRoute):\(model.handledCount)")
        .id("route-label")
    }
    .padding(12)
    .onOpenURL { (url: URL) -> OpenURLAction.Result in
      if url.scheme?.lowercased() == "demo" {
        let hostPart = url.host ?? ""
        let pathPart = url.path
        model.activeRoute = "\(hostPart)\(pathPart)"
        model.handledCount += 1
        return .handled
      }
      return .systemAction
    }
  }
}

@Suite("Phase 47 — HeadlessSession.openURL End-to-End Routing & Pixel Proof")
struct Phase47HeadlessOpenURLTests {
  @Test(
    "HeadlessSession.openURL mutates @Observable state, updates semantic tree, & changes pixels")
  @AppActor
  func headlessSessionOpenURLEndToEnd() async throws {
    let model = Phase47HeadlessRouterModel()
    let session = try await HeadlessSession(width: 240, height: 140) {
      Phase47DeepLinkAppView(model: model)
    }

    let initialTree = try await session.treeJSON()
    #expect(initialTree.contains("route:home:0"))
    let beforePixels = try await session.framebuffer()

    // Unsafe URL is discarded with zero state or pixel change.
    let unsafeResult = try await session.openURL("javascript:alert(1)")
    #expect(unsafeResult == .discarded)
    #expect(model.activeRoute == "home")
    #expect(model.handledCount == 0)
    let afterUnsafePixels = try await session.framebuffer()
    #expect(afterUnsafePixels.bytes == beforePixels.bytes)

    // Unclaimed valid URL returns .systemAction with zero state change.
    let unclaimed = try await session.openURL("https://serena.dev/docs")
    #expect(unclaimed == .systemAction)
    #expect(model.activeRoute == "home")
    #expect(model.handledCount == 0)

    // Handled String deep link mutates @Observable state and updates rendered pixels & tree.
    let stringResult = try await session.openURL("demo://notes/42")
    #expect(stringResult == .handled)
    #expect(model.activeRoute == "notes/42")
    #expect(model.handledCount == 1)

    let afterTree = try await session.treeJSON()
    #expect(afterTree.contains("route:notes/42:1"))
    let afterPixels = try await session.framebuffer()
    #expect(afterPixels.bytes != beforePixels.bytes)

    // Handled FoundationEssentials URL overload routes identically.
    let url = try #require(URL(string: "demo://settings/profile"))
    let urlResult = try await session.openURL(url)
    #expect(urlResult == .handled)
    #expect(model.activeRoute == "settings/profile")
    #expect(model.handledCount == 2)
    let finalTree = try await session.treeJSON()
    #expect(finalTree.contains("route:settings/profile:2"))
  }
}
