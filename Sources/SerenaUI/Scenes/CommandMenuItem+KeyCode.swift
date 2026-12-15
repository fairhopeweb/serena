public import SerenaHostSPI

extension CommandMenuItem {
  /// Binds a native shortcut by key, preserving the numeric keypad's identity.
  public init(
    _ title: String,
    id: String? = nil,
    shortcut: KeyCode,
    modifiers: KeyModifiers = [.meta],
    isEnabled: Bool = true,
    isChecked: Bool = false,
    action: @escaping @Sendable () -> Void
  ) {
    self.init(
      title, id: id, shortcut: shortcut.menuCharacter, modifiers: modifiers, isEnabled: isEnabled,
      isChecked: isChecked, action: action
    )
    shortcutCode = shortcut
  }
}
