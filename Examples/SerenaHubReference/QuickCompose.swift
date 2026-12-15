import Serena

@AppActor
final class QuickCompose {
  private var panels = PanelController.default
  let editor = ReferenceEditor()
  private var owner: WindowController?
  private let id = "quick-compose"

  func connect(owner: WindowController, panels: PanelController, shortcuts: GlobalShortcutCenter) {
    self.owner = owner
    self.panels = panels
    let chord = GlobalShortcut(key: .n, modifiers: [.primaryEditing, .shift])
    _ = shortcuts.register(id: id, shortcut: chord) { [weak self] event in
      guard case .pressed = event else { return }
      Task { @AppActor in self?.show() }
    }
  }

  func disconnect(_ shortcuts: GlobalShortcutCenter) {
    shortcuts.unregister(id: id)
    owner = nil
    panels = .default
  }

  var visible: Bool { panels.isVisible(id: id) }

  func show() {
    guard let owner else { return }
    let display = owner.pointerScreenFrame
    guard display.width > 0 else { return }
    let width = min(display.width, 560)
    let frame = LayoutRect(
      x: display.x + (display.width - width) / 2, y: display.y, width: width, height: 172)
    panels.setFrame(frame, for: id)
    panels.setAlpha(0, for: id)
    panels.show(id: id)
    panels.setAlpha(1, for: id, animated: true)
  }

  func hide() { panels.hide(id: id) }

  func scene(owner id: String, in workspace: WorkspaceState) -> some Scene {
    OverlayPanel(
      "Quick compose", id: self.id, width: 560, height: 172,
      overlaySpec: .init(
        cornerRadius: 18, behindWindowMaterial: .hudWindow, windowLevel: .overlay,
        canBecomeKey: true, hasShadow: false, constrainToScreen: false,
        collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]),
      contentSizing: .fitHeight, ownerWindowID: id, onResignKey: { [weak self] in self?.hide() },
      content: { QuickPanel(composer: self, workspace: workspace) })
  }
}

struct QuickPanel: View {
  let composer: QuickCompose
  let workspace: WorkspaceState

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Quick compose").font(ReferenceFonts.shared.font(16, weight: 600))
        Spacer()
        Button("Dismiss") { composer.hide() }.id("quick.dismiss")
      }
      .fillCrossAxis()
      ComposerView(model: composer.editor, initiallyFocused: true) { text, items in
        workspace.send(text, attachments: items)
        composer.hide()
      }
      .frame(width: .percent(1))
    }
    .padding(12)
    .fillCrossAxis()
    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
  }
}

extension Scene {
  @AppActor func workspaceCommands(_ state: WorkspaceState) -> some Scene {
    commands {
      CommandGroup(after: .newItem) {
        CommandMenuItem("Quick Compose", id: "quick-compose") {
          Task { @AppActor in state.quick.show() }
        }
      }
      CommandGroup(before: .fullscreen) {
        CommandMenuItem("Review Changes", id: "open-review") {
          Task { @AppActor in state.selected = "Review" }
        }
        CommandMenuItem("Show Activity", id: "open-activity") {
          Task { @AppActor in state.selected = "Activity" }
        }
      }
    }
  }
}
