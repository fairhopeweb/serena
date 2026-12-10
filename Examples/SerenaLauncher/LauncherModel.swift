import Observation
import Serena

/// Category grouping commands inside the floating launcher palette.
enum CommandCategory: String, CaseIterable, Sendable, Equatable, Hashable {
  case suggestions = "Suggestions"
  case commands = "Commands"
  case snippets = "Snippets"
  case apps = "Apps"
}

/// Secondary action listed inside the Raycast-style Actions popover.
struct LauncherAction: Identifiable, Sendable, Equatable, Hashable {
  let id: String
  let title: String
  let symbolName: String
  let shortcut: String
  let detailRoute: String?
}

/// Single searchable command row inside the launcher palette.
struct LauncherItem: Identifiable, Sendable, Equatable, Hashable {
  let id: String
  let title: String
  let subtitle: String
  let category: CommandCategory
  let symbolName: String
  let badgeStart: Color
  let badgeEnd: Color
  let accessoryTag: String
  let shortcutHint: String
  let keywords: [String]
}

/// Evaluated inline calculator banner model.
struct CalculatorAnswer: Sendable, Equatable {
  let expression: String
  let result: String
  let unitNote: String
}

/// `@Observable` state driving `LauncherView`, filtering, springy selection, and global hotkey.
@AppActor
@Observable
final class LauncherModel {
  var query: String
  var selectedItemID: String
  var isActionsOpen: Bool
  var actionNavPath: [String]
  var statusMessage: String?
  var copiedAnswer: Bool
  var shortcutRegistered: Bool
  let pinnedCalculator: CalculatorAnswer?
  let allItems: [LauncherItem]

  init(
    query: String = "",
    selectedItemID: String = "clipboard-history",
    isActionsOpen: Bool = false,
    actionNavPath: [String] = [],
    statusMessage: String? = nil,
    pinnedCalculator: CalculatorAnswer? = CalculatorAnswer(
      expression: "1280 * 0.618",
      result: "791.04",
      unitNote: "Golden Ratio · 791 px"
    )
  ) {
    self.query = query
    self.selectedItemID = selectedItemID
    self.isActionsOpen = isActionsOpen
    self.actionNavPath = actionNavPath
    self.statusMessage = statusMessage
    self.copiedAnswer = false
    self.shortcutRegistered = false
    self.pinnedCalculator = pinnedCalculator
    self.allItems = Self.defaultItems
  }

  static func preset(for scene: String) -> LauncherModel {
    switch scene {
    case "palette-light":
      return LauncherModel(
        query: "",
        selectedItemID: "swift-docs",
        isActionsOpen: false,
        pinnedCalculator: CalculatorAnswer(
          expression: "1280 * 0.618",
          result: "791.04",
          unitNote: "Golden Ratio · 791 px"
        )
      )
    case "palette-actions":
      return LauncherModel(
        query: "",
        selectedItemID: "clipboard-history",
        isActionsOpen: true,
        pinnedCalculator: CalculatorAnswer(
          expression: "1280 * 0.618",
          result: "791.04",
          unitNote: "Golden Ratio · 791 px"
        )
      )
    case "live-panel":
      return LauncherModel(
        query: "",
        selectedItemID: "clipboard-history",
        isActionsOpen: false,
        pinnedCalculator: CalculatorAnswer(
          expression: "1280 * 0.618",
          result: "791.04",
          unitNote: "Golden Ratio · 791 px"
        )
      )
    default:
      return LauncherModel(
        query: "",
        selectedItemID: "clipboard-history",
        isActionsOpen: false,
        pinnedCalculator: CalculatorAnswer(
          expression: "1280 * 0.618",
          result: "791.04",
          unitNote: "Golden Ratio · 791 px"
        )
      )
    }
  }

  var filteredItems: [LauncherItem] {
    let trimmed = query.trimmingASCIIWhitespace().lowercased()
    if trimmed.isEmpty {
      return allItems
    }
    return allItems.filter { item in
      if item.title.lowercased().contains(trimmed) { return true }
      if item.subtitle.lowercased().contains(trimmed) { return true }
      if item.accessoryTag.lowercased().contains(trimmed) { return true }
      return item.keywords.contains { $0.lowercased().contains(trimmed) }
    }
  }

  var groupedItems: [(category: CommandCategory, items: [LauncherItem])] {
    let items = filteredItems
    var groups: [(category: CommandCategory, items: [LauncherItem])] = []
    for category in CommandCategory.allCases {
      let bucket = items.filter { $0.category == category }
      if !bucket.isEmpty {
        groups.append((category, bucket))
      }
    }
    return groups
  }

  var effectiveSelectedID: String? {
    let items = filteredItems
    if items.contains(where: { $0.id == selectedItemID }) {
      return selectedItemID
    }
    return items.first?.id
  }

  var selectedItem: LauncherItem? {
    guard let id = effectiveSelectedID else { return nil }
    return filteredItems.first { $0.id == id }
  }

