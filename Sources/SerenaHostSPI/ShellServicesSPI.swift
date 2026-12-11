public import SerenaCore

// MARK: - Native File Dialogs SPI

/// Allowed file type group displayed in native Open/Save dialogs.
public struct FileDialogFilter: Sendable, Equatable, Hashable {
  public let name: String
  public let extensions: [String]

  public init(name: String, extensions: [String]) {
    let cleaned = name.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
    self.name = String(String.UnicodeScalarView(cleaned)).trimmingASCIIWhitespace()
    self.extensions = Self.sanitizeExtensions(extensions)
  }

  /// Normalizes filename extensions by stripping leading dots, trimming whitespace, and dropping
  /// empty, wildcard, or control-character entries.
  public static func sanitizeExtensions(_ raw: [String]) -> [String] {
    var result: [String] = []
    result.reserveCapacity(raw.count)
    var seen: Set<String> = []
    for entry in raw {
      var trimmed = entry.trimmingASCIIWhitespace()
      while trimmed.hasPrefix(".") {
        trimmed.removeFirst()
      }
      guard !trimmed.isEmpty,
        !trimmed.contains("/"),
        !trimmed.contains("\\"),
        !trimmed.contains("*"),
        trimmed.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F })
      else {
        continue
      }
      let lowered = trimmed.lowercasedASCII()
      if seen.insert(lowered).inserted {
        result.append(lowered)
      }
    }
    return result
  }
}

/// Cross-platform specification for a native file or folder Open dialog.
public struct OpenDialogSpec: Sendable, Equatable, Hashable {
  public var title: String?
  public var message: String?
  public var prompt: String?
  public var defaultDirectory: String?
  public var filters: [FileDialogFilter]
  public var canChooseFiles: Bool
  public var canChooseDirectories: Bool
  public var allowsMultipleSelection: Bool

  public init(
    title: String? = nil,
    message: String? = nil,
    prompt: String? = nil,
    defaultDirectory: String? = nil,
    filters: [FileDialogFilter] = [],
    canChooseFiles: Bool = true,
    canChooseDirectories: Bool = false,
    allowsMultipleSelection: Bool = false
  ) {
    self.title = title
    self.message = message
    self.prompt = prompt
    self.defaultDirectory = defaultDirectory
    self.filters = filters
    self.canChooseFiles = canChooseFiles || !canChooseDirectories
    self.canChooseDirectories = canChooseDirectories
    self.allowsMultipleSelection = allowsMultipleSelection
  }

  /// Flat deduplicated list of allowed filename extensions across all `filters`.
  public var allAllowedExtensions: [String] {
    FileDialogFilter.sanitizeExtensions(filters.flatMap(\.extensions))
  }

  /// Convenience spec for selecting one or more files.
  public static func files(
    title: String? = nil,
    allowedExtensions: [String] = [],
    allowsMultipleSelection: Bool = false,
    defaultDirectory: String? = nil
  ) -> Self {
    let clean = FileDialogFilter.sanitizeExtensions(allowedExtensions)
    let filters = clean.isEmpty ? [] : [FileDialogFilter(name: "Allowed Files", extensions: clean)]
    return Self(
      title: title,
      defaultDirectory: defaultDirectory,
      filters: filters,
      canChooseFiles: true,
      canChooseDirectories: false,
      allowsMultipleSelection: allowsMultipleSelection
    )
  }

  /// Convenience spec for selecting a directory.
  public static func folder(
    title: String? = nil,
    defaultDirectory: String? = nil,
    allowsMultipleSelection: Bool = false
  ) -> Self {
    Self(
      title: title,
      defaultDirectory: defaultDirectory,
      canChooseFiles: false,
      canChooseDirectories: true,
      allowsMultipleSelection: allowsMultipleSelection
    )
  }
}

/// Cross-platform specification for a native file Save dialog.
public struct SaveDialogSpec: Sendable, Equatable, Hashable {
  public var title: String?
  public var message: String?
  public var prompt: String?
  public var defaultDirectory: String?
  public var defaultFilename: String?
  public var filters: [FileDialogFilter]

