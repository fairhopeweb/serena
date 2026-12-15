import Serena
import SerenaTesting
import Testing

@testable import SerenaHubReference

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Workspace as a public Serena consumer")
struct WorkspaceTests {
  @Test("SwiftPM ships the same variable font families as the desktop workspace")
  func fonts() {
    let args = CommandLine.arguments
    let executable =
      args.firstIndex(of: "--test-bundle-path").flatMap {
        args.indices.contains($0 + 1) ? args[$0 + 1] : nil
      } ?? args[0]
    let fonts = ReferenceFonts.load(relativeTo: executable)
    #expect(fonts.body == "Geist")
    #expect(fonts.mono == "Geist Mono")
  }
}

extension WorkspaceTests {
  @AppActor
  @Test("The three columns share focus, floating tabs and an independent lower pane")
  func switchTabs() async throws {
    let model = WorkspaceState()
    let session = try await HeadlessSession(width: 1440, height: 900, scale: 0.5) {
      Workspace(
        model: model, conversation: Text("Document review").id("discussion"),
        review: Color.teal.id("live-review"), console: Color.blue.id("live-console"))
    }
    let initial = try Tree.decode(try await session.treeJSON()).tree
    let review = try #require(initial.frame("live-review"))
    let console = try #require(initial.frame("live-console"))
    #expect(review.x >= 650 && review.width > 550)
    #expect(console.x == review.x && console.y >= review.y + review.height)
    #expect(console.height > 200)
    let note = try #require(initial.frame("workspace.tab.Notes"))
    #expect(note.y < review.y + 40)
    try await session.click(at: [note.x + note.width / 2, note.y + note.height / 2])
    #expect(model.selected == "Notes")
    #expect(try await session.explainLayout(key: "workspace.notes") != nil)
    #expect(try await session.explainLayout(key: "live-review") == nil)
    model.move([2], to: 0)
    #expect(model.tabs == ["Notes", "Review", "Activity"])
    model.sidebar.scrollTo(y: 190, animated: true)
    let trace = try await session.recordTrace(for: .milliseconds(120), fps: 120)
    #expect(trace.frameCount >= 14)
    #expect(!trace.hasHitch)
    let position = try #require(await session.host.scrollGeometry(forKey: "workspace.sidebar"))
    #expect(position.contentOffset.y > 0)
    #expect(model.sidebarOffset > 0)
    #expect(try await session.press(id: "workspace.tab.Review"))
    #expect(model.selected == "Review")
    let final = try Tree.decode(try await session.treeJSON()).tree
    #expect(final.frame("live-review") == review)
    #expect(final.frame("live-console") == console)
  }

  struct Tree: Decodable {
    static func decode(_ json: String) throws -> Tree {
      try JSONDecoder().decode(Tree.self, from: Data(json.utf8))
    }
    let tree: Node
    struct Node: Decodable {
      let key: String?
      let bounds: Bounds?
      let children: [Node]?
      func frame(_ id: String) -> Bounds? {
        if key == id { return bounds }
        return children?.lazy.compactMap { $0.frame(id) }.first
      }
    }
    struct Bounds: Decodable, Equatable {
      let x, y, width, height: Float
    }
  }
}

extension WorkspaceTests {
  @AppActor
  @Test("A compact workspace can change threads and restore the active draft")
  func compactWorkspace() async throws {
    let model = WorkspaceState()
    model.focusComposerOnOpen = true
    let session = try await HeadlessSession(width: 1_064, height: 760, scale: 0.5) {
      Workspace(
        model: model, conversation: Conversation(workspace: model), review: Color.teal,
        console: Color.blue)
    }
    let host = session.host
    _ = try await host.commitAndRender()
    let editor = try #require(host.semanticTree.node(forKey: "composer.editor")?.bounds)
    let row = try #require(host.semanticTree.node(forKey: "row.19999")?.bounds)
    #expect(editor.height >= 40)
    #expect(editor.y + editor.height <= 760)
    #expect(row.y + row.height <= editor.y)
    try #require(host.focusedNodeID != nil)
    try await session.type("Inspect")
    try await host.dispatch(.ime(.preedit("かな", 0..<3)))
    try #require(model.editor.controller.edit.isComposing)
    let first = model.feed
    model.thread = "Build and test"
    _ = try await host.commitAndRender()
    #expect(!model.editor.controller.edit.isComposing)
    #expect(model.editor.controller.text.isEmpty)
    #expect(model.feed !== first)
    model.thread = "Document review"
    _ = try await host.commitAndRender()
    #expect(model.editor.controller.text == "Inspect")
    #expect(model.feed === first)
    try #require(await session.press(id: "split.sidebar.toggle"))
    #expect(model.compactSidebar)
    #expect(try await session.explainLayout(key: "workspace.sidebar") != nil)
    try #require(await session.press(id: "split.sidebar.toggle"))
    #expect(!model.compactSidebar)
    #expect(try await session.explainLayout(key: "workspace.sidebar") == nil)
    #expect(try await session.press(id: "composer.send"))
    #expect(first.message(20_000)?.text == "Inspect")
    #expect(model.editor.controller.text.isEmpty)
    #expect(await session.scrollVelocity(forKey: "missing") == nil)
    #expect(await !session.fling(forKey: "feed.Document review", velocity: [.infinity, 0]))
  }
}

