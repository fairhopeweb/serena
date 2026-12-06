public import SerenaLayout

/// Stable C-ABI role codes matching AccessKit (`accesskit-c`) for AT-SPI, UIA, and NSAccessibility.
@frozen
public enum AccessKitRoleCode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case unknown = 0
  case window = 1
  case group = 2
  case button = 3
  case switchControl = 4
  case checkBox = 5
  case radioButton = 6
  case label = 7
  case textInput = 8
  case multilineTextInput = 9
  case link = 10
  case list = 11
  case listItem = 12
  case scrollView = 13
  case slider = 14
  case dialog = 15
  case menu = 16
  case menuItem = 17
  case tabList = 18
  case tab = 19
  case image = 20
  case heading = 21
  case toolbar = 22
  case separator = 23
  case table = 24
  case row = 25
  case cell = 26
  case genericContainer = 27

  /// Maps a Serena `SemanticRole` onto its corresponding `AccessKitRoleCode`.
  @inlinable
  public init(semanticRole: SemanticRole) {
    switch semanticRole {
    case .window: self = .window
    case .group: self = .group
    case .button: self = .button
    case .switchControl: self = .switchControl
    case .checkbox: self = .checkBox
    case .radio: self = .radioButton
    case .text: self = .label
    case .textField: self = .textInput
    case .multilineTextField: self = .multilineTextInput
    case .link: self = .link
    case .list: self = .list
    case .listItem: self = .listItem
    case .scrollView: self = .scrollView
    case .slider: self = .slider
    case .dialog: self = .dialog
    case .menu: self = .menu
    case .menuItem: self = .menuItem
    case .tabList: self = .tabList
    case .tab: self = .tab
    case .image: self = .image
    case .heading: self = .heading
    case .toolbar: self = .toolbar
    case .separator: self = .separator
    case .table: self = .table
    case .row: self = .row
    case .cell: self = .cell
    case .generic: self = .genericContainer
    }
  }

  /// Upstream `accesskit::Role` `#[repr(u8)]` C-ABI discriminant passed to `accesskit_node_new`.
  @inlinable
  public var nativeAccessKitRole: UInt8 {
    switch self {
    case .unknown: return 0
    case .window: return 133
    case .group: return 78
    case .button: return 18
    case .switchControl: return 29
    case .checkBox: return 15
    case .radioButton: return 16
    case .label: return 3
    case .textInput: return 17
    case .multilineTextInput: return 31
    case .link: return 5
    case .list: return 24
    case .listItem: return 7
    case .scrollView: return 108
    case .slider: return 113
    case .dialog: return 66
    case .menu: return 30
    case .menuItem: return 11
    case .tabList: return 121
    case .tab: return 120
    case .image: return 4
    case .heading: return 80
    case .toolbar: return 127
    case .separator: return 115
    case .table: return 25
    case .row: return 6
    case .cell: return 2
    case .genericContainer: return 14
    }
  }
}

/// Bitmask of built-in `SemanticAction` capabilities encoded in flat `AccessKitNodeRecord`s.
@frozen
public struct AccessKitActionMask: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt32

  @inlinable
  public init(rawValue: UInt32) {
    self.rawValue = rawValue
  }

  public static let press = Self(rawValue: 1 << 0)
  public static let focus = Self(rawValue: 1 << 1)
  public static let blur = Self(rawValue: 1 << 2)
  public static let setValue = Self(rawValue: 1 << 3)
  public static let increment = Self(rawValue: 1 << 4)
  public static let decrement = Self(rawValue: 1 << 5)
  public static let scrollIntoView = Self(rawValue: 1 << 6)
  public static let expand = Self(rawValue: 1 << 7)
  public static let collapse = Self(rawValue: 1 << 8)
  public static let select = Self(rawValue: 1 << 9)
  public static let showContextMenu = Self(rawValue: 1 << 10)
  public static let hasCustomActions = Self(rawValue: 1 << 11)
}

/// Compact UTF-8 string table reference (`offset == -1` represents `nil`).
@frozen
public struct AccessKitStringSlice: BitwiseCopyable, Sendable, Equatable {
  public let offset: Int32
  public let length: UInt32

  public static let absent = Self(offset: -1, length: 0)

  @inlinable
  public init(offset: Int32, length: UInt32) {
    self.offset = offset
    self.length = length
  }
}

/// Compact contiguous array range reference into flat child or custom-action tables.
@frozen
public struct AccessKitIndexRange: BitwiseCopyable, Sendable, Equatable {
  public let start: UInt32
  public let count: UInt32

  @inlinable
  public init(start: UInt32, count: UInt32) {
    self.start = start
    self.count = count
  }
}

