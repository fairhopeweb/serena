import Serena
import SerenaRender
import SerenaTesting
import Testing

@testable import SerenaMail

@Suite("Mail desktop lab")
@AppActor
struct DesktopLabTests {
  @Test func launchCatalogAndCommands() async throws {
    let regular = AppSceneCatalog.resolve(SerenaMailApp())
    #expect(regular.windows.filter(\.autoOpenOnLaunch).map(\.id) == ["main"])
    #expect(regular.commandMenus.isEmpty)
    let options = try SerenaMailApp.ExtraOptions(arguments: ["--desktop-lab"])
    let catalog = AppSceneCatalog.resolve(SerenaMailApp(options: options))
    #expect(catalog.namedScenes.isEmpty)
    #expect(catalog.windows.map(\.id) == ["desktop-lab"])
    let lab = try #require(catalog.windows.first)
    #expect(lab.autoOpenOnLaunch && lab.width == 600 && lab.height == 460)
    let session = try await HeadlessSession(width: lab.width, height: lab.height) { lab.makeRoot() }
    try await session.settle()
    let png = try await session.snapPNG()
    #expect(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    let before = try await session.framebuffer()
    let tree = try await session.treeJSON()
    for label in ["desktop-lab", "Focus probe", "Choose file", "Native commands: 0"] {
      #expect(tree.contains(label))
    }
    let menu = try #require(catalog.commandMenus.first)
    #expect(menu.title == "Lab")
    let command = try #require(menu.items.first { $0.id == "lab-record" })
    let record = try #require(command.action)
    record()
    try await session.settle()
    #expect(try await session.treeJSON().contains("Native commands: 1"))
    #expect(try await session.press(id: "lab-menu"))
    #expect(try await session.press(id: "lab-record-local"))
    #expect(try await session.treeJSON().contains("In-window commands: 1"))
    let after = try await session.framebuffer()
    #expect(PixelDiff.compare(before, after).mismatchedPixels > 0)

    #expect(try await session.treeJSON().contains("Native commands: 1"))
  }

  @Test func dialogRestoresProbeFocus() async throws {
    let session = try await HeadlessSession(width: 600, height: 460) { MailDesktopLab() }
    // Headless file dialogs cancel by default.
    try await checkDialog("Cancelled", typing: "A", in: session)
    session.host.root.chooseFile = { .selected(["/synthetic/test.txt"]) }
    try await checkDialog("Accepted", typing: "B", in: session)
    session.host.root.chooseFile = { .unavailable("No lab dialog driver") }
    try await checkDialog("Unavailable", typing: "C", in: session)
    let result = try await session.treeJSON()
    #expect(result.contains("ABC"))
    #expect(!result.contains("test.txt"))
    #expect(result.contains("Native commands: 0"))
  }

  @Test func windowLosesFocusWhileDialogIsOpen() async throws {
    let responses = AsyncStream<FileDialogResult>.makeStream()
    defer { responses.continuation.finish() }
    var lab = MailDesktopLab()
    lab.chooseFile = {
      var iterator = responses.stream.makeAsyncIterator()
      return await iterator.next() ?? .cancelled
    }
    let session = try await HeadlessSession(width: 600, height: 460) { lab }
    #expect(try await session.focus(id: "lab-probe"))
    #expect(try await session.press(id: "lab-choose"))
    #expect(try await session.treeJSON().contains("Dialog: Open"))
    try await session.host.dispatch(.focusChange(false))
    #expect(try await session.treeJSON().contains("Probe focus: no"))
    try await session.host.dispatch(.focusChange(true))
    responses.continuation.yield(.selected(["lab.txt"]))
    try await session.settle()
    #expect(try await session.treeJSON().contains("Probe focus: yes"))
    try await session.type("Restored")
    #expect(try await session.treeJSON().contains("Restored"))
  }

  private func checkDialog(
    _ status: String, typing text: String, in session: HeadlessSession<MailDesktopLab>
  ) async throws {
    #expect(try await session.focus(id: "lab-choose"))
    #expect(try await session.treeJSON().contains("Probe focus: no"))
    #expect(try await session.press(id: "lab-choose"))
    try await session.settle()
    let tree = try await session.treeJSON()
    #expect(tree.contains("Dialog: \(status)"))
    #expect(tree.contains("Probe focus: yes"))
    try await session.type(text)
  }