  public init(
    title: String? = nil,
    message: String? = nil,
    prompt: String? = nil,
    defaultDirectory: String? = nil,
    defaultFilename: String? = nil,
    filters: [FileDialogFilter] = []
  ) {
    self.title = title
    self.message = message
    self.prompt = prompt
    self.defaultDirectory = defaultDirectory
    self.defaultFilename = defaultFilename
    self.filters = filters
  }

  /// Flat deduplicated list of allowed filename extensions across all `filters`.
  public var allAllowedExtensions: [String] {
    FileDialogFilter.sanitizeExtensions(filters.flatMap(\.extensions))
  }
}

/// Result returned by a native Open or Save file dialog.
public enum FileDialogResult: Sendable, Equatable, Hashable {
  case selected([String])
  case cancelled
  case unavailable(String)

  public var paths: [String] {
    if case .selected(let items) = self { return items }
    return []
  }

  public var firstPath: String? {
    paths.first
  }

  public var isCancelled: Bool {
    self == .cancelled
  }
}

/// Platform-agnostic native file dialog driver interface.
public protocol FileDialogDriver: Sendable {
  func showOpenPanel(_ spec: OpenDialogSpec) async -> FileDialogResult
  func showSavePanel(_ spec: SaveDialogSpec) async -> FileDialogResult
}

// MARK: - Native Menu SPI

/// Single entry inside a native application menu bar or OS context menu hierarchy.
public struct NativeMenuItem: Sendable, Equatable, Hashable {
  public var id: String
  public var title: String
  public var keyEquivalent: String?
  public var modifiers: KeyModifiers
  public var isSeparator: Bool
  public var isEnabled: Bool
  public var isChecked: Bool
  public var children: [NativeMenuItem]

  public init(
    id: String,
    title: String,
    keyEquivalent: String? = nil,
    modifiers: KeyModifiers = [],
    isSeparator: Bool = false,
    isEnabled: Bool = true,
    isChecked: Bool = false,
    children: [NativeMenuItem] = []
  ) {
    self.id = id
    self.title = title
    self.keyEquivalent = keyEquivalent
    self.modifiers = modifiers
    self.isSeparator = isSeparator
    self.isEnabled = isEnabled
    self.isChecked = isChecked
    self.children = children
  }

  public static func separator(id: String = "") -> Self {
    Self(id: id, title: "", isSeparator: true, isEnabled: false, isChecked: false)
  }

  public static func submenu(
    id: String,
    title: String,
    isEnabled: Bool = true,
    children: [NativeMenuItem]
  ) -> Self {
    Self(id: id, title: title, isEnabled: isEnabled, children: children)
  }
}

/// Complete hierarchical menu specification installed on the OS menu bar or shown as a popup.
public struct NativeMenuSpec: Sendable, Equatable, Hashable {
  public var items: [NativeMenuItem]

  public init(items: [NativeMenuItem] = []) {
    self.items = items
  }
}

/// Semantic event delivered when the user invokes a native menu bar or context menu item.
public enum NativeMenuEvent: Sendable, Equatable, Hashable {
  case itemSelected(id: String)
}

/// Platform-agnostic native menu bar and OS context menu driver interface.
public protocol NativeMenuDriver: Sendable {
  @discardableResult
  func installMainMenu(_ spec: NativeMenuSpec, wake: (@Sendable () -> Void)?) -> Bool

