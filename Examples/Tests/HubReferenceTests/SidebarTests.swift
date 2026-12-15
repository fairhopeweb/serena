import Observation
import Serena
import SerenaTesting
import Testing

@testable import SerenaHubReference

@AppActor
@Suite("Workspace sidebar")
struct SidebarTests {
  @AppActor @Observable
  final class Panes {
    var ready = false
  }

  private struct DeferredPane<Content: View>: View {
    let panes: Panes
    let content: Content

    var body: some View {
      if panes.ready {
        content
      } else {
        Text("Loading…")
      }
    }
  }

  @Test("Deferred panes preserve sidebar scrolling during six resizes and a streaming reply")
  func scrollWhileStreaming() async throws {
    let workspace = WorkspaceState()
    workspace.focusComposerOnOpen = true
    let panes = Panes()
    let session = try await HeadlessSession(width: 1440, height: 900, scale: 0.25) {
      Workspace(
        model: workspace, conversation: Conversation(workspace: workspace),
        review: DeferredPane(panes: panes, content: PortableReview()),
        console: DeferredPane(panes: panes, content: ReportPreview().id("console")))
    }
    let host = session.host
    let sidebar = "workspace.sidebar"
    let feed = workspace.feed
    try #require(feed.list.count == 20_000)
    _ = try await host.commitAndRender()
    try #require(workspace.editor.isFocused)
    #expect(host.semanticTree.node(forKey: "console") == nil)
    panes.ready = true
    _ = try await host.commitAndRender()
    try #require(host.semanticTree.node(forKey: "console") != nil)
    try await host.dispatch(.nativeSurfaceFocused)
    _ = try await host.commitAndRender()
    try #require(!workspace.editor.isFocused)
    let initial = try #require(await host.scrollGeometry(forKey: sidebar))
    try #require(initial.contentSize.y - initial.containerSize.y >= 192)
    let widths: [Float] = [1390, 1340, 1260, 1310, 1380, 1440]
    for step in 1...20 {
      feed.stream(" \(step)")
      if step.isMultiple(of: 3) {
        try await host.dispatch(.resize(width: widths[step / 3 - 1], height: 900))
        let before = workspace.sidebarOffset
        try await session.scroll(at: [108, 175], delta: [0, 32])
        #expect(workspace.sidebarOffset > before)
      }
      try await session.advance(by: .milliseconds(60), fps: 16)
      let geometry = try #require(await host.scrollGeometry(forKey: sidebar))
      #expect(workspace.sidebarOffset == geometry.contentOffset.y)
      #expect(feed.list.scrollOffset == feed.list.maxScrollOffset)
    }
    let scrolled = workspace.sidebarOffset
    try #require(scrolled >= 192)
    workspace.sidebar.scrollTo(y: 0, animated: true)
    try await session.advance(by: .milliseconds(120), fps: 30)
    let returning = try #require(await host.scrollGeometry(forKey: sidebar))
    #expect(returning.contentOffset.y < scrolled)
    #expect(workspace.sidebarOffset == returning.contentOffset.y)
    workspace.sidebar.scrollTo(y: 180)
    _ = try await host.commitAndRender()
    let final = try #require(await host.scrollGeometry(forKey: sidebar))
    #expect(final.contentOffset.y == 180)
    #expect(workspace.sidebarOffset == 180)
  }
}
