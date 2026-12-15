import Serena
import SerenaRender
import SerenaTesting
import Testing

@testable import SerenaMail

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite("Fieldwork Mail")
@AppActor
struct MailTests {
  @Test func symbolsResolve() {
    let names =
      MailboxKind.allCases.map(\.symbolName) + [
        "panel-left", "square.and.pencil", "search", "x", "slider.horizontal.3", "paperclip",
        "star.fill", "envelope.open", "envelope", "arrow.turn.up.left", "chevron-down",
        "chevron-right",
      ]
    for name in names {
      #expect(SerenaStarterSymbolPack.shared.symbol(named: name) != nil, "Missing \(name)")
    }
  }

  @Test func inboxSelectionAndAppearance() async throws {
    let model = MailModel.preset(for: "inbox-light")
    let session = try await HeadlessSession(width: 1280, height: 800, theme: .light) {
      MailView(model: model)
    }
    try await session.settle(maxFrames: 3, fps: 5)
    let png = try await session.snapPNG()
    #expect(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    let tree = try await session.treeJSON()
    for key in ["serena-mail-root", "Serena Mail", "Orchard House, west garden", "Compose message"]
    {
      #expect(tree.contains(key))
    }
    for id in [
      "mail-sidebar-inbox", "mail-quick-reply-send", "mail-quoted-disclosure",
      "mail-toolbar-archive", "mail-toolbar-compose", "mail-search", "mail-search-filter",
    ] {
      let layout = try await session.explainLayout(key: id)
      let rect = try #require(layout?.finalRect, "Missing \(id)")
      #expect(rect.width >= 24 && rect.height >= 24, "Small target \(id)")
    }
    let before = try await session.framebuffer()
    try await click("mail-row-msg-2", in: session)
    #expect(model.activeMessage?.id == "msg-2")
    let after = try await session.framebuffer()
    #expect(PixelDiff.compare(before, after).mismatchedPixels > 1000)
    try await session.setTheme(.dark)
    let dark = try await session.framebuffer()
    #expect(PixelDiff.compare(after, dark).mismatchedPixels > 500_000)
    #expect(try await session.press(id: "mail-toolbar-archive"))
    #expect(try await session.press(id: "mail-sidebar-archive"))
    #expect(model.activeMailbox == .archive)
    #expect(model.activeMessage?.id == "msg-2")
    #expect(try await session.press(id: "mail-toolbar-trash"))
    #expect(!model.filteredMessages.contains { $0.id == "msg-2" })
  }

  @Test func searchAndReply() async throws {
    let model = MailModel.preset(for: "inbox-dark")
    let session = try await HeadlessSession(width: 960, height: 600, scale: 0.5, theme: .dark) {
      MailView(model: model)
    }
    try await session.settle(maxFrames: 3, fps: 5)
    #expect(try await session.press(id: "mail-search-filter"))
    #expect(try await session.press(id: "mail-filter-team"))
    #expect(try await session.press(id: "mail-filter-files"))
    #expect(model.filteredMessages.map(\.id) == ["msg-1", "msg-7"])
    #expect(try await session.focus(id: "mail-search"))
    try await session.type("stair")
    #expect(model.activeMessage?.id == "msg-7")
    #expect(try await session.press(id: "mail-search-clear"))
    #expect(try await session.focus(id: "mail-quick-reply-field"))
    try await session.type("Let's try oak.")
    #expect(model.replyText(for: "msg-7").wrappedValue == "Let's try oak.")
    try await click("mail-row-msg-1", in: session)
    #expect(model.replyText(for: "msg-1").wrappedValue.isEmpty)
    #expect(try await session.press(id: "mail-attachment-garden"))
    #expect(try await session.treeJSON().contains("mail-preview-art"))
    #expect(try await session.press(id: "mail-preview-close"))
    #expect(try await session.press(id: "mail-quoted-disclosure"))
    #expect(try await session.treeJSON().contains("mail-quoted-body"))
    #expect(try await session.focus(id: "mail-quick-reply-field"))
    try await session.type("Thursday works.")
    #expect(try await session.press(id: "mail-quick-reply-send"))
    #expect(model.statusBanner == "Reply sent to Mira Bell")
    #expect(model.replyText(for: "msg-1").wrappedValue.isEmpty)
  }

  @Test func composeAndDismiss() async throws {
    let model = MailModel.preset(for: "composer-sheet")
    let session = try await HeadlessSession(width: 1280, height: 800, scale: 0.5, theme: .dark) {
      MailView(model: model)
    }
    try await session.settle(maxFrames: 3, fps: 5)
    let stale = try #require(model.composer.state)
    #expect(try await session.treeJSON().contains("mail-composer-sheet"))
    #expect(try await session.press(id: "mail-composer-cancel"))
    try await session.settle(maxFrames: 3, fps: 5)
    #expect(model.composer.state == nil)
    #expect(try await session.press(id: "mail-toolbar-reply"))
    try await session.settle(maxFrames: 3, fps: 5)
    #expect(model.draft.to == "mira.bell@example.com")
    model.sendComposerDraft(stale)
    #expect(model.composer.state != nil)
    #expect(try await session.focus(id: "mail-composer-body"))
    try await session.type("Yes")
    #expect(model.draft.body == "Yes")
    #expect(try await session.press(id: "mail-composer-send"))
    #expect(model.composer.state == nil)
    #expect(model.statusBanner == "Message sent to mira.bell@example.com")
  }