/// Flat POD C-ABI-ready record describing one added or updated accessibility node.
@frozen
public struct AccessKitNodeRecord: BitwiseCopyable, Sendable, Equatable {
  public let id: SemanticNodeID
  public let roleCode: AccessKitRoleCode
  public let statesBits: UInt32
  public let liveRegionCode: UInt8
  public let actionMask: AccessKitActionMask
  public let bounds: LayoutRect
  public let setIndex: Int32
  public let setSize: Int32
  public let selectionStart: Int32
  public let selectionEnd: Int32
  public let key: AccessKitStringSlice
  public let label: AccessKitStringSlice
  public let value: AccessKitStringSlice
  public let description: AccessKitStringSlice
  public let children: AccessKitIndexRange
  public let customActions: AccessKitIndexRange
}

/// Resolved `accesskit-c` C-ABI symbol presence snapshot from a dynamically loaded library.
@frozen
public struct AccessKitSymbolTable: BitwiseCopyable, Sendable, Equatable {
  public let hasNodeNew: Bool
  public let hasNodeFree: Bool
  public let hasTreeNew: Bool
  public let hasTreeUpdateFree: Bool
  public let hasPlatformAdapterUpdate: Bool

  public var isComplete: Bool {
    hasNodeNew && hasNodeFree && hasTreeNew && hasTreeUpdateFree && hasPlatformAdapterUpdate
  }

  public init(
    hasNodeNew: Bool,
    hasNodeFree: Bool,
    hasTreeNew: Bool,
    hasTreeUpdateFree: Bool,
    hasPlatformAdapterUpdate: Bool
  ) {
    self.hasNodeNew = hasNodeNew
    self.hasNodeFree = hasNodeFree
    self.hasTreeNew = hasTreeNew
    self.hasTreeUpdateFree = hasTreeUpdateFree
    self.hasPlatformAdapterUpdate = hasPlatformAdapterUpdate
  }
}

/// Result of probing the host system for a dynamically loadable `accesskit-c` shared library.
public struct AccessKitProbeResult: Sendable, Equatable {
  public let isAvailable: Bool
  public let loadedPath: String?
  public let symbols: AccessKitSymbolTable?
  public let probedCandidates: [String]

  public init(
    isAvailable: Bool,
    loadedPath: String?,
    symbols: AccessKitSymbolTable?,
    probedCandidates: [String]
  ) {
    self.isAvailable = isAvailable
    self.loadedPath = loadedPath
    self.symbols = symbols
    self.probedCandidates = probedCandidates
  }
}

/// `@safe` loader and prober for bundled static or dynamically loaded `accesskit-c` libraries
/// (`libaccesskit.so` / `libaccesskit.dylib` / `accesskit.dll`) with headless fallback.
@safe
public final class AccessKitDynamicLoader: Sendable {
  public let probeResult: AccessKitProbeResult
  private let libraryBox: AccessKitLibraryBox?

  public var isAvailable: Bool { probeResult.isAvailable }

  /// Default platform shared library candidates in priority order.
  public static var defaultCandidatePaths: [String] {
    #if os(macOS)
      return [
        "libaccesskit.dylib",
        "libaccesskit_c.dylib",
        "/opt/homebrew/lib/libaccesskit.dylib",
        "/usr/local/lib/libaccesskit.dylib",
      ]
    #elseif os(Linux) || os(Android)
      return ["libaccesskit.so", "libaccesskit.so.0", "libaccesskit_c.so"]
    #elseif os(Windows)
      return ["accesskit.dll", "accesskit_c.dll"]
    #else
      return []
    #endif
  }

  /// Creates a loader using default 4-tier discovery (`SERENA_ACCESSKIT_LIB` -> bundled static
  /// `accesskit-c` -> system candidate paths -> headless fallback).
  public convenience init() {
    self.init(candidatePaths: nil)
  }

  /// Creates a loader probing ONLY explicit `candidatePaths` via `dlopen` when non-nil, or using
  /// default 4-tier discovery when `candidatePaths` is `nil`.
  public init(candidatePaths: [String]?) {
    if let candidatePaths {
      let resolved = Self.loadDynamicCandidates(candidatePaths)
      self.libraryBox = resolved.box
      self.probeResult = AccessKitProbeResult(
        isAvailable: resolved.symbols != nil,
        loadedPath: resolved.path,
        symbols: resolved.symbols,
        probedCandidates: candidatePaths
      )
    } else {
      let resolved = Self.loadDefaultCandidates()
      self.libraryBox = resolved.box
      self.probeResult = resolved.probeResult
    }
  }

  /// Probes the host using default 4-tier discovery without retaining a library handle.
  public static func probe() -> AccessKitProbeResult {
    Self.probe(candidatePaths: nil)
  }

