internal import SerenaHostSPI
internal import SerenaUI

/// Resolves app and window declarations against the standard groups before native installation.
internal struct DesktopMenuBar {
  private struct Group {
    var before: [NativeMenuItem] = []
    var replacement: [NativeMenuItem]?
    var after: [NativeMenuItem] = []

    mutating func add(_ items: [NativeMenuItem], at position: CommandGroup.Position) {
      switch position {
      case .before: before += items
      case .replacing: replacement = items
      case .after: after += items
      }
    }
  }

  private static let reserved = Set(NativeMenuRole.allCases.map(\.id)).union([
    "serena.menu.app", "serena.menu.file", "serena.menu.edit", "serena.menu.view",
  ])
  private let name: String
  private let hasSettings: Bool
  private var groups: [CommandGroupPlacement: Group] = [:]
  private var additional: [NativeMenuItem] = []
  let handlers: [String: @Sendable () -> Void]

  init(name: String, hasSettings: Bool, menus: [CommandMenu]) {
    self.name = name.isEmpty ? "App" : name
    self.hasSettings = hasSettings
    // Discard superseded replacements before assigning IDs and retaining their handlers.
    var replaced: Set<CommandGroupPlacement> = []
    let active = Array(
      menus.reversed().filter { menu in
        guard let group = menu.group, group.position == .replacing else { return true }
        return replaced.insert(group.placement).inserted
      }.reversed())
    let lowered = CommandMenu.lowerToNativeSpec(active, reserving: Self.reserved)
    handlers = lowered.handlers
    for (declaration, item) in zip(active, lowered.spec.items) {
      if let group = declaration.group {
        groups[group.placement, default: Group()].add(item.children, at: group.position)
      } else {
        additional.append(item)
      }
    }
  }

  var spec: NativeMenuSpec {
    var standard = [app, file, edit, view, window, help]
    var extras: [NativeMenuItem] = []
    for menu in additional {
      // Existing titles extend the standard menu without duplicating File, Edit, etc.
      if let index = standard.lastIndex(where: { $0.title == menu.title }) {
        standard[index].children = join([standard[index].children, menu.children])
      } else {
        extras.append(menu)
      }
    }
    standard.insert(contentsOf: extras, at: 4)
    return NativeMenuSpec(items: standard)
  }

  private func item(
    _ role: NativeMenuRole, _ title: String, _ key: String? = nil,
    modifiers: KeyModifiers = [.meta]
  ) -> NativeMenuItem {
    NativeMenuItem(
      id: role.id, title: title, keyEquivalent: key, role: role,
      modifiers: key == nil ? [] : modifiers)
  }

  private func group(
    _ placement: CommandGroupPlacement, _ defaults: [NativeMenuItem] = []
  ) -> [NativeMenuItem] {
    guard let group = groups[placement] else { return defaults }
    return group.before + (group.replacement ?? defaults) + group.after
  }

  private func join(_ sections: [[NativeMenuItem]]) -> [NativeMenuItem] {
    var items: [NativeMenuItem] = []
    for section in sections where !section.isEmpty {
      if !items.isEmpty { items.append(.separator()) }
      for item in section {
        if item.isSeparator && items.last?.isSeparator != false { continue }
        items.append(item)
      }
      if items.last?.isSeparator == true { items.removeLast() }
    }
    return items
  }

  private var app: NativeMenuItem {
    let settings = item(.settings, "Settings…", ",")
    return .submenu(
      id: "serena.menu.app", title: name,
      children: join([
        group(.appInfo, [item(.about, "About \(name)")]),
        group(.appSettings, hasSettings ? [settings] : []),
        group(.appServices, [item(.services, "Services")]),
        group(
          .appVisibility,
          [
            item(.hide, "Hide \(name)", "h"),
            item(.hideOthers, "Hide Others", "h", modifiers: [.meta, .alt]),
            item(.showAll, "Show All"),
          ]),
        group(.appTermination, [item(.quit, "Quit \(name)", "q")]),
      ]))
  }

  private var file: NativeMenuItem {
    .submenu(
      id: "serena.menu.file", title: "File",
      children: join([
        group(.newItem), group(.openItem),
        group(.windowClose, [item(.close, "Close Window", "w")]),
        group(.saveItem), group(.printItem),
      ]))
  }

  private var edit: NativeMenuItem {
    .submenu(
      id: "serena.menu.edit", title: "Edit",
      children: join([
        group(
          .undoRedo,
          [
            item(.undo, "Undo", "z"),
            item(.redo, "Redo", "z", modifiers: [.meta, .shift]),
          ]),
        group(
          .pasteboard,
          [
            item(.cut, "Cut", "x"), item(.copy, "Copy", "c"), item(.paste, "Paste", "v"),
          ]),
        group(.textEditing, [item(.selectAll, "Select All", "a")]),
      ]))
  }

  private var view: NativeMenuItem {
    .submenu(
      id: "serena.menu.view", title: "View",
      children: join([
        group(.sidebar), group(.toolbar),
        group(
          .fullscreen,
          [
            item(.fullScreen, "Enter Full Screen", "f", modifiers: [.control, .meta])
          ]),
      ]))
  }

  private var window: NativeMenuItem {
    NativeMenuItem(
      id: NativeMenuRole.windowsMenu.id, title: "Window", role: .windowsMenu,
      children: join([
        group(.windowSize, [item(.minimize, "Minimize", "m"), item(.zoom, "Zoom")]),
        group(.windowArrangement, [item(.bringAllToFront, "Bring All to Front")]),
      ]))
  }

  private var help: NativeMenuItem {
    NativeMenuItem(
      id: NativeMenuRole.helpMenu.id, title: "Help", role: .helpMenu,
      children: join([group(.help, [item(.showHelp, "\(name) Help", "?")])]))
  }
}
