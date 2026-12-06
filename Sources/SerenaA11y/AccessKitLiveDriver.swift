import Synchronization

/// Incoming accessibility action dispatched from an OS screen reader or assistive technology.
public struct AccessKitIncomingAction: Sendable, Equatable {
  public let targetID: SemanticNodeID
  public let action: SemanticAction
  public let stringValue: String?
  public let numericValue: Double?

  public init(
    targetID: SemanticNodeID,
    action: SemanticAction,
    stringValue: String? = nil,
    numericValue: Double? = nil
  ) {
    self.targetID = targetID
    self.action = action
    self.stringValue = stringValue
    self.numericValue = numericValue.flatMap { $0.isFinite ? $0 : nil }
  }
}

/// Thread-safe callback invoked when an OS accessibility action arrives for a semantic node.
public typealias AccessKitActionCallback = @Sendable (AccessKitIncomingAction) -> Void

/// Canonical `accesskit-c` (`accesskit_action`) raw action codes for C-ABI translation.
@frozen
public enum AccessKitCActionCode: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable,
  CaseIterable
{
  case click = 0
  case focus = 1
  case blur = 2
  case collapse = 3
  case expand = 4
  case customAction = 5
  case decrement = 6
  case increment = 7
  case scrollIntoView = 15
  case setValue = 20
  case showContextMenu = 21
}

/// Detailed `accesskit-c` builder and platform-adapter symbol presence inventory.
@frozen
public struct AccessKitLiveSymbolTable: BitwiseCopyable, Sendable, Equatable {
  public let hasNodeNew: Bool
  public let hasNodeSetLabel: Bool
  public let hasNodePushChild: Bool
  public let hasNodeSetBounds: Bool
  public let hasNodeAddAction: Bool
  public let hasNodeSetValue: Bool
  public let hasNodeSetDisabled: Bool
  public let hasTreeNew: Bool
  public let hasTreeUpdateWithCapacityAndFocus: Bool
  public let hasTreeUpdatePushNode: Bool
  public let hasTreeUpdateSetTree: Bool
  public let hasTreeUpdateFree: Bool
  public let hasPlatformAdapterNew: Bool
  public let hasPlatformAdapterUpdateIfActive: Bool
  public let hasPlatformAdapterFree: Bool
  public let hasPlatformQueuedEventsRaise: Bool
  public let requiresPlatformQueuedEventsRaise: Bool

  public static let empty = Self(
    hasNodeNew: false,
    hasNodeSetLabel: false,
    hasNodePushChild: false,
    hasNodeSetBounds: false,
    hasNodeAddAction: false,
    hasNodeSetValue: false,
    hasNodeSetDisabled: false,
    hasTreeNew: false,
    hasTreeUpdateWithCapacityAndFocus: false,
    hasTreeUpdatePushNode: false,
    hasTreeUpdateSetTree: false,
    hasTreeUpdateFree: false,
    hasPlatformAdapterNew: false,
    hasPlatformAdapterUpdateIfActive: false,
    hasPlatformAdapterFree: false,
    hasPlatformQueuedEventsRaise: false,
    requiresPlatformQueuedEventsRaise: AccessKitLibraryLoader.requiresQueuedEventsRaise
  )

  /// True only when all 12 required node and tree builder C symbols are resolved.
  public var hasAllBuilderSymbols: Bool {
    hasNodeNew && hasNodeSetLabel && hasNodePushChild && hasNodeSetBounds && hasNodeAddAction
      && hasNodeSetValue && hasNodeSetDisabled && hasTreeNew
      && hasTreeUpdateWithCapacityAndFocus && hasTreeUpdatePushNode && hasTreeUpdateSetTree
      && hasTreeUpdateFree
  }

  /// True only when all platform adapter lifecycle hooks (`new`/`update_if_active`/`free` and
  /// `queued_events_raise` where required by the OS) exist.
  public var hasAllPlatformAdapterSymbols: Bool {
    hasPlatformAdapterNew && hasPlatformAdapterUpdateIfActive && hasPlatformAdapterFree
      && (!requiresPlatformQueuedEventsRaise || hasPlatformQueuedEventsRaise)
  }