  /// Probes the host with explicit `candidatePaths` (or default 4-tier discovery when `nil`)
  /// without retaining a library handle.
  public static func probe(candidatePaths: [String]?) -> AccessKitProbeResult {
    let loader = Self(candidatePaths: candidatePaths)
    return withExtendedLifetime(loader) { loader.probeResult }
  }

  /// Checks whether the loaded library exposes `symbolName`, keeping the handle alive throughout.
  public func hasSymbol(_ symbolName: String) -> Bool {
    withExtendedLifetime(self) {
      libraryBox?.hasSymbol(symbolName) ?? false
    }
  }

  /// Returns whether a complete native `accesskit-c` handle or bundled static archive is resident.
  public func canDeliverNativeUpdates() -> Bool {
    withExtendedLifetime(self) { libraryBox != nil && probeResult.isAvailable }
  }

  private static func loadDynamicCandidates(
    _ candidatePaths: [String]
  ) -> (box: AccessKitLibraryBox?, path: String?, symbols: AccessKitSymbolTable?) {
    for path in candidatePaths where !path.isEmpty && !path.utf8.contains(0) {
      guard let box = AccessKitLibraryLoader.openLibrary(path) else { continue }
      let table = Self.inspectDynamicSymbols(box: box)
      if table.isComplete {
        return (box, path, table)
      }
    }
    return (nil, nil, nil)
  }

  internal static func loadDefaultCandidates(
    envOverride: String? = AccessKitLibraryLoader.envOverridePath()
  ) -> (box: AccessKitLibraryBox?, probeResult: AccessKitProbeResult) {
    var probed: [String] = []

    // Tier 1: SERENA_ACCESSKIT_LIB environment override via dlopen.
    if let envPath = envOverride, !envPath.isEmpty, !envPath.utf8.contains(0) {
      probed.append(envPath)
      if let box = AccessKitLibraryLoader.openLibrary(envPath) {
        let table = Self.inspectDynamicSymbols(box: box)
        if table.isComplete {
          let result = AccessKitProbeResult(
            isAvailable: true,
            loadedPath: envPath,
            symbols: table,
            probedCandidates: probed
          )
          return (box, result)
        }
      }
    }

    // Tier 2: statically bundled accesskit-c 0.23.2 bridge when BundledAccessKit is enabled.
    if AccessKitLibraryLoader.isBundledStaticCompiledIn {
      probed.append(AccessKitLibraryBox.bundledLibrarySentinel)
      if let bundled = AccessKitLibraryLoader.loadBundledStatic(), let box = bundled.libraryBox {
        let table = AccessKitSymbolTable(
          hasNodeNew: bundled.symbols.hasNodeNew,
          hasNodeFree: box.hasSymbol("accesskit_node_free"),
          hasTreeNew: bundled.symbols.hasTreeNew,
          hasTreeUpdateFree: bundled.symbols.hasTreeUpdateFree,
          hasPlatformAdapterUpdate: bundled.symbols.hasAllPlatformAdapterSymbols
        )
        if table.isComplete {
          let result = AccessKitProbeResult(
            isAvailable: true,
            loadedPath: AccessKitLibraryBox.bundledLibrarySentinel,
            symbols: table,
            probedCandidates: probed
          )
          return (box, result)
        }
      }
    }

    // Tier 3: system candidate shared libraries via dlopen.
    let systemCandidates = Self.defaultCandidatePaths
    probed.append(contentsOf: systemCandidates)
    let system = Self.loadDynamicCandidates(systemCandidates)
    if let box = system.box, let symbols = system.symbols {
      let result = AccessKitProbeResult(
        isAvailable: true,
        loadedPath: system.path,
        symbols: symbols,
        probedCandidates: probed
      )
      return (box, result)
    }

    // Tier 4: headless fallback.
    let result = AccessKitProbeResult(
      isAvailable: false,
      loadedPath: nil,
      symbols: nil,
      probedCandidates: probed
    )
    return (nil, result)
  }

  private static var platformUpdateSymbolNames: [String] {
    #if os(macOS)
      return [
        "accesskit_macos_subclassing_adapter_update_if_active",
        "accesskit_macos_adapter_update_if_active",
      ]
    #elseif os(Linux)
      return ["accesskit_unix_adapter_update_if_active"]
    #elseif os(Windows)
      return [
        "accesskit_windows_subclassing_adapter_update_if_active",
        "accesskit_windows_adapter_update_if_active",
      ]
    #elseif os(Android)
      return ["accesskit_android_adapter_update_if_active"]
    #else
      return []
    #endif
  }