  @Test func outgoingRecipientsAndSavedDraft() async throws {
    let model = MailModel()
    let session = try await HeadlessSession(width: 960, height: 600, scale: 0.5, theme: .light) {
      MailView(model: model)
    }
    try await click("mail-sidebar-sent", in: session)
    #expect(try await session.focus(id: "mail-quick-reply-field"))
    try await session.type("OK")
    #expect(try await session.press(id: "mail-quick-reply-send"))
    #expect(model.statusBanner == "Reply sent to Kit Park")
    #expect(try await session.press(id: "mail-toolbar-reply"))
    #expect(model.draft.to == "kit.park@example.com")
    #expect(try await session.press(id: "mail-composer-cancel"))
    try await session.settle(maxFrames: 3, fps: 5)
    try await click("mail-sidebar-drafts", in: session)
    #expect(try await session.press(id: "mail-edit-draft"))
    #expect(model.draft.to == "mira.bell@example.com")
    #expect(model.draft.subject == MailFixtures.draft.subject)
    #expect(model.draft.cc == MailFixtures.draft.cc)
    #expect(model.draft.body == MailFixtures.draft.body)
  }

  @Test func replyUndoStaysInItsThread() async throws {
    let model = MailModel()
    let session = try await HeadlessSession(width: 960, height: 600, scale: 0.5) {
      MailView(model: model)
    }
    #expect(try await session.focus(id: "mail-quick-reply-field"))
    try await session.type("Private")
    try await session.key(.a, modifiers: .primaryEditing)
    try await session.key(.backspace)
    #expect(model.replyText(for: "msg-1").wrappedValue.isEmpty)
    let firstReply = model.replyText(for: "msg-1")
    try await click("mail-row-msg-2", in: session)
    #expect(model.activeMessage?.id == "msg-2")
    #expect(try await session.focus(id: "mail-quick-reply-field"))
    try await session.key(.z, modifiers: .primaryEditing)
    firstReply.wrappedValue = "Pending"
    #expect(model.replyText(for: "msg-2").wrappedValue.isEmpty)
    #expect(!((try await session.treeJSON()).contains("Private")))
    model.selectedMessageID = nil
    try await session.settle(maxFrames: 3, fps: 5)
    #expect(model.activeMessage == nil)
    #expect(try await !session.press(id: "mail-toolbar-trash"))
    #expect(model.messages.allSatisfy { $0.mailbox != .trash })
  }

  @Test func composerScenePreview() async throws {
    let catalog = AppSceneCatalog.resolve(SerenaMailApp())
    let composerWindow = try #require(catalog.windows.first { $0.id == "composer" })
    #expect(!composerWindow.autoOpenOnLaunch)
    let scene = try #require(catalog.namedScenes.first { $0.name == "composer" })
    let width = try #require(scene.width)
    let height = try #require(scene.height)
    #expect(width == 560 && height == 480 && scene.colorScheme == .light)

    let session = try await HeadlessSession(
      width: width, height: height, theme: scene.resolvedTheme()
    ) {
      scene.makeRoot()
    }
    try await session.settle(maxFrames: 3, fps: 5)
    let png = try await session.snapPNG()
    #expect(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    let tree = try await session.treeJSON()
    for expected in [
      "mail-composer-window", "New message", MailFixtures.draft.to, MailFixtures.draft.subject,
      "mail-window-send", "mail-window-body",
    ] {
      #expect(tree.contains(expected), "Missing \(expected)")
    }
    for id in ["mail-window-send", "mail-window-to", "mail-window-subject", "mail-window-body"] {
      let rect = try #require(try await session.explainLayout(key: id)?.finalRect, "Missing \(id)")
      #expect(rect.width >= 24 && rect.height >= 24, "Small target \(id)")
    }

    let before = try await session.framebuffer()
    #expect(try await session.press(id: "mail-window-send"))
    try await session.settle(maxFrames: 3, fps: 5)
    let afterSend = try await session.framebuffer()
    #expect(PixelDiff.compare(before, afterSend).mismatchedPixels > 0)
    #expect(try await session.treeJSON().contains("Sent"))

    #expect(try await session.focus(id: "mail-window-subject"))
    try await session.type("!")
    try await session.settle(maxFrames: 3, fps: 5)
    #expect(try await session.treeJSON().contains("\(MailFixtures.draft.subject)!"))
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
    struct Bounds: Decodable {
      let x, y, width, height: Float
    }
  }

  private func click(_ id: String, in session: HeadlessSession<MailView>) async throws {
    let json = try await session.treeJSON()
    let tree = try Tree.decode(json)
    let rect = try #require(tree.tree.frame(id), "Missing \(id)")
    #expect(rect.width >= 24 && rect.height >= 24)
    #expect(rect.x >= 0 && rect.x + rect.width <= session.viewport.x)
    #expect(rect.y >= 0 && rect.y + rect.height <= session.viewport.y)
    try await session.click(at: [rect.x + rect.width / 2, rect.y + rect.height / 2])
  }
}
