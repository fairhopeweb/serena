internal import CAccessKit
internal import SerenaCore

#if canImport(CSerenaAccessKitBridge)
  internal import CSerenaAccessKitBridge
#endif

/// Keeps the selected dynamic library resident or resolves the linked AccessKit bridge.
@safe
internal enum AccessKitLibraryBox: Sendable {
  static let bundledLibrarySentinel = "<bundled:accesskit-c>"

  case bundled
  case dynamic(DynamicLibrary)

  @unsafe
  func resolveRawSymbol(_ name: String) -> UnsafeMutableRawPointer? {
    switch self {
    case .dynamic(let library):
      return unsafe library.symbolPointer(named: name)
    case .bundled:
      #if canImport(CSerenaAccessKitBridge)
        guard !name.isEmpty, !name.utf8.contains(0) else { return nil }
        return name.withCString { cName in
          guard let raw = unsafe serena_accesskit_bundled_symbol(cName) else { return nil }
          return unsafe UnsafeMutableRawPointer(mutating: raw)
        }
      #else
        return nil
      #endif
    }
  }

  func hasSymbol(_ name: String) -> Bool {
    unsafe resolveRawSymbol(name) != nil
  }
}

/// `@safe` table of resolved `accesskit-c` C-ABI function pointers.
@safe
internal struct AccessKitNativeProcs: Sendable {
  typealias NodeNewFn = @convention(c) (UInt8) -> UnsafeMutableRawPointer?
  typealias NodeSetStringFn = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void
  typealias NodePushChildFn = @convention(c) (UnsafeMutableRawPointer, UInt64) -> Void
  typealias NodeSetBoundsFn =
    @convention(c) (UnsafeMutableRawPointer, serena_accesskit_rect) -> Void
  typealias NodeAddActionFn = @convention(c) (UnsafeMutableRawPointer, UInt8) -> Void
  typealias NodeSetFlagFn = @convention(c) (UnsafeMutableRawPointer) -> Void
  typealias TreeNewFn = @convention(c) (UInt64) -> UnsafeMutableRawPointer?
  typealias TreeUpdateWithCapacityFn = @convention(c) (UInt, UInt64) -> UnsafeMutableRawPointer?
  typealias TreeUpdatePushNodeFn =
    @convention(c) (UnsafeMutableRawPointer, UInt64, UnsafeMutableRawPointer) -> Void
  typealias TreeUpdateSetTreeFn =
    @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Void
  typealias TreeUpdateFreeFn = @convention(c) (UnsafeMutableRawPointer) -> Void
  typealias ActionRequestFreeFn = @convention(c) (UnsafeMutableRawPointer) -> Void
  typealias TreeUpdateFactoryFn =
    @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
  typealias ActionHandlerFn =
    @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
  typealias DeactivationHandlerFn = @convention(c) (UnsafeMutableRawPointer?) -> Void
  #if os(Linux)
    typealias AdapterNewFn =
      @convention(c) (
        TreeUpdateFactoryFn, UnsafeMutableRawPointer?,
        ActionHandlerFn, UnsafeMutableRawPointer?,
        DeactivationHandlerFn, UnsafeMutableRawPointer?
      ) -> UnsafeMutableRawPointer?
    typealias UpdateIfActiveFn =
      @convention(c) (UnsafeMutableRawPointer, TreeUpdateFactoryFn, UnsafeMutableRawPointer?) ->
      Void
  #else
    typealias AdapterNewFn =
      @convention(c) (
        UnsafeMutableRawPointer?,
        TreeUpdateFactoryFn, UnsafeMutableRawPointer?,
        ActionHandlerFn, UnsafeMutableRawPointer?
      ) -> UnsafeMutableRawPointer?
    typealias UpdateIfActiveFn =
      @convention(c) (UnsafeMutableRawPointer, TreeUpdateFactoryFn, UnsafeMutableRawPointer?) ->
      UnsafeMutableRawPointer?
  #endif
  #if os(Linux)
    typealias FocusFn = @convention(c) (UnsafeMutableRawPointer, Bool) -> Void
  #else
    typealias FocusFn =
      @convention(c) (UnsafeMutableRawPointer, Bool) -> UnsafeMutableRawPointer?
  #endif
  typealias SetBoundsFn =
    @convention(c) (UnsafeMutableRawPointer, serena_accesskit_rect, serena_accesskit_rect) -> Void
  typealias QueuedEventsRaiseFn = @convention(c) (UnsafeMutableRawPointer) -> Void
  typealias AdapterFreeFn = @convention(c) (UnsafeMutableRawPointer) -> Void

