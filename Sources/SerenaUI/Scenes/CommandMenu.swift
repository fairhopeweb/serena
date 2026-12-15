public import SerenaHostSPI

// MARK: - Declarative Command Menu Bar Types

/// Single declarative command entry inside a `CommandMenu`.
public struct CommandMenuItem: Sendable {
  public let id: String
  public let explicitID: String?
  public let title: String
  public let keyEquivalent: String?
  internal var shortcutCode: KeyCode?
  public let modifiers: KeyModifiers
  public let isSeparator: Bool
  public let isEnabled: Bool
  public let isChecked: Bool
  public let children: [CommandMenuItem]
  public let action: (@Sendable () -> Void)?

  public init(
    _ title: String,
    id: String? = nil,
    shortcut: String? = nil,
    modifiers: KeyModifiers = [.meta],
    isEnabled: Bool = true,
    isChecked: Bool = false,
    action: @escaping @Sendable () -> Void
  ) {
    let trimmedExplicit = (id?.isEmpty == false) ? id : nil
    self.explicitID = trimmedExplicit
    self.id = trimmedExplicit ?? title
    self.title = title
    self.keyEquivalent = shortcut
    self.modifiers = shortcut == nil ? [] : modifiers
    self.isSeparator = false
    self.isEnabled = isEnabled
    self.isChecked = isChecked
    self.children = []
    self.action = action
  }

  private init(
    id: String,
    explicitID: String?,
    title: String,
    isSeparator: Bool,
    isEnabled: Bool,
    children: [CommandMenuItem]
  ) {
    self.id = id
    self.explicitID = explicitID
    self.title = title
    self.keyEquivalent = nil
    self.modifiers = []
    self.isSeparator = isSeparator
    self.isEnabled = isEnabled
    self.isChecked = false
    self.children = children
    self.action = nil
  }

  public static func separator(id: String = "") -> Self {
    Self(id: id, explicitID: nil, title: "", isSeparator: true, isEnabled: false, children: [])
  }

  public static func submenu(
    _ title: String,
    id: String? = nil,
    isEnabled: Bool = true,
    children: [CommandMenuItem]
  ) -> Self {
    let trimmedExplicit = (id?.isEmpty == false) ? id : nil
    return Self(
      id: trimmedExplicit ?? title,
      explicitID: trimmedExplicit,
      title: title,
      isSeparator: false,
      isEnabled: isEnabled,
      children: children
    )
  }

  public static func submenu(
    _ title: String,
    id: String? = nil,
    isEnabled: Bool = true,
    @CommandMenuBuilder children: () -> [CommandMenuItem]
  ) -> Self {
    submenu(title, id: id, isEnabled: isEnabled, children: children())
  }

  internal func lowerToNative(
    pathPrefix: String,
    usedIDs: inout Set<String>,
    handlers: inout [String: @Sendable () -> Void]
  ) -> NativeMenuItem {
    if isSeparator {
      return .separator(id: id)
    }
    let baseID = explicitID ?? "\(pathPrefix).\(title)"
    let effectiveID = Self.allocateUniqueID(baseID, used: &usedIDs)
    if let action, children.isEmpty {
      handlers[effectiveID] = action
    }
    let loweredChildren = children.map {
      $0.lowerToNative(pathPrefix: effectiveID, usedIDs: &usedIDs, handlers: &handlers)
    }
    return NativeMenuItem(
      id: effectiveID,
      title: title,
      keyEquivalent: keyEquivalent,
      shortcutCode: shortcutCode,
      modifiers: modifiers,
      isSeparator: false,
      isEnabled: isEnabled,
      isChecked: isChecked,
      children: loweredChildren
    )
  }

  internal static func allocateUniqueID(_ base: String, used: inout Set<String>) -> String {
    if used.insert(base).inserted { return base }
    var suffix = 2
    while true {
      let candidate = "\(base)#\(suffix)"
      if used.insert(candidate).inserted { return candidate }
      suffix += 1
    }
  }
}

