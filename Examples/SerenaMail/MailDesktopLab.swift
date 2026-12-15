import Serena

private enum LabDialog: StateMachine {
  enum Event: Sendable {
    case present
    case finish(Attempt, String)
  }

  static func step(
    state: inout Attempt?, sequence: inout AttemptSequence, event: Event
  ) -> Effects<String> {
    switch event {
    case .present where state == nil:
      state = sequence.next()
    case .finish(let attempt, let status) where state == attempt:
      state = nil
      return .one(status)
    default: break
    }
    return .none
  }
}

@AppActor
struct MailDesktopLab: View {
  @State private var probe = ""
  @FocusState private var focused: Bool
  @State private var commandCount = 0
  @State private var fallbackCount = 0
  @State private var dialog = StateMachineRunner<LabDialog>(initialState: nil)
  @State private var dialogStatus = "Not opened"
  @State private var dropCount = 0
  @State private var fileCount = 0

  var chooseFile: @AppActor () async -> FileDialogResult = {
    @Environment(\.fileDialogs) var dialogs
    return await dialogs.openFiles(title: "Choose a synthetic file")
  }

  var menu: CommandMenu {
    CommandMenu("Lab") {
      CommandMenuItem("Record command", id: "lab-record") {
        Task { @AppActor in commandCount += 1 }
      }
    }
  }

  var body: some View {
    let attempt = dialog.state
    VStack(alignment: .leading, spacing: 16) {
      Text("Desktop lab").font(.system(size: 24, weight: .semiBold))
      Text("Native commands: \(commandCount)").id("lab-command-count")
      HStack(spacing: 12) {
        Menu("In-window menu") {
          Button("Record command") { fallbackCount += 1 }
            .frame(minHeight: 28)
            .id("lab-record-local").accessibilityLabel("Record command")
        }
        .id("lab-menu").accessibilityLabel("In-window menu")
        Text("In-window commands: \(fallbackCount)").id("lab-fallback-count")
      }
      TextField("Type synthetic text here", text: $probe)
        .frame(minHeight: 36).fillCrossAxis()
        .id("lab-probe").accessibilityLabel("Focus probe")
        .focused($focused)
      Text("Probe focus: \(focused ? "yes" : "no")").id("lab-focus")
      HStack(spacing: 12) {
        Button("Choose file") { dialog.send(.present) }
          .disabled(attempt != nil)
          .id("lab-choose").accessibilityLabel("Choose file")
        Text("Dialog: \(attempt == nil ? dialogStatus : "Open")").id("lab-dialog")
      }
      Divider()
      Text("Drop a synthetic file anywhere in this window.")
      Text("Drops: \(dropCount) · Files: \(fileCount)").id("lab-receipts")
    }
    .padding(28)
    .frame(width: .percent(1), height: .percent(1))
    .id("desktop-lab").accessibilityLabel("Desktop lab")
    .onFileDrop { drop in
      dropCount += 1
      fileCount += drop.paths.count
    }
    .task(id: attempt) {
      guard let attempt else { return }
      let selection = await chooseFile()
      guard !Task.isCancelled else { return }
      let status =
        switch selection {
        case .selected(let paths): paths.count == 1 ? "Accepted" : "Unexpected selection"
        case .cancelled: "Cancelled"
        case .unavailable: "Unavailable"
        }
      dialog.send(.finish(attempt, status)) {
        dialogStatus = $0
        focused = true
      }
    }
  }
}