  let nodeNew: NodeNewFn
  let nodeSetLabel: NodeSetStringFn
  let nodePushChild: NodePushChildFn
  let nodeSetBounds: NodeSetBoundsFn
  let nodeAddAction: NodeAddActionFn
  let nodeSetValue: NodeSetStringFn
  let nodeSetDisabled: NodeSetFlagFn
  let treeNew: TreeNewFn
  let treeUpdateWithCapacityAndFocus: TreeUpdateWithCapacityFn
  let treeUpdatePushNode: TreeUpdatePushNodeFn
  let treeUpdateSetTree: TreeUpdateSetTreeFn
  let treeUpdateFree: TreeUpdateFreeFn
  let actionRequestFree: ActionRequestFreeFn
  let platformAdapterNew: AdapterNewFn
  let platformAdapterUpdateIfActive: UpdateIfActiveFn
  let platformAdapterFree: AdapterFreeFn
  let focus: FocusFn?
  let setBounds: SetBoundsFn?
  let platformQueuedEventsRaise: QueuedEventsRaiseFn?
}

@safe
internal enum AccessKitLibraryLoader {
  struct LoadedLibrary: Sendable {
    let path: String?
    let symbols: AccessKitLiveSymbolTable
    let libraryBox: AccessKitLibraryBox?
    let nativeProcs: AccessKitNativeProcs?

    static func unavailable(symbols: AccessKitLiveSymbolTable) -> Self {
      Self(path: nil, symbols: symbols, libraryBox: nil, nativeProcs: nil)
    }
  }

  struct DefaultLoadResult: Sendable {
    let loaded: LoadedLibrary
    let probedCandidates: [String]
  }

  struct DiscoveryResult<Value> {
    let match: (box: AccessKitLibraryBox, path: String, value: Value)?
    let probedCandidates: [String]
  }