  /// True only when both builder symbols and OS platform adapter hooks are complete.
  public var isComplete: Bool {
    hasAllBuilderSymbols && hasAllPlatformAdapterSymbols
  }

  public init(
    hasNodeNew: Bool,
    hasNodeSetLabel: Bool,
    hasNodePushChild: Bool,
    hasNodeSetBounds: Bool,
    hasNodeAddAction: Bool,
    hasNodeSetValue: Bool,
    hasNodeSetDisabled: Bool,
    hasTreeNew: Bool,
    hasTreeUpdateWithCapacityAndFocus: Bool,
    hasTreeUpdatePushNode: Bool,
    hasTreeUpdateSetTree: Bool,
    hasTreeUpdateFree: Bool,
    hasPlatformAdapterNew: Bool,
    hasPlatformAdapterUpdateIfActive: Bool,
    hasPlatformAdapterFree: Bool,
    hasPlatformQueuedEventsRaise: Bool = true,
    requiresPlatformQueuedEventsRaise: Bool = false
  ) {
    self.hasNodeNew = hasNodeNew
    self.hasNodeSetLabel = hasNodeSetLabel
    self.hasNodePushChild = hasNodePushChild
    self.hasNodeSetBounds = hasNodeSetBounds
    self.hasNodeAddAction = hasNodeAddAction
    self.hasNodeSetValue = hasNodeSetValue
    self.hasNodeSetDisabled = hasNodeSetDisabled
    self.hasTreeNew = hasTreeNew
    self.hasTreeUpdateWithCapacityAndFocus = hasTreeUpdateWithCapacityAndFocus
    self.hasTreeUpdatePushNode = hasTreeUpdatePushNode
    self.hasTreeUpdateSetTree = hasTreeUpdateSetTree
    self.hasTreeUpdateFree = hasTreeUpdateFree
    self.hasPlatformAdapterNew = hasPlatformAdapterNew
    self.hasPlatformAdapterUpdateIfActive = hasPlatformAdapterUpdateIfActive
    self.hasPlatformAdapterFree = hasPlatformAdapterFree
    self.hasPlatformQueuedEventsRaise = hasPlatformQueuedEventsRaise
    self.requiresPlatformQueuedEventsRaise = requiresPlatformQueuedEventsRaise
  }
}

/// `@safe` live `accesskit-c` C-ABI driver managing dynamic symbol resolution, serialized native
/// adapter attachment/updates/teardown, and incoming assistive-technology action routing.
@safe
public final class AccessKitLiveDriver: Sendable {
  internal struct NativeAdapterSlot: Sendable {
    var libraryBox: AccessKitLibraryBox?
    var nativeProcs: AccessKitNativeProcs?
    var nativeAdapter: AccessKitNativeAdapterBox?
    var nativeDeliveryCount: UInt64 = 0
    var isClosed = false
  }

  private struct CallbackState: Sendable {
    var actionCallback: AccessKitActionCallback?
    var isClosed = false
  }

  public let loadedPath: String?
  public let probedCandidates: [String]
  public let symbols: AccessKitLiveSymbolTable

  internal let nativeOpLock: Mutex<NativeAdapterSlot>
  private let callbackState: Mutex<CallbackState>

  /// Creates a driver using default 4-tier discovery (`SERENA_ACCESSKIT_LIB` -> bundled static
  /// `accesskit-c` -> system candidate paths -> headless fallback).
  public convenience init(onAction: AccessKitActionCallback? = nil) {
    self.init(candidatePaths: nil, onAction: onAction)
  }