  var activeCalculator: CalculatorAnswer? {
    let trimmed = query.trimmingASCIIWhitespace()
    if trimmed.isEmpty {
      return pinnedCalculator
    }
    return Self.evaluateExpression(trimmed)
  }

  var actionsForSelected: [LauncherAction] {
    [
      LauncherAction(
        id: "open",
        title: "Open Command",
        symbolName: "arrow.up.right.square",
        shortcut: "↩",
        detailRoute: nil
      ),
      LauncherAction(
        id: "copy-answer",
        title: "Copy Calculated Answer",
        symbolName: "doc.on.clipboard",
        shortcut: "⌘↩",
        detailRoute: nil
      ),
      LauncherAction(
        id: "configure-hotkey",
        title: "Configure Global Hotkey…",
        symbolName: "keyboard",
        shortcut: "⌥H",
        detailRoute: "hotkey"
      ),
      LauncherAction(
        id: "extension-info",
        title: "Extension Details…",
        symbolName: "slider.horizontal.3",
        shortcut: "⌘I",
        detailRoute: "details"
      ),
      LauncherAction(
        id: "pin-command",
        title: "Pin to Suggestions",
        symbolName: "pin.fill",
        shortcut: "⇧⌘P",
        detailRoute: nil
      ),
    ]
  }

  func moveSelection(delta: Int) {
    let items = filteredItems
    guard !items.isEmpty else { return }
    let count = items.count
    let currentIndex = items.firstIndex(where: { $0.id == effectiveSelectedID }) ?? 0
    let nextIndex = ((currentIndex % count) + (delta % count) + count) % count
    withAnimation(.snappy(duration: 0.22, extraBounce: 0.08)) {
      selectedItemID = items[nextIndex].id
    }
  }

  func selectItem(_ id: String) {
    withAnimation(.snappy(duration: 0.22, extraBounce: 0.08)) {
      selectedItemID = id
    }
  }

  func runSelectedCommand() {
    guard let item = selectedItem else { return }
    isActionsOpen = false
    actionNavPath.removeAll()
    statusMessage = "Ran \(item.title)"
  }

  func copyCalculatorAnswer() {
    guard let calc = activeCalculator else { return }
    copiedAnswer = true
    statusMessage = "Copied \(calc.result)"
  }

  func toggleActions() {
    withAnimation(.snappy(duration: 0.20)) {
      isActionsOpen.toggle()
      if !isActionsOpen {
        actionNavPath.removeAll()
      }
    }
  }

  func registerGlobalHotkey(
    in center: GlobalShortcutCenter,
    togglePanel: TogglePanelAction
  ) {
    guard !shortcutRegistered else { return }
    shortcutRegistered = true
    _ = center.register(
      id: "launcher.summon",
      shortcut: GlobalShortcut(key: .space, modifiers: [.meta])
    ) { event in
      if case .pressed = event {
        togglePanel(id: "launcher")
      }
    }
  }
}