  /// Canonical platform shared library candidates in priority order.
  static var defaultCandidatePaths: [String] {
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

  static var isBundledStaticCompiledIn: Bool {
    AccessKitLibraryBox.bundled.hasSymbol("accesskit_node_new")
  }

  static var requiresQueuedEventsRaise: Bool {
    Self.platformAdapterSymbolNames?.raise != nil
  }

  static var focusSymbol: String? {
    #if os(macOS)
      "accesskit_macos_subclassing_adapter_update_view_focus_state"
    #elseif os(Linux)
      "accesskit_unix_adapter_update_window_focus_state"
    #else
      nil  // The Windows subclass handles focus messages directly.
    #endif
  }

  static var platformAdapterSymbolNames:
    (new: String, update: String, free: String, raise: String?)?
  {
    #if os(Linux)
      return (
        new: "accesskit_unix_adapter_new",
        update: "accesskit_unix_adapter_update_if_active",
        free: "accesskit_unix_adapter_free",
        raise: nil
      )
    #elseif os(macOS)
      return (
        new: "accesskit_macos_subclassing_adapter_for_window",
        update: "accesskit_macos_subclassing_adapter_update_if_active",
        free: "accesskit_macos_subclassing_adapter_free",
        raise: "accesskit_macos_queued_events_raise"
      )
    #elseif os(Windows)
      return (
        new: "accesskit_windows_subclassing_adapter_new",
        update: "accesskit_windows_subclassing_adapter_update_if_active",
        free: "accesskit_windows_subclassing_adapter_free",
        raise: "accesskit_windows_queued_events_raise"
      )
    #else
      return nil
    #endif
  }

  static func envOverridePath() -> String? {
    guard let value = SerenaConfiguration.environmentVariable("SERENA_ACCESSKIT_LIB"),
      !value.isEmpty,
      !value.utf8.contains(0)
    else {
      return nil
    }
    return value
  }

  static func loadBundledStatic() -> LoadedLibrary? {
    #if canImport(CSerenaAccessKitBridge)
      let box = AccessKitLibraryBox.bundled
      let (table, procs) = Self.resolveProcs(from: box)
      guard table.isComplete, let procs else { return nil }
      return LoadedLibrary(
        path: AccessKitLibraryBox.bundledLibrarySentinel,
        symbols: table,
        libraryBox: box,
        nativeProcs: procs
      )
    #else
      return nil
    #endif
  }

  /// Canonical 4-tier discovery (`SERENA_ACCESSKIT_LIB` -> bundled static -> system paths ->
  /// headless fallback) shared by `AccessKitDynamicLoader` and `AccessKitLiveDriver`.
  static func discoverDefault<Value>(
    envOverride: String? = Self.envOverridePath(),
    acceptDynamic: (AccessKitLibraryBox) -> Value?,
    acceptBundled: (LoadedLibrary) -> Value?
  ) -> DiscoveryResult<Value> {
    var probed: [String] = []

    // Tier 1: SERENA_ACCESSKIT_LIB environment override via dynamic loader.
    if let envPath = envOverride, !envPath.isEmpty, !envPath.utf8.contains(0) {
      probed.append(envPath)
      if let match = Self.discoverDynamic(candidatePaths: [envPath], accept: acceptDynamic) {
        return DiscoveryResult(match: match, probedCandidates: probed)
      }
    }

    // Tier 2: statically bundled accesskit-c 0.23.2 bridge when BundledAccessKit is enabled.
    if Self.isBundledStaticCompiledIn {
      probed.append(AccessKitLibraryBox.bundledLibrarySentinel)
      if let bundled = Self.loadBundledStatic(),
        let box = bundled.libraryBox,
        let value = acceptBundled(bundled)
      {
        return DiscoveryResult(
          match: (box, AccessKitLibraryBox.bundledLibrarySentinel, value),
          probedCandidates: probed
        )
      }
    }

    // Tier 3: system candidate shared libraries via dynamic loader.
    let systemCandidates = Self.defaultCandidatePaths
    probed.append(contentsOf: systemCandidates)
    if let match = Self.discoverDynamic(candidatePaths: systemCandidates, accept: acceptDynamic) {
      return DiscoveryResult(match: match, probedCandidates: probed)
    }

    // Tier 4: headless fallback.
    return DiscoveryResult(match: nil, probedCandidates: probed)
  }

  static func discoverDynamic<Value>(
    candidatePaths: [String],
    accept: (AccessKitLibraryBox) -> Value?
  ) -> (box: AccessKitLibraryBox, path: String, value: Value)? {
    for path in candidatePaths {
      guard let library = DynamicLibrary(path: path) else { continue }
      let box = AccessKitLibraryBox.dynamic(library)
      if let value = accept(box) {
        return (box, path, value)
      }
    }
    return nil
  }

  static func loadDefault(
    envOverride: String? = Self.envOverridePath()
  ) -> DefaultLoadResult {
    var partialTable: AccessKitLiveSymbolTable?
    let discovery = Self.discoverDefault(
      envOverride: envOverride,
      acceptDynamic: { Self.acceptCompleteProcs($0, partialTable: &partialTable) },
      acceptBundled: { bundled in bundled.nativeProcs.map { (bundled.symbols, $0) } }
    )
    if let match = discovery.match {
      let loaded = LoadedLibrary(
        path: match.path,
        symbols: match.value.0,
        libraryBox: match.box,
        nativeProcs: match.value.1
      )
      return DefaultLoadResult(loaded: loaded, probedCandidates: discovery.probedCandidates)
    }
    return DefaultLoadResult(
      loaded: .unavailable(symbols: partialTable ?? .empty),
      probedCandidates: discovery.probedCandidates
    )
  }

  static func loadFirstComplete(candidatePaths: [String]) -> LoadedLibrary {
    var partialTable: AccessKitLiveSymbolTable?
    if let match = Self.discoverDynamic(
      candidatePaths: candidatePaths,
      accept: { Self.acceptCompleteProcs($0, partialTable: &partialTable) }
    ) {
      return LoadedLibrary(
        path: match.path,
        symbols: match.value.0,
        libraryBox: match.box,
        nativeProcs: match.value.1
      )
    }
    return .unavailable(symbols: partialTable ?? .empty)
  }

  private static func acceptCompleteProcs(
    _ box: AccessKitLibraryBox,
    partialTable: inout AccessKitLiveSymbolTable?
  ) -> (AccessKitLiveSymbolTable, AccessKitNativeProcs)? {
    let (table, procs) = Self.resolveProcs(from: box)
    if table.isComplete, let procs {
      return (table, procs)
    }
    if partialTable == nil {
      partialTable = table
    }
    return nil
  }
}

extension AccessKitLibraryLoader {
  @safe
  private struct RawSymbolPointers {
    let nodeNew: UnsafeMutableRawPointer?
    let nodeSetLabel: UnsafeMutableRawPointer?
    let nodePushChild: UnsafeMutableRawPointer?
    let nodeSetBounds: UnsafeMutableRawPointer?
    let nodeAddAction: UnsafeMutableRawPointer?
    let nodeSetValue: UnsafeMutableRawPointer?
    let nodeSetDisabled: UnsafeMutableRawPointer?
    let treeNew: UnsafeMutableRawPointer?
    let updateCap: UnsafeMutableRawPointer?
    let updatePush: UnsafeMutableRawPointer?
    let updateSetTree: UnsafeMutableRawPointer?
    let updateFree: UnsafeMutableRawPointer?
    let actionRequestFree: UnsafeMutableRawPointer?
    let adapterNew: UnsafeMutableRawPointer?
    let adapterUpdate: UnsafeMutableRawPointer?
    let adapterFree: UnsafeMutableRawPointer?
    let focus: UnsafeMutableRawPointer?
    let setBounds: UnsafeMutableRawPointer?
    let queuedRaise: UnsafeMutableRawPointer?