extension WorkspaceTests {
  @AppActor
  @Test("The complete desktop workspace keeps the last message and editor inside all three panes")
  func desktopFrame() async throws {
    let model = WorkspaceState()
    let session = try await HeadlessSession(width: 1440, height: 900, scale: 1) {
      Workspace(
        model: model, conversation: Conversation(workspace: model),
        review: PortableReview(), console: ReportPreview())
    }
    let geometry = session.host.semanticTree
    for key in ["split.sidebar", "split.content", "split.detail"] {
      let bounds = try #require(geometry.node(forKey: key)?.bounds)
      #expect(bounds.y == 0)
      #expect(bounds.height == 900)
    }
    let sidebar = try #require(geometry.node(forKey: "workspace.sidebar")?.bounds)
    #expect(sidebar.y + sidebar.height <= 900)
    let editor = try #require(geometry.node(forKey: "composer.editor")?.bounds)
    let reply = try #require(geometry.node(forKey: "row.19999")?.bounds)
    let overlay = try #require(geometry.node(forKey: "composer")?.bounds)
    #expect(editor.y + editor.height <= 900)
    #expect(overlay.y + overlay.height == 900)
    #expect(abs(reply.y + reply.height - overlay.y) < 0.01)
    #expect(model.feed.list.scrollOffset == model.feed.list.maxScrollOffset)
  }

  @AppActor
  @Test("Conversation and Quick compose deliver attachment data that can be copied after send")
  func attachments() async throws {
    let workspace = WorkspaceState()
    workspace.thread = "Build and test"
    let feed = workspace.feed
    let conversation = try await HeadlessSession(width: 484, height: 900, scale: 0.5) {
      Conversation(workspace: workspace)
    }
    let composer = try #require(conversation.host.semanticTree.node(forKey: "composer"))
    #expect(composer.bounds.width == 484)
    let panel = try await HeadlessSession(width: 560, height: 320, scale: 0.5) {
      QuickPanel(composer: workspace.quick, workspace: workspace)
    }
    var image = ClipboardPayload.plainText("Preview")
    image.set([137, 80, 78, 71, 13, 10, 26, 10], for: .png)
    let rich = ClipboardPayload(representations: [.rtf: Array("{\\rtf1 Content}".utf8)])
    let paste = ClipboardPayload.plainText(
      (1...50).map(String.init).joined(separator: "\n"), isConcealed: true)
    let editor = workspace.editor
    let quick = workspace.quick.editor
    editor.controller.setText("Review this")
    #expect(editor.handlePaste(paste))
    #expect(editor.handlePaste(rich))
    #expect(quick.handlePaste(image))
    quick.drop(.init(paths: ["/tmp/Build notes.mov"]))
    let items = editor.attachments
    let extra = quick.attachments
    try #require(try await conversation.press(id: "composer.send"))
    try #require(try await panel.press(id: "composer.send"))
    #expect(editor.attachments.isEmpty && quick.attachments.isEmpty)
    let first = try #require(feed.message(200))
    let next = try #require(feed.message(201))
    #expect(first.text == "Review this")
    #expect(next.text.isEmpty)
    #expect(first.attachments == items)
    #expect(next.attachments == extra)
    #expect(first.attachments.first?.data.payload == paste)
    #expect(first.attachments.last?.data.payload == rich)
    #expect(next.attachments.first?.data.payload == image)
    #expect(next.attachments.last?.data.paths == ["/tmp/Build notes.mov"])
    #expect(
      next.attachments.last?.data.payload.uriList?.first?.hasSuffix("Build%20notes.mov") == true)
    for item in items + extra {
      let id = "attachment.\(item.id)"
      #expect(try await conversation.explainLayout(key: id) != nil)
      try #require(try await conversation.press(id: "attachment.copy.\(item.id)"))
      #expect(conversation.host.clipboard.read() == item.data.payload)
    }
  }
}

extension WorkspaceTests {
  @Test("A promised video belongs to the original draft even at the same point")
  @AppActor
  func promisedAttachment() async throws {
    let workspace = WorkspaceState()
    let editor = workspace.editor
    let session = try await HeadlessSession(width: 484, height: 540, scale: 0.5) {
      Conversation(workspace: workspace)
    }
    let host = session.host
    let field = try #require(host.semanticTree.node(forKey: "composer.editor")?.bounds)
    let point = SIMD2(field.x + 18, field.y + 12)
    let drag = FileDragEvent(position: point, kinds: [.file, .video])
    let file = FileDropEvent(paths: ["/tmp/video.mov"], position: point)
    try await host.dispatch(.fileDragHover(drag))
    #expect(editor.isTargeted)
    try await host.dispatch(.fileDropBegan(.init(rawValue: 1), drag))
    workspace.thread = "Build and test"
    try await host.dispatch(.fileDropResolved(.init(rawValue: 1), file))
    #expect(editor.attachments.isEmpty)
    _ = try await host.commitAndRender()
    try await host.dispatch(.fileDropBegan(.init(rawValue: 2), drag))
    workspace.thread = "Document review"
    workspace.thread = "Build and test"
    _ = try await host.commitAndRender()
    try await host.dispatch(.fileDropResolved(.init(rawValue: 2), file))
    #expect(editor.attachments.isEmpty)
    try await host.dispatch(.fileDropBegan(.init(rawValue: 4), drag))
    editor.controller.apply(.insertText("Sending before the transfer finishes"))
    editor.send(workspace.send)
    #expect(editor.controller.text.isEmpty)
    try await host.dispatch(.fileDropResolved(.init(rawValue: 4), file))
    #expect(editor.attachments.isEmpty)
    _ = try await host.commitAndRender()
    let active = try #require(host.semanticTree.node(forKey: "composer.editor")?.bounds)
    #expect(active == field)
    try await host.dispatch(.fileDragHover(drag))
    #expect(editor.isTargeted)
    try await host.dispatch(.fileDropBegan(.init(rawValue: 3), drag))
    try await host.dispatch(.fileDropResolved(.init(rawValue: 3), file))
    #expect(editor.attachments.count == 1)
  }
}
