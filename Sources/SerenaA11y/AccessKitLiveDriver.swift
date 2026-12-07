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
package enum AccessKitCActionCode: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable,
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
package struct AccessKitLiveSymbolTable: BitwiseCopyable, Sendable, Equatable {
  package let hasNodeNew: Bool
  package let hasNodeSetLabel: Bool
  package let hasNodePushChild: Bool
  package let hasNodeSetBounds: Bool
  package let hasNodeAddAction: Bool
  package let hasNodeSetValue: Bool
  package let hasNodeSetDisabled: Bool
  package let hasTreeNew: Bool
  package let hasTreeUpdateWithCapacityAndFocus: Bool
  package let hasTreeUpdatePushNode: Bool
  package let hasTreeUpdateSetTree: Bool
  package let hasTreeUpdateFree: Bool
  package let hasActionRequestFree: Bool
  package let hasPlatformAdapterNew: Bool
  package let hasPlatformAdapterUpdateIfActive: Bool
  package let hasPlatformAdapterFree: Bool
  package let hasPlatformQueuedEventsRaise: Bool
  package let requiresPlatformQueuedEventsRaise: Bool

  package static let empty = Self(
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
    hasActionRequestFree: false,
    hasPlatformAdapterNew: false,
    hasPlatformAdapterUpdateIfActive: false,
    hasPlatformAdapterFree: false,
    hasPlatformQueuedEventsRaise: false,
    requiresPlatformQueuedEventsRaise: AccessKitLibraryLoader.requiresQueuedEventsRaise
  )

  /// True only when all 12 required node and tree builder C symbols are resolved.
  package var hasAllBuilderSymbols: Bool {
    hasNodeNew && hasNodeSetLabel && hasNodePushChild && hasNodeSetBounds && hasNodeAddAction
      && hasNodeSetValue && hasNodeSetDisabled && hasTreeNew
      && hasTreeUpdateWithCapacityAndFocus && hasTreeUpdatePushNode && hasTreeUpdateSetTree
      && hasTreeUpdateFree
  }

  /// True only when all platform adapter lifecycle hooks (`new`/`update_if_active`/`free` and
  /// `queued_events_raise` where required by the OS) exist.
  package var hasAllPlatformAdapterSymbols: Bool {
    hasPlatformAdapterNew && hasPlatformAdapterUpdateIfActive && hasPlatformAdapterFree
      && (!requiresPlatformQueuedEventsRaise || hasPlatformQueuedEventsRaise)
  }

  /// True only when builder symbols, `accesskit_action_request_free`, and OS platform adapter hooks
  /// are all resolved.
  package var isComplete: Bool {
    hasAllBuilderSymbols && hasActionRequestFree && hasAllPlatformAdapterSymbols
  }

  package init(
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
    hasActionRequestFree: Bool,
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
    self.hasActionRequestFree = hasActionRequestFree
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
  private struct CallbackState: Sendable {
    var actionCallback: AccessKitActionCallback?
    var isClosed = false
  }

  public let loadedPath: String?
  package let probedCandidates: [String]
  package let symbols: AccessKitLiveSymbolTable

  internal let nativeOpLock: AccessKitNativeOpCoordinator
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
    self.nativeOpLock = AccessKitNativeOpCoordinator(
      initialSlot: AccessKitNativeOpCoordinator.Slot(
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
      !slot.isClosed && !slot.closeInProgress && slot.libraryBox != nil && slot.nativeProcs != nil
    }
  }

  /// Whether a live platform OS accessibility adapter is currently attached to this driver.
  public var isAttachedToNativeAdapter: Bool {
    nativeOpLock.withLock { !$0.isClosed && !$0.closeInProgress && $0.nativeAdapter != nil }
  }

  internal var hasPendingInitialUpdate: Bool {
    nativeOpLock.withLock {
      !$0.isClosed && !$0.closeInProgress && ($0.nativeAdapter?.hasPendingInitialUpdate ?? false)
    }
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

  /// Tears down any live native OS adapter and trampoline context strictly before `dlclose`.
  public func close() {
    callbackState.withLock { current in
      current.isClosed = true
      current.actionCallback = nil
    }
    let selfTID = AccessKitNativeOpCoordinator.currentThreadID()
    let teardown:
      (
        box: AccessKitLibraryBox?,
        procs: AccessKitNativeProcs?,
        adapter: AccessKitNativeAdapterBox?
      )? = nativeOpLock.withExclusiveOrReentrantLock(selfTID: selfTID) { slot, isReentrant in
        if isReentrant {
          slot.isClosed = true
          slot.closeInProgress = true
          slot.detachRequestedDuringOp = true
          if let adapter = slot.nativeAdapter {
            slot.nativeAdapter = nil
            slot.pendingFreeAdapter = adapter
          }
          return nil
        }
        guard !slot.isClosed else { return nil }
        slot.isClosed = true
        let box = slot.libraryBox
        let procs = slot.nativeProcs
        let adapter = slot.nativeAdapter
        slot.libraryBox = nil
        slot.nativeProcs = nil
        slot.nativeAdapter = nil
        if let box, let procs, let adapter {
          slot.opOwnerThread = selfTID
          slot.opDepth = 1
          slot.detachRequestedDuringOp = false
          return (box, procs, adapter)
        }
        return (box, nil, nil)
      }
    guard let teardown else { return }
    if let box = teardown.box, let procs = teardown.procs, let adapter = teardown.adapter {
      AccessKitNativeDelivery.freeAdapter(adapter, libraryBox: box, procs: procs)
      completeNativeOp(box: box, procs: procs)
    }
    // `teardown.box` drops here, invoking `dlclose` strictly AFTER `platformAdapterFree`.
  }
}

extension AccessKitLiveDriver {
  /// Translates a raw `accesskit-c` action code into a typed `AccessKitIncomingAction`.
  package func translateActionCode(
    _ rawCode: UInt32,
    targetID: UInt64,
    textValue: String?
  ) -> AccessKitIncomingAction? {
    translateActionCode(rawCode, targetID: targetID, textValue: textValue, numericValue: nil)
  }

  /// Translates a raw `accesskit-c` action code with optional string and numeric payloads.
  package func translateActionCode(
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
      } else if let numericValue, let actionID = Int32(exactly: numericValue) {
        semanticAction = .custom(String(actionID))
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

  /// Translates a raw `accesskit-c` action code and dispatches it to the registered callback.
  @discardableResult
  package func dispatchRawAction(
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
}