    var table: AccessKitLiveSymbolTable {
      AccessKitLiveSymbolTable(
        hasNodeNew: unsafe nodeNew != nil,
        hasNodeSetLabel: unsafe nodeSetLabel != nil,
        hasNodePushChild: unsafe nodePushChild != nil,
        hasNodeSetBounds: unsafe nodeSetBounds != nil,
        hasNodeAddAction: unsafe nodeAddAction != nil,
        hasNodeSetValue: unsafe nodeSetValue != nil,
        hasNodeSetDisabled: unsafe nodeSetDisabled != nil,
        hasTreeNew: unsafe treeNew != nil,
        hasTreeUpdateWithCapacityAndFocus: unsafe updateCap != nil,
        hasTreeUpdatePushNode: unsafe updatePush != nil,
        hasTreeUpdateSetTree: unsafe updateSetTree != nil,
        hasTreeUpdateFree: unsafe updateFree != nil,
        hasActionRequestFree: unsafe actionRequestFree != nil,
        hasPlatformAdapterNew: unsafe adapterNew != nil,
        hasPlatformFocus: AccessKitLibraryLoader.focusSymbol == nil || (unsafe focus != nil),
        hasPlatformAdapterUpdateIfActive: unsafe adapterUpdate != nil,
        hasPlatformAdapterFree: unsafe adapterFree != nil,
        hasPlatformQueuedEventsRaise: unsafe queuedRaise != nil,
        requiresPlatformQueuedEventsRaise: AccessKitLibraryLoader.requiresQueuedEventsRaise
      )
    }
  }

  static func resolveProcs(
    from box: AccessKitLibraryBox
  ) -> (AccessKitLiveSymbolTable, AccessKitNativeProcs?) {
    let raw = Self.resolveRawPointers(from: box)
    let table = raw.table
    guard table.isComplete else { return (table, nil) }
    return (table, Self.buildProcs(from: raw))
  }

  private static func resolveRawPointers(from box: AccessKitLibraryBox) -> RawSymbolPointers {
    let names = Self.platformAdapterSymbolNames
    return unsafe RawSymbolPointers(
      nodeNew: box.resolveRawSymbol("accesskit_node_new"),
      nodeSetLabel: box.resolveRawSymbol("accesskit_node_set_label"),
      nodePushChild: box.resolveRawSymbol("accesskit_node_push_child"),
      nodeSetBounds: box.resolveRawSymbol("accesskit_node_set_bounds"),
      nodeAddAction: box.resolveRawSymbol("accesskit_node_add_action"),
      nodeSetValue: box.resolveRawSymbol("accesskit_node_set_value"),
      nodeSetDisabled: box.resolveRawSymbol("accesskit_node_set_disabled"),
      // Multi-tree support is required for the target_tree field in action requests.
      treeNew: box.hasSymbol("accesskit_tree_update_get_tree_id")
        ? box.resolveRawSymbol("accesskit_tree_info_new") : nil,
      updateCap: box.resolveRawSymbol("accesskit_tree_update_with_capacity_and_focus"),
      updatePush: box.resolveRawSymbol("accesskit_tree_update_push_node"),
      updateSetTree: box.resolveRawSymbol("accesskit_tree_update_set_tree_info"),
      updateFree: box.resolveRawSymbol("accesskit_tree_update_free"),
      actionRequestFree: box.resolveRawSymbol("accesskit_action_request_free"),
      adapterNew: names.flatMap { unsafe box.resolveRawSymbol($0.new) },
      adapterUpdate: names.flatMap { unsafe box.resolveRawSymbol($0.update) },
      adapterFree: names.flatMap { unsafe box.resolveRawSymbol($0.free) },
      focus: focusSymbol.flatMap { unsafe box.resolveRawSymbol($0) },
      setBounds: box.resolveRawSymbol("accesskit_unix_adapter_set_root_window_bounds"),
      queuedRaise: names?.raise.flatMap { unsafe box.resolveRawSymbol($0) }
    )
  }