  @discardableResult
  func showContextMenu(
    _ spec: NativeMenuSpec,
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> Bool

  func drainEvents() -> [NativeMenuEvent]
  func shutdown()
}

/// Flattened menu-node metadata for hierarchical menu traversal.
package struct FlattenedNativeMenuNode: Sendable, Equatable {
  package let id: String
  package let title: String
  package let keyEquivalent: String?
  package let modifierMask: UInt32
  package let isSeparator: Bool
  package let isEnabled: Bool
  package let isChecked: Bool
  package let parentIndex: Int32
}

/// Pure-Swift hierarchical menu flattener enforcing depth bounds (`<= 16`).
package enum NativeMenuFlattener {
  package static let maxDepth: Int = 16

  package static func modifierMask(for modifiers: KeyModifiers) -> UInt32 {
    var mask: UInt32 = 0
    if modifiers.contains(.shift) { mask |= 1 << 0 }
    if modifiers.contains(.control) { mask |= 1 << 1 }
    if modifiers.contains(.alt) { mask |= 1 << 2 }
    if modifiers.contains(.meta) { mask |= 1 << 3 }
    return mask
  }

  package static func flatten(_ spec: NativeMenuSpec) -> [FlattenedNativeMenuNode] {
    var nodes: [FlattenedNativeMenuNode] = []
    appendItems(spec.items, parentIndex: -1, depth: 0, into: &nodes)
    return nodes
  }

  private static func appendItems(
    _ items: [NativeMenuItem],
    parentIndex: Int32,
    depth: Int,
    into nodes: inout [FlattenedNativeMenuNode]
  ) {
    guard depth <= maxDepth else { return }
    for item in items {
      let currentIndex = Int32(nodes.count)
      nodes.append(
        FlattenedNativeMenuNode(
          id: item.id,
          title: item.title,
          keyEquivalent: item.keyEquivalent,
          modifierMask: modifierMask(for: item.modifiers),
          isSeparator: item.isSeparator,
          isEnabled: item.isEnabled,
          isChecked: item.isChecked,
          parentIndex: parentIndex
        )
      )
      if !item.isSeparator && !item.children.isEmpty {
        appendItems(item.children, parentIndex: currentIndex, depth: depth + 1, into: &nodes)
      }
    }
  }
}

// MARK: - System Tray SPI

/// Single menu entry inside a cross-platform `SystemTrayItemSpec`.
public struct SystemTrayMenuItem: Sendable, Equatable, Hashable {
  public var id: String
  public var title: String
  public var isSeparator: Bool
  public var isEnabled: Bool
  public var isChecked: Bool

  public init(
    id: String,
    title: String,
    isSeparator: Bool = false,
    isEnabled: Bool = true,
    isChecked: Bool = false
  ) {
    self.id = id
    self.title = title
    self.isSeparator = isSeparator
    self.isEnabled = isEnabled
    self.isChecked = isChecked
  }

  public static func separator(id: String = "") -> Self {
    Self(id: id, title: "", isSeparator: true, isEnabled: false, isChecked: false)
  }
}

/// Cross-platform status-bar / system-tray icon & menu specification.
public struct SystemTrayItemSpec: Sendable, Equatable, Hashable {
  public var id: String
  public var title: String
  public var symbolName: String?
  public var iconRGBA: [UInt8]?
  public var iconWidth: Int
  public var iconHeight: Int
  public var tooltip: String?
  public var menuItems: [SystemTrayMenuItem]

  public init(
    id: String,
    title: String = "",
    symbolName: String? = nil,
    iconRGBA: [UInt8]? = nil,
    iconWidth: Int = 0,
    iconHeight: Int = 0,
    tooltip: String? = nil,
    menuItems: [SystemTrayMenuItem] = []
  ) {
    self.id = id
    self.title = title
    self.symbolName = symbolName
    if let rgba = iconRGBA, iconWidth > 0, iconHeight > 0,
      rgba.count == iconWidth * iconHeight * 4
    {
      self.iconRGBA = rgba
      self.iconWidth = iconWidth
      self.iconHeight = iconHeight
    } else {
      self.iconRGBA = nil
      self.iconWidth = 0
      self.iconHeight = 0
    }
    self.tooltip = tooltip
    self.menuItems = menuItems
  }
}

/// Semantic event delivered when the user clicks a tray icon or selects a menu item.
public enum SystemTrayEvent: Sendable, Equatable, Hashable {
  case clicked(itemID: String)
  case menuItemSelected(itemID: String, menuItemID: String)
}

/// Platform-agnostic system tray driver interface.
public protocol SystemTrayDriver: Sendable {
  func install(spec: SystemTrayItemSpec, wake: (@Sendable () -> Void)?) -> Bool
  func update(spec: SystemTrayItemSpec)
  func drainEvents() -> [SystemTrayEvent]
  func remove(id: String)
  func shutdown()
}