  /// Creates a driver probing ONLY explicit `candidatePaths` via `dlopen` when non-nil, or using
  /// default 4-tier discovery when `candidatePaths` is `nil`.
  public init(candidatePaths: [String]?, onAction: AccessKitActionCallback? = nil) {
    let loaded: AccessKitLibraryLoader.LoadedLibrary
    let probed: [String]
    if let candidatePaths {
      loaded = AccessKitLibraryLoader.loadFirstComplete(candidatePaths: candidatePaths)
      probed = candidatePaths
    } else {
      let result = AccessKitLibraryLoader.loadDefault()
      loaded = result.loaded
      probed = result.probedCandidates
    }
    self.loadedPath = loaded.path
    self.probedCandidates = probed
    self.symbols = loaded.symbols
    self.nativeOpLock = Mutex(
      NativeAdapterSlot(
        libraryBox: loaded.libraryBox,
        nativeProcs: loaded.nativeProcs,
        nativeAdapter: nil
      )
    )
    self.callbackState = Mutex(CallbackState(actionCallback: onAction))
  }

  deinit {
    close()
  }

  /// True only when ALL required builder and platform adapter symbols were resolved and the driver
  /// remains open.
  public var isNativeDeliveryCapable: Bool {
    guard symbols.isComplete else { return false }
    return nativeOpLock.withLock { slot in
      !slot.isClosed && slot.libraryBox != nil && slot.nativeProcs != nil
    }
  }

  /// Whether a live platform OS accessibility adapter is currently attached to this driver.
  public var isAttachedToNativeAdapter: Bool {
    nativeOpLock.withLock { !$0.isClosed && $0.nativeAdapter != nil }
  }

  /// Number of tree updates successfully delivered through a real native OS adapter.
  public var nativeDeliveryCount: UInt64 {
    nativeOpLock.withLock { $0.nativeDeliveryCount }
  }

  /// Whether `close()` has been called on this driver.
  public var isClosed: Bool {
    callbackState.withLock { $0.isClosed }
  }

  /// Whether an incoming action callback is currently registered.
  public var hasActionCallback: Bool {
    callbackState.withLock { !$0.isClosed && $0.actionCallback != nil }
  }

  /// Registers or replaces the thread-safe callback invoked on incoming OS actions.
  public func setActionCallback(_ callback: AccessKitActionCallback?) {
    callbackState.withLock { current in
      guard !current.isClosed else { return }
      current.actionCallback = callback
    }
  }

  /// Clears any registered incoming action callback.
  public func clearActionCallback() {
    setActionCallback(nil)
  }

  /// Attaches a live platform OS accessibility adapter (`accesskit-c`) bound to `windowHandle`
  /// (native window pointer address on macOS/Windows, or `0` on Linux AT-SPI) with an optional
  /// initial tree update and C-ABI action callback routing into `dispatchIncomingAction(_:)`.
  @discardableResult
  public func attachNativeAdapter(
    windowHandle: UInt = 0,
    initialUpdate: AccessKitEncodedUpdate? = nil
  ) -> Bool {
    nativeOpLock.withLock { slot in
      guard !slot.isClosed,
        let box = slot.libraryBox,
        let procs = slot.nativeProcs
      else {
        return false
      }
      if let previous = slot.nativeAdapter {
        slot.nativeAdapter = nil
        AccessKitNativeDelivery.freeAdapter(previous, libraryBox: box, procs: procs)
      }
      guard
        let created = AccessKitNativeDelivery.createAdapter(
          driver: self,
          windowHandle: windowHandle,
          initialUpdate: initialUpdate,
          libraryBox: box,
          procs: procs
        )
      else {
        return false
      }
      slot.nativeAdapter = created
      return true
    }
  }

  /// Detaches and frees any attached native OS accessibility adapter without unloading the library.
  public func detachNativeAdapter() {
    nativeOpLock.withLock { slot in
      guard let box = slot.libraryBox,
        let procs = slot.nativeProcs,
        let adapter = slot.nativeAdapter
      else {
        return
      }
      slot.nativeAdapter = nil
      AccessKitNativeDelivery.freeAdapter(adapter, libraryBox: box, procs: procs)
    }
  }

  /// Translates a raw `accesskit-c` action code into a typed `AccessKitIncomingAction`.
  public func translateActionCode(
    _ rawCode: UInt32,
    targetID: UInt64,
    textValue: String?
  ) -> AccessKitIncomingAction? {
    translateActionCode(rawCode, targetID: targetID, textValue: textValue, numericValue: nil)
  }

