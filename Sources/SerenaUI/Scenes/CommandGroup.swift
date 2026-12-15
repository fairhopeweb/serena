/// A position in the system menu bar. Empty groups still provide insertion points.
public enum CommandGroupPlacement: String, Sendable, CaseIterable {
  case appInfo, appSettings, appServices, appVisibility, appTermination
  case newItem, openItem, saveItem, printItem, windowClose
  case undoRedo, pasteboard, textEditing
  case sidebar, toolbar, fullscreen
  case windowSize, windowArrangement
  case help
}

/// Adds commands at a system menu position inside a scene or view's `.commands { ... }`.
/// Insertions at the same position retain declaration order. The last replacement wins,
/// and an empty replacement removes the system group.
public struct CommandGroup: Sendable {
  public enum Position: Sendable {
    case before, after, replacing
  }

  public let placement: CommandGroupPlacement
  public let position: Position
  public let items: [CommandMenuItem]

  public init(
    before placement: CommandGroupPlacement, @CommandMenuBuilder items: () -> [CommandMenuItem]
  ) {
    self.placement = placement
    position = .before
    self.items = items()
  }

  public init(
    after placement: CommandGroupPlacement, @CommandMenuBuilder items: () -> [CommandMenuItem]
  ) {
    self.placement = placement
    position = .after
    self.items = items()
  }

  public init(
    replacing placement: CommandGroupPlacement, @CommandMenuBuilder items: () -> [CommandMenuItem]
  ) {
    self.placement = placement
    position = .replacing
    self.items = items()
  }
}
