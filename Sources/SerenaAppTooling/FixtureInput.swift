private import SerenaHostSPI
internal import SerenaTesting
private import SerenaUI

/// Project parsed actions, never the caller's JSON: a script can carry arbitrary metadata even
/// inside a valid event. Preserve the ScriptReplay schema so the input remains inspectable.
internal struct FixtureInput: Encodable {
  private enum CodingKeys: String, CodingKey {
    case at, action, x, y, dx, dy, button, clickCount, phase, modifiers, width, height, theme,
      maxFrames
  }

  let event: ScriptEvent

  func encode(to encoder: any Encoder) throws {
    var fields = encoder.container(keyedBy: CodingKeys.self)
    try fields.encode(event.at, forKey: .at)
    switch event.action {
    case .click(let x, let y, let button, let count, let modifiers):
      try fields.encode("click", forKey: .action)
      try fields.encode(x, forKey: .x)
      try fields.encode(y, forKey: .y)
      try fields.encode(String(describing: button), forKey: .button)
      try fields.encode(count, forKey: .clickCount)
      try fields.encode(Self.names(modifiers), forKey: .modifiers)
    case .move(let x, let y, let phase, let modifiers):
      try fields.encode("move", forKey: .action)
      try fields.encode(x, forKey: .x)
      try fields.encode(y, forKey: .y)
      try fields.encode(String(describing: phase), forKey: .phase)
      try fields.encode(Self.names(modifiers), forKey: .modifiers)
    case .scroll(let x, let y, let dx, let dy, let phase, let modifiers):
      try fields.encode("scroll", forKey: .action)
      try fields.encode(x, forKey: .x)
      try fields.encode(y, forKey: .y)
      try fields.encode(dx, forKey: .dx)
      try fields.encode(dy, forKey: .dy)
      try fields.encode(String(describing: phase), forKey: .phase)
      try fields.encode(Self.names(modifiers), forKey: .modifiers)
    case .resize(let width, let height):
      try fields.encode("resize", forKey: .action)
      try fields.encode(width, forKey: .width)
      try fields.encode(height, forKey: .height)
    case .theme(let scheme):
      try fields.encode("theme", forKey: .action)
      try fields.encode(scheme == .dark ? "dark" : "light", forKey: .theme)
    case .settle(let frames):
      try fields.encode("settle", forKey: .action)
      try fields.encode(frames, forKey: .maxFrames)
    case .press, .focus, .type, .key:
      throw CLIArgsError.invalidArgument("Sensitive events cannot be encoded into a fixture.")
    }
  }

  private static func names(_ modifiers: KeyModifiers) -> [String] {
    var names: [String] = []
    if modifiers.contains(.shift) { names.append("shift") }
    if modifiers.contains(.control) { names.append("control") }
    if modifiers.contains(.alt) { names.append("alt") }
    if modifiers.contains(.meta) { names.append("meta") }
    if modifiers.contains(.capsLock) { names.append("capslock") }
    return names
  }
}