  /// Translates a raw `accesskit-c` action code with optional string and numeric payloads.
  public func translateActionCode(
    _ rawCode: UInt32,
    targetID: UInt64,
    textValue: String?,
    numericValue: Double?
  ) -> AccessKitIncomingAction? {
    guard let code = AccessKitCActionCode(rawValue: rawCode) else { return nil }
    let semanticAction: SemanticAction?
    switch code {
    case .click:
      semanticAction = .press
    case .focus:
      semanticAction = .focus
    case .blur:
      semanticAction = .blur
    case .collapse:
      semanticAction = .collapse
    case .expand:
      semanticAction = .expand
    case .customAction:
      if let name = textValue, !name.isEmpty {
        semanticAction = .custom(name)
      } else {
        semanticAction = nil
      }
    case .decrement:
      semanticAction = .decrement
    case .increment:
      semanticAction = .increment
    case .scrollIntoView:
      semanticAction = .scrollIntoView
    case .setValue:
      semanticAction = .setValue
    case .showContextMenu:
      semanticAction = .showContextMenu
    }
    guard let action = semanticAction else { return nil }
    return AccessKitIncomingAction(
      targetID: SemanticNodeID(targetID),
      action: action,
      stringValue: textValue,
      numericValue: numericValue
    )
  }

  /// Invokes the currently registered `AccessKitActionCallback` completely outside all locks.
  @discardableResult
  public func dispatchIncomingAction(_ action: AccessKitIncomingAction) -> Bool {
    let callback = callbackState.withLock { current -> AccessKitActionCallback? in
      guard !current.isClosed else { return nil }
      return current.actionCallback
    }
    guard let callback else { return false }
    callback(action)
    return true
  }

  /// Translates a raw `accesskit-c` action code and dispatches it to the registered callback.
  @discardableResult
  public func dispatchRawAction(
    code rawCode: UInt32,
    targetID: UInt64,
    textValue: String? = nil,
    numericValue: Double? = nil
  ) -> Bool {
    guard
      let incoming = translateActionCode(
        rawCode,
        targetID: targetID,
        textValue: textValue,
        numericValue: numericValue
      )
    else {
      return false
    }
    return dispatchIncomingAction(incoming)
  }

  /// Serializes delivery of an encoded accessibility update through an attached native OS adapter.
  ///
  /// Returns `true` ONLY when a live native OS adapter is attached and executes the C-ABI tree
  /// update factory successfully; increments `nativeDeliveryCount` atomically under `nativeOpLock`.
  @discardableResult
  public func deliverUpdate(_ update: AccessKitEncodedUpdate) -> Bool {
    nativeOpLock.withLock { slot in
      guard !slot.isClosed,
        let box = slot.libraryBox,
        let procs = slot.nativeProcs,
        let adapter = slot.nativeAdapter
      else {
        return false
      }
      let delivered = AccessKitNativeDelivery.pushUpdate(
        update,
        libraryBox: box,
        procs: procs,
        adapter: adapter
      )
      if delivered {
        slot.nativeDeliveryCount &+= 1
      }
      return delivered
    }
  }

  /// Tears down any live native OS adapter and trampoline context strictly before `dlclose`.
  public func close() {
    callbackState.withLock { current in
      current.isClosed = true
      current.actionCallback = nil
    }
    let boxToDrop: AccessKitLibraryBox? = nativeOpLock.withLock { slot in
      guard !slot.isClosed else { return nil }
      slot.isClosed = true
      let box = slot.libraryBox
      let procs = slot.nativeProcs
      let adapter = slot.nativeAdapter
      slot.libraryBox = nil
      slot.nativeProcs = nil
      slot.nativeAdapter = nil
      if let box, let procs, let adapter {
        // Free native adapter & release C callback context while `box` is alive and serialized.
        AccessKitNativeDelivery.freeAdapter(adapter, libraryBox: box, procs: procs)
      }
      return box
    }
    // `boxToDrop` drops here, invoking `dlclose` strictly AFTER `platformAdapterFree` completes.
    _ = boxToDrop
  }
}