  private static func buildProcs(from raw: RawSymbolPointers) -> AccessKitNativeProcs? {
    guard let nodeNew = unsafe raw.nodeNew,
      let nodeSetLabel = unsafe raw.nodeSetLabel,
      let nodePushChild = unsafe raw.nodePushChild,
      let nodeSetBounds = unsafe raw.nodeSetBounds,
      let nodeAddAction = unsafe raw.nodeAddAction,
      let nodeSetValue = unsafe raw.nodeSetValue,
      let nodeSetDisabled = unsafe raw.nodeSetDisabled,
      let treeNew = unsafe raw.treeNew,
      let updateCap = unsafe raw.updateCap,
      let updatePush = unsafe raw.updatePush,
      let updateSetTree = unsafe raw.updateSetTree,
      let updateFree = unsafe raw.updateFree,
      let actionRequestFree = unsafe raw.actionRequestFree,
      let adapterNew = unsafe raw.adapterNew,
      let adapterUpdate = unsafe raw.adapterUpdate,
      let adapterFree = unsafe raw.adapterFree
    else {
      return nil
    }
    let raiseFn: AccessKitNativeProcs.QueuedEventsRaiseFn? =
      if let rawRaise = unsafe raw.queuedRaise {
        unsafe unsafeBitCast(rawRaise, to: AccessKitNativeProcs.QueuedEventsRaiseFn.self)
      } else {
        nil
      }
    if Self.requiresQueuedEventsRaise && (unsafe raiseFn == nil) {
      return nil
    }
    return unsafe AccessKitNativeProcs(
      nodeNew: unsafeBitCast(nodeNew, to: AccessKitNativeProcs.NodeNewFn.self),
      nodeSetLabel: unsafeBitCast(nodeSetLabel, to: AccessKitNativeProcs.NodeSetStringFn.self),
      nodePushChild: unsafeBitCast(nodePushChild, to: AccessKitNativeProcs.NodePushChildFn.self),
      nodeSetBounds: unsafeBitCast(nodeSetBounds, to: AccessKitNativeProcs.NodeSetBoundsFn.self),
      nodeAddAction: unsafeBitCast(nodeAddAction, to: AccessKitNativeProcs.NodeAddActionFn.self),
      nodeSetValue: unsafeBitCast(nodeSetValue, to: AccessKitNativeProcs.NodeSetStringFn.self),
      nodeSetDisabled: unsafeBitCast(nodeSetDisabled, to: AccessKitNativeProcs.NodeSetFlagFn.self),
      treeNew: unsafeBitCast(treeNew, to: AccessKitNativeProcs.TreeNewFn.self),
      treeUpdateWithCapacityAndFocus: unsafeBitCast(
        updateCap,
        to: AccessKitNativeProcs.TreeUpdateWithCapacityFn.self
      ),
      treeUpdatePushNode: unsafeBitCast(
        updatePush,
        to: AccessKitNativeProcs.TreeUpdatePushNodeFn.self
      ),
      treeUpdateSetTree: unsafeBitCast(
        updateSetTree,
        to: AccessKitNativeProcs.TreeUpdateSetTreeFn.self
      ),
      treeUpdateFree: unsafeBitCast(updateFree, to: AccessKitNativeProcs.TreeUpdateFreeFn.self),
      actionRequestFree: unsafeBitCast(
        actionRequestFree,
        to: AccessKitNativeProcs.ActionRequestFreeFn.self
      ),
      platformAdapterNew: unsafeBitCast(adapterNew, to: AccessKitNativeProcs.AdapterNewFn.self),
      platformAdapterUpdateIfActive: unsafeBitCast(
        adapterUpdate,
        to: AccessKitNativeProcs.UpdateIfActiveFn.self
      ),
      platformAdapterFree: unsafeBitCast(adapterFree, to: AccessKitNativeProcs.AdapterFreeFn.self),
      focus: raw.focus.map { unsafe unsafeBitCast($0, to: AccessKitNativeProcs.FocusFn.self) },
      setBounds: raw.setBounds.map {
        unsafe unsafeBitCast($0, to: AccessKitNativeProcs.SetBoundsFn.self)
      },
      platformQueuedEventsRaise: raiseFn
    )
  }
}