extension LauncherModel {
  fileprivate static func evaluateExpression(_ input: String) -> CalculatorAnswer? {
    let trimmed = input.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return nil }
    let ops: [(Character, (Double, Double) -> Double)] = [
      ("*", { $0 * $1 }),
      ("/", { $1 != 0 ? $0 / $1 : .nan }),
      ("+", { $0 + $1 }),
      ("-", { $0 - $1 }),
    ]
    for (op, fn) in ops {
      guard let splitIndex = binaryOperatorIndex(of: op, in: trimmed) else { continue }
      let leftStr = String(trimmed[..<splitIndex]).trimmingASCIIWhitespace()
      let rightStr = String(trimmed[trimmed.index(after: splitIndex)...]).trimmingASCIIWhitespace()
      guard !leftStr.isEmpty, !rightStr.isEmpty,
        let lhs = Double(leftStr), let rhs = Double(rightStr)
      else { continue }
      let value = fn(lhs, rhs)
      guard value.isFinite else { continue }
      let formatted = formatNumber(value)
      let note =
        abs(value) < 1e15
        ? "Instant Math · \(Int(value.rounded())) px"
        : "Instant Math · Scientific"
      return CalculatorAnswer(
        expression: "\(leftStr) \(op) \(rightStr)",
        result: formatted,
        unitNote: note
      )
    }
    return nil
  }

  private static func binaryOperatorIndex(of op: Character, in text: String) -> String.Index? {
    guard text.count >= 3 else { return nil }
    var idx = text.index(after: text.startIndex)
    var lastNonSpace: Character = text[text.startIndex]
    while idx < text.endIndex {
      let ch = text[idx]
      if ch == op {
        let isExpSign = (op == "+" || op == "-") && (lastNonSpace == "e" || lastNonSpace == "E")
        if !isExpSign {
          return idx
        }
      }
      if ch != " " && ch != "\t" {
        lastNonSpace = ch
      }
      idx = text.index(after: idx)
    }
    return nil
  }

  private static func formatNumber(_ value: Double) -> String {
    guard value.isFinite else { return "0" }
    guard abs(value) < 1e15 else {
      return String(value)
    }
    let scaled = (abs(value) * 100.0).rounded()
    let totalCents = Int64(scaled)
    if totalCents == 0 {
      return "0"
    }
    let sign = value < 0.0 ? "-" : ""
    let whole = totalCents / 100
    let frac = totalCents % 100
    if frac == 0 {
      return "\(sign)\(whole)"
    }
    let fracStr = frac < 10 ? "0\(frac)" : "\(frac)"
    return "\(sign)\(whole).\(fracStr)"
  }

  fileprivate static let defaultItems: [LauncherItem] = [
    LauncherItem(
      id: "clipboard-history",
      title: "Clipboard History",
      subtitle: "Search recent text, snippets, and color tokens",
      category: .suggestions,
      symbolName: "doc.on.clipboard",
      badgeStart: Color.srgb(red: 1.0, green: 0.38, blue: 0.34),
      badgeEnd: Color.srgb(red: 0.98, green: 0.58, blue: 0.20),
      accessoryTag: "Extension",
      shortcutHint: "⇧⌘V",
      keywords: ["clipboard", "paste", "history", "copy"]
    ),
    LauncherItem(
      id: "window-left-half",
      title: "Window Management — Left Half",
      subtitle: "Snap active window to left 50% display frame",
      category: .suggestions,
      symbolName: "rectangle.split.2x1",
      badgeStart: Color.srgb(red: 0.22, green: 0.56, blue: 1.0),
      badgeEnd: Color.srgb(red: 0.14, green: 0.80, blue: 0.96),
      accessoryTag: "Command",
      shortcutHint: "⌃⌥←",
      keywords: ["window", "tile", "split", "left"]
    ),
    LauncherItem(
      id: "swift-docs",
      title: "Search Swift 6.4 Package Docs",
      subtitle: "Query Span, InlineArray, and SerenaUI symbols",
      category: .commands,
      symbolName: "sparkles",
      badgeStart: Color.srgb(red: 0.62, green: 0.34, blue: 1.0),
      badgeEnd: Color.srgb(red: 0.96, green: 0.30, blue: 0.66),
      accessoryTag: "AI Command",
      shortcutHint: "⌘↩",
      keywords: ["swift", "docs", "ai", "search", "serena"]
    ),
    LauncherItem(
      id: "toggle-appearance",
      title: "Toggle System Appearance",
      subtitle: "Switch macOS Light and Dark Liquid Glass themes",
      category: .commands,
      symbolName: "moon.stars",
      badgeStart: Color.srgb(red: 0.28, green: 0.38, blue: 0.96),
      badgeEnd: Color.srgb(red: 0.50, green: 0.28, blue: 0.92),
      accessoryTag: "System",
      shortcutHint: "⌥T",
      keywords: ["dark", "light", "theme", "appearance"]
    ),
    LauncherItem(
      id: "color-picker",
      title: "Color Picker & Eyedropper",
      subtitle: "Sample sRGB / Display-P3 pixels to clipboard",
      category: .commands,
      symbolName: "eyedropper",
      badgeStart: Color.srgb(red: 0.10, green: 0.78, blue: 0.62),
      badgeEnd: Color.srgb(red: 0.16, green: 0.58, blue: 0.94),
      accessoryTag: "Utility",
      shortcutHint: "⌥C",
      keywords: ["color", "eyedropper", "hex", "rgb", "picker"]
    ),
    LauncherItem(
      id: "swift-actor-snippet",
      title: "Swift 6.4 Actor & StateMachine Snippet",
      subtitle: "Insert Attempt-fenced StateMachine template",
      category: .snippets,
      symbolName: "curlybraces",
      badgeStart: Color.srgb(red: 0.96, green: 0.64, blue: 0.16),
      badgeEnd: Color.srgb(red: 0.94, green: 0.36, blue: 0.30),
      accessoryTag: "Snippet",
      shortcutHint: "⌥S",
      keywords: ["snippet", "swift", "actor", "code"]
    ),
    LauncherItem(
      id: "terminal-app",
      title: "Terminal — Serena Workspace",
      subtitle: "Open zsh session in ~/Code/serena",
      category: .apps,
      symbolName: "terminal",
      badgeStart: Color.srgb(red: 0.24, green: 0.28, blue: 0.36),
      badgeEnd: Color.srgb(red: 0.12, green: 0.14, blue: 0.20),
      accessoryTag: "Application",
      shortcutHint: "⌘T",
      keywords: ["terminal", "shell", "zsh", "cli"]
    ),
    LauncherItem(
      id: "system-settings-app",
      title: "System Settings",
      subtitle: "Displays, ProMotion 120 Hz, & Global Hotkeys",
      category: .apps,
      symbolName: "gearshape.fill",
      badgeStart: Color.srgb(red: 0.44, green: 0.48, blue: 0.56),
      badgeEnd: Color.srgb(red: 0.28, green: 0.32, blue: 0.40),
      accessoryTag: "Application",
      shortcutHint: "⌘,",
      keywords: ["settings", "preferences", "system"]
    ),
  ]
}