  private static func inspectDynamicSymbols(box: AccessKitLibraryBox) -> AccessKitSymbolTable {
    let hasPlatform = Self.platformUpdateSymbolNames.contains { box.hasSymbol($0) }
    let hasTreeNew =
      box.hasSymbol("accesskit_tree_info_new") || box.hasSymbol("accesskit_tree_new")
    return AccessKitSymbolTable(
      hasNodeNew: box.hasSymbol("accesskit_node_new"),
      hasNodeFree: box.hasSymbol("accesskit_node_free"),
      hasTreeNew: hasTreeNew,
      hasTreeUpdateFree: box.hasSymbol("accesskit_tree_update_free"),
      hasPlatformAdapterUpdate: hasPlatform
    )
  }
}

/// Cumulative delivery and incremental-encoding metrics tracked by `AccessKitAdapter`.
@frozen
public struct AccessKitDeliveryStats: BitwiseCopyable, Sendable, Equatable {
  public var treesSubmitted: UInt64 = 0
  public var updatesEmitted: UInt64 = 0
  public var noopSubmissions: UInt64 = 0
  public var totalNodesEncoded: UInt64 = 0
  public var totalNodesRemoved: UInt64 = 0
  public var totalWireBytesEncoded: UInt64 = 0
  public var nativeAvailable: Bool = false
  public var nativeDeliveries: UInt64 = 0
  public var headlessDeliveries: UInt64 = 0

  public init() {}
}

/// Incremental accessibility bridge maintaining the previous `SemanticTree`, emitting minimal
/// `AccessKitEncodedUpdate` deltas, and tracking delivery statistics cleanly.
public struct AccessKitAdapter: Sendable {
  public private(set) var previousTree: SemanticTree?
  public private(set) var isActive: Bool
  public private(set) var stats: AccessKitDeliveryStats
  public private(set) var lastUpdate: AccessKitEncodedUpdate?
  public let isNativeLibraryAvailable: Bool
  public let liveDriver: AccessKitLiveDriver?

  public var onAction: AccessKitActionCallback? {
    didSet {
      liveDriver?.setActionCallback(onAction)
    }
  }

  private let loader: AccessKitDynamicLoader?

  public init(
    loader: AccessKitDynamicLoader? = nil,
    liveDriver: AccessKitLiveDriver? = nil,
    active: Bool = true,
    onAction: AccessKitActionCallback? = nil
  ) {
    let available =
      (liveDriver?.isNativeDeliveryCapable ?? false)
      || (loader?.canDeliverNativeUpdates() ?? false)
    self.previousTree = nil
    self.isActive = active
    var initialStats = AccessKitDeliveryStats()
    initialStats.nativeAvailable = available
    self.stats = initialStats
    self.lastUpdate = nil
    self.loader = loader
    self.liveDriver = liveDriver
    self.onAction = onAction
    self.isNativeLibraryAvailable = available
    if let onAction {
      liveDriver?.setActionCallback(onAction)
    }
  }

  /// Routes an incoming accessibility action through `liveDriver` (when attached) or `onAction`.
  @discardableResult
  public func dispatchIncomingAction(_ action: AccessKitIncomingAction) -> Bool {
    if let liveDriver {
      return liveDriver.dispatchIncomingAction(action)
    }
    guard let onAction else { return false }
    onAction(action)
    return true
  }

  public mutating func activate() {
    isActive = true
  }

  public mutating func deactivate() {
    isActive = false
    previousTree = nil
    lastUpdate = nil
  }

  public mutating func resetBaseline() {
    previousTree = nil
    lastUpdate = nil
  }

  /// Submits a new `SemanticTree`, returning a minimal `AccessKitEncodedUpdate` on change.
  @discardableResult
  public mutating func submit(_ tree: SemanticTree) -> AccessKitEncodedUpdate? {
    stats.treesSubmitted += 1
    guard isActive else {
      stats.noopSubmissions += 1
      return nil
    }

    let isInitial = previousTree == nil
    let diff = SemanticTreeDiff.diff(from: previousTree, to: tree)
    guard !diff.isEmpty else {
      stats.noopSubmissions += 1
      return nil
    }

    let nextSeq = stats.updatesEmitted + 1
    let update = AccessKitEncodedUpdate.encode(
      diff: diff,
      sequenceNumber: nextSeq,
      isInitialTree: isInitial
    )

    previousTree = tree
    lastUpdate = update
    stats.updatesEmitted = nextSeq
    stats.totalNodesEncoded += UInt64(update.nodes.count)
    stats.totalNodesRemoved += UInt64(update.removedNodeIDs.count)
    stats.totalWireBytesEncoded += UInt64(update.wireBytes.count)
    stats.nativeAvailable =
      (liveDriver?.isNativeDeliveryCapable ?? false)
      || (loader?.canDeliverNativeUpdates() ?? false)
    if let liveDriver, liveDriver.deliverUpdate(update) {
      stats.nativeDeliveries += 1
    } else {
      stats.headlessDeliveries += 1
    }
    return update
  }
}