  @Test func dropsStayInTheirWindowAndDoNotReplaceHostCallback() async throws {
    let session = try await HeadlessSession(width: 600, height: 400) { MailDesktopLab() }
    let other = try await HeadlessSession(width: 600, height: 400) { MailDesktopLab() }
    var received: [[String]] = []
    session.host.onFileDrop = { received.append($0.paths) }
    try await session.host.dispatch(.fileDrop(.init(text: "Ignore text")))
    #expect(try await session.treeJSON().contains("Drops: 0 · Files: 0"))
    let first = ["/synthetic/example.txt"]
    try await session.host.dispatch(.fileDrop(.init(paths: first)))
    let tree = try await session.treeJSON()
    #expect(tree.contains("Drops: 1 · Files: 1"))
    #expect(!tree.contains("example.txt"))
    let batch = ["a", "b"]
    try await session.host.dispatch(.fileDrop(.init(paths: batch)))
    #expect(try await session.treeJSON().contains("Drops: 2 · Files: 3"))
    #expect(received == [[], first, batch])
    #expect(try await other.treeJSON().contains("Drops: 0 · Files: 0"))
  }

  @Test func hiddenAndMaskReceiversNeverSeeDropPaths() async throws {
    var receipts: [String] = []
    func receivers(_ key: String) -> some View {
      VStack {
        Text("Hidden").onFileDrop { _ in receipts.append("hidden") }.hidden()
        VStack {
          Text("Child").onFileDrop { _ in receipts.append("child") }
        }.hidden()
        Text("Disabled").disabled(true).onFileDrop { _ in receipts.append("disabled") }
        Text("Passive").onFileDrop { _ in receipts.append("passive") }
          .environment(\.isEnabled, false)
        Group {
          Text("A")
          Text("B")
        }.onFileDrop { _ in receipts.append("hidden group") }.hidden()
        Group {
          Text("C")
          Text("D")
        }.onFileDrop { _ in receipts.append("disabled group") }.disabled()
        Group {
          Text("E")
          Text("F")
        }.onAppear {}.onFileDrop { _ in receipts.append("hidden lifecycle group") }.hidden()
        Group {
          Text("G")
          Text("H")
        }
        .onFileDrop { _ in receipts.append("disabled inner") }
        .onFileDrop { _ in receipts.append("disabled outer") }
        .disabled()
        Text("Visible").id(key).mask {
          Text("Mask").onFileDrop { _ in receipts.append("mask") }
        }
        .onFileDrop { _ in receipts.append("first") }
        .onFileDrop { _ in receipts.append("second") }
      }
    }
    let session = try await HeadlessSession {
      VStack {
        receivers("direct")
        ObservedSubtree(id: "cached") { receivers("cached-drop") }
        VStack {
          ObservedSubtree(id: "nested") { receivers("nested-drop") }
        }.hidden()
      }
    }
    for _ in 0..<2 {
      receipts.removeAll()
      for key in ["direct", "cached-drop"] {
        let tree = try MailTests.Tree.decode(try await session.treeJSON())
        let rect = try #require(tree.tree.frame(key))
        let point = SIMD2(rect.x + rect.width / 2, rect.y + rect.height / 2)
        try await session.host.dispatch(.fileDrop(.init(paths: ["synthetic"], position: point)))
      }
      #expect(receipts == ["first", "first"])
      try await session.setTheme(.light)
    }
    try await session.host.dispatch(.closeRequested)
    try await session.host.dispatch(.fileDrop(.init(paths: ["after-close"])))
    #expect(receipts.count == 2)
  }

  @Test func modalScopeExcludesBackgroundReceivers() async throws {
    var receipts: [String] = []
    let session = try await HeadlessSession {
      VStack {
        Text("Background").onFileDrop { _ in receipts.append("background") }
        VStack {
          Text("Active").id("active").onFileDrop { _ in receipts.append("active") }
        }.modal()
      }
    }
    let tree = try MailTests.Tree.decode(try await session.treeJSON())
    let rect = try #require(tree.tree.frame("active"))
    let point = SIMD2(rect.x + rect.width / 2, rect.y + rect.height / 2)
    try await session.host.dispatch(.fileDrop(.init(paths: ["synthetic"], position: point)))
    #expect(receipts == ["active"])
  }

  @Test func dropHandlerSurvivesCachedCommitsAndLeavesWithItsView() async throws {
    var deliveries = 0
    var builds = 0
    func receiver() -> some View {
      builds += 1
      return Text("Drop here").onFileDrop { _ in deliveries += 1 }
    }
    let session = try await HeadlessSession {
      AnyView(ObservedSubtree(id: "receiver") { receiver() })
    }
    try await session.setTheme(.light)
    try await session.setTheme(.light)
    #expect(builds == 1)
    try await session.host.dispatch(.fileDrop(.init(paths: ["a"])))
    #expect(deliveries == 1)
    session.host.root = AnyView(Text("Replacement").onFileDrop { _ in deliveries += 10 })
    try await session.settle()
    try await session.host.dispatch(.fileDrop(.init(paths: ["b"])))
    #expect(deliveries == 11)
    session.host.root = AnyView(Text("No destination"))
    try await session.settle()
    try await session.host.dispatch(.fileDrop(.init(paths: ["c"])))
    #expect(deliveries == 11)
  }
}