/// Result builder composing `[CommandMenuItem]` entries inside a `CommandMenu`.
@resultBuilder
public enum CommandMenuBuilder {
  public static func buildBlock(_ components: [CommandMenuItem]...) -> [CommandMenuItem] {
    components.flatMap { $0 }
  }

  public static func buildExpression(_ item: CommandMenuItem) -> [CommandMenuItem] {
    [item]
  }

  public static func buildExpression(_ items: [CommandMenuItem]) -> [CommandMenuItem] {
    items
  }

  public static func buildOptional(_ component: [CommandMenuItem]?) -> [CommandMenuItem] {
    component ?? []
  }

  public static func buildEither(first component: [CommandMenuItem]) -> [CommandMenuItem] {
    component
  }

  public static func buildEither(second component: [CommandMenuItem]) -> [CommandMenuItem] {
    component
  }

  public static func buildArray(_ components: [[CommandMenuItem]]) -> [CommandMenuItem] {
    components.flatMap { $0 }
  }
}

/// Top-level native application menu bar section declared via `.commands(_:)`.
public struct CommandMenu: Sendable {
  public let id: String
  public let title: String
  public let items: [CommandMenuItem]
  /// Non-nil for a group targeting an existing system menu.
  public let group: CommandGroup?

  internal init(group: CommandGroup) {
    self.id = "group.\(group.placement.rawValue)"
    self.title = ""
    self.items = group.items
    self.group = group
  }

  public init(_ title: String, id: String? = nil, items: [CommandMenuItem]) {
    self.id = (id?.isEmpty == false) ? (id ?? title) : title
    self.title = title
    self.items = items
    self.group = nil
  }

  public init(
    _ title: String,
    id: String? = nil,
    @CommandMenuBuilder items: () -> [CommandMenuItem]
  ) {
    self.init(title, id: id, items: items())
  }

  /// Lowers a list of `CommandMenu` definitions into a `NativeMenuSpec` and action table.
  package static func lowerToNativeSpec(
    _ menus: [CommandMenu], reserving reservedIDs: Set<String> = []
  ) -> (spec: NativeMenuSpec, handlers: [String: @Sendable () -> Void]) {
    var handlers: [String: @Sendable () -> Void] = [:]
    var usedIDs = reservedIDs
    let topItems = menus.map { menu -> NativeMenuItem in
      let topID = CommandMenuItem.allocateUniqueID(menu.id, used: &usedIDs)
      let children = menu.items.map {
        $0.lowerToNative(pathPrefix: topID, usedIDs: &usedIDs, handlers: &handlers)
      }
      return NativeMenuItem.submenu(id: topID, title: menu.title, children: children)
    }
    return (NativeMenuSpec(items: topItems), handlers)
  }
}

/// Result builder composing top-level `[CommandMenu]` sections for `.commands { ... }`.
@resultBuilder
public enum CommandMenusBuilder {
  public static func buildBlock(_ components: [CommandMenu]...) -> [CommandMenu] {
    components.flatMap { $0 }
  }

  public static func buildExpression(_ group: CommandGroup) -> [CommandMenu] {
    [CommandMenu(group: group)]
  }

  public static func buildExpression(_ menu: CommandMenu) -> [CommandMenu] {
    [menu]
  }

  public static func buildExpression(_ menus: [CommandMenu]) -> [CommandMenu] {
    menus
  }

  public static func buildOptional(_ component: [CommandMenu]?) -> [CommandMenu] {
    component ?? []
  }

  public static func buildEither(first component: [CommandMenu]) -> [CommandMenu] {
    component
  }

  public static func buildEither(second component: [CommandMenu]) -> [CommandMenu] {
    component
  }

  public static func buildArray(_ components: [[CommandMenu]]) -> [CommandMenu] {
    components.flatMap { $0 }
  }
}
