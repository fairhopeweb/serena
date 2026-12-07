internal import CAccessKit
private import SerenaLayout
import Synchronization

/// `@safe` retained C-ABI trampoline state owned by a live `AccessKitNativeAdapterBox`.
@safe
internal final class AccessKitActionTrampolineBox: Sendable {
  private struct DriverRef {
    weak var value: AccessKitLiveDriver?
  }

  private let driverRef: Mutex<DriverRef>
  private let initialUpdate: Mutex<AccessKitEncodedUpdate?>
  let procs: AccessKitNativeProcs

  init(
    driver: AccessKitLiveDriver,
    initialUpdate: AccessKitEncodedUpdate?,
    procs: AccessKitNativeProcs
  ) {
    self.driverRef = Mutex(DriverRef(value: driver))
    self.initialUpdate = Mutex(initialUpdate)
    self.procs = procs
  }

  var driver: AccessKitLiveDriver? {
    driverRef.withLock { $0.value }
  }

  var hasPendingInitialUpdate: Bool {
    initialUpdate.withLock { $0 != nil }
  }

  /// Consumes and releases the stored initial tree snapshot on first activation.
  func takeInitialUpdate() -> AccessKitEncodedUpdate? {
    initialUpdate.withLock { current in
      let taken = current
      current = nil
      return taken
    }
  }
}

/// `@safe` owner of an opaque live platform adapter pointer and its retained C callback context.
@safe
internal final class AccessKitNativeAdapterBox: @unchecked Sendable {
  private let raw: UnsafeMutableRawPointer
  private var retainedContext: UnsafeMutableRawPointer?

  @unsafe
  init(_ raw: UnsafeMutableRawPointer, retainedContext: UnsafeMutableRawPointer) {
    unsafe self.raw = unsafe raw
    unsafe self.retainedContext = unsafe retainedContext
  }

  @unsafe
  var pointer: UnsafeMutableRawPointer {
    unsafe raw
  }

  var hasPendingInitialUpdate: Bool {
    guard let ctx = unsafe retainedContext else { return false }
    let box = unsafe Unmanaged<AccessKitActionTrampolineBox>.fromOpaque(ctx).takeUnretainedValue()
    return box.hasPendingInitialUpdate
  }

  /// Releases the retained `AccessKitActionTrampolineBox` strictly AFTER `platformAdapterFree`.
  func releaseCallbackContext() {
    if let ctx = unsafe retainedContext {
      unsafe retainedContext = nil
      unsafe Unmanaged<AccessKitActionTrampolineBox>.fromOpaque(ctx).release()
    }
  }
}

@safe
internal enum AccessKitNativeDelivery {
  private struct BuildPayload {
    let update: AccessKitEncodedUpdate
    let procs: AccessKitNativeProcs
    var didBuild = false
  }

  static func createAdapter(
    driver: AccessKitLiveDriver,
    windowHandle: UInt,
    initialUpdate: AccessKitEncodedUpdate?,
    libraryBox: AccessKitLibraryBox,
    procs: AccessKitNativeProcs
  ) -> AccessKitNativeAdapterBox? {
    let trampolineBox = AccessKitActionTrampolineBox(
      driver: driver,
      initialUpdate: initialUpdate,
      procs: procs
    )
    let rawCtx = unsafe Unmanaged.passRetained(trampolineBox).toOpaque()
    let rawAdapter: UnsafeMutableRawPointer? = unsafe withExtendedLifetime(libraryBox) {
      #if os(Linux)
        let newFn = unsafe unsafeBitCast(
          procs.platformAdapterNewSymbol,
          to: AccessKitNativeProcs.UnixAdapterNewFn.self
        )
        return unsafe newFn(
          Self.initialTreeTrampoline,
          rawCtx,
          Self.actionHandlerTrampoline,
          rawCtx,
          Self.deactivationTrampoline,
          rawCtx
        )
      #elseif os(macOS) || os(Windows)
        guard let rawWindow = unsafe UnsafeMutableRawPointer(bitPattern: windowHandle) else {
          return nil
        }
        let newFn = unsafe unsafeBitCast(
          procs.platformAdapterNewSymbol,
          to: AccessKitNativeProcs.WindowAdapterNewFn.self
        )
        return unsafe newFn(
          rawWindow,
          Self.initialTreeTrampoline,
          rawCtx,
          Self.actionHandlerTrampoline,
          rawCtx
        )
      #else
        return nil
      #endif
    }
    guard let adapterPtr = unsafe rawAdapter else {
      unsafe Unmanaged<AccessKitActionTrampolineBox>.fromOpaque(rawCtx).release()
      return nil
    }
    return unsafe AccessKitNativeAdapterBox(adapterPtr, retainedContext: rawCtx)
  }

  static func freeAdapter(
    _ adapter: AccessKitNativeAdapterBox,
    libraryBox: AccessKitLibraryBox,
    procs: AccessKitNativeProcs
  ) {
    withExtendedLifetime(libraryBox) {
      unsafe procs.platformAdapterFree(adapter.pointer)
    }
    adapter.releaseCallbackContext()
  }

  static func pushUpdate(
    _ update: AccessKitEncodedUpdate,
    libraryBox: AccessKitLibraryBox,
    procs: AccessKitNativeProcs,
    adapter: AccessKitNativeAdapterBox
  ) -> Bool {
    withExtendedLifetime(libraryBox) {
      var payload = BuildPayload(update: update, procs: procs)
      return withUnsafeMutablePointer(to: &payload) { ptr in
        let rawCtx = UnsafeMutableRawPointer(ptr)
        #if os(Linux)
          let updateFn = unsafe unsafeBitCast(
            procs.platformAdapterUpdateSymbol,
            to: AccessKitNativeProcs.UnixUpdateIfActiveFn.self
          )
          unsafe updateFn(adapter.pointer, Self.buildTreeUpdateTrampoline, rawCtx)
          return unsafe ptr.pointee.didBuild
        #elseif os(macOS) || os(Windows)
          guard let raise = unsafe procs.platformQueuedEventsRaise else {
            return false
          }
          let updateFn = unsafe unsafeBitCast(
            procs.platformAdapterUpdateSymbol,
            to: AccessKitNativeProcs.QueuedUpdateIfActiveFn.self
          )
          let events = unsafe updateFn(adapter.pointer, Self.buildTreeUpdateTrampoline, rawCtx)
          if let events = unsafe events {
            unsafe raise(events)
          }
          return unsafe ptr.pointee.didBuild
        #else
          return false
        #endif
      }
    }
  }

  internal static func decodeTranslatedAction(
    _ request: serena_accesskit_action_request
  ) -> (actionCode: UInt32, targetID: UInt64, textValue: String?, numericValue: Double?) {
    let actionCode = UInt32(unsafe request.action)
    let targetID = unsafe request.target
    let hasData = unsafe request.has_data != 0
    let hasString = unsafe request.has_string_value != 0
    let hasNumeric = unsafe request.has_numeric_value != 0
    let rawNumeric = unsafe request.numeric_value
    let textValue: String? =
      if hasData, hasString, let cStr = unsafe request.string_value {
        unsafe String(cString: cStr)
      } else {
        nil
      }
    let numericValue: Double? =
      if hasData, hasNumeric, rawNumeric.isFinite {
        rawNumeric
      } else {
        nil
      }
    return (actionCode, targetID, textValue, numericValue)
  }

  internal static func decodeActionPayloadForTesting(
    action: UInt8,
    target: UInt64,
    hasData: Bool,
    stringValue: String?,
    hasNumericValue: Bool,
    numericValue: Double
  ) -> (actionCode: UInt32, targetID: UInt64, textValue: String?, numericValue: Double?) {
    if let stringValue {
      return stringValue.withCString { cStr in
        let req = unsafe serena_accesskit_action_request(
          action: action,
          target: target,
          has_data: hasData ? 1 : 0,
          has_string_value: 1,
          has_numeric_value: hasNumericValue ? 1 : 0,
          string_value: cStr,
          numeric_value: numericValue
        )
        return unsafe decodeTranslatedAction(req)
      }
    }
    let req = unsafe serena_accesskit_action_request(
      action: action,
      target: target,
      has_data: hasData ? 1 : 0,
      has_string_value: 0,
      has_numeric_value: hasNumericValue ? 1 : 0,
      string_value: nil,
      numeric_value: numericValue
    )
    return unsafe decodeTranslatedAction(req)
  }

  private static let initialTreeTrampoline: AccessKitNativeProcs.TreeUpdateFactoryFn = { rawCtx in
    guard let rawCtx = unsafe rawCtx else { return nil }
    let box = unsafe Unmanaged<AccessKitActionTrampolineBox>.fromOpaque(rawCtx)
      .takeUnretainedValue()
    guard let update = box.takeInitialUpdate() else { return nil }
    return unsafe buildNativeTreeUpdate(from: update, procs: box.procs)
  }

  private static let actionHandlerTrampoline: AccessKitNativeProcs.ActionHandlerFn = {
    rawRequest, rawCtx in
    guard let rawRequest = unsafe rawRequest, let rawCtx = unsafe rawCtx else { return }
    let box = unsafe Unmanaged<AccessKitActionTrampolineBox>.fromOpaque(rawCtx)
      .takeUnretainedValue()
    var translated = unsafe serena_accesskit_action_request()
    unsafe serena_accesskit_translate_action_request(rawRequest, &translated)
    let decoded = unsafe decodeTranslatedAction(translated)
    unsafe box.procs.actionRequestFree(rawRequest)
    guard let driver = box.driver else { return }
    _ = driver.dispatchRawAction(
      code: decoded.actionCode,
      targetID: decoded.targetID,
      textValue: decoded.textValue,
      numericValue: decoded.numericValue
    )
  }

  private static let deactivationTrampoline: AccessKitNativeProcs.DeactivationHandlerFn = { _ in }

  private static let buildTreeUpdateTrampoline: AccessKitNativeProcs.TreeUpdateFactoryFn = {
    rawCtx in
    guard let rawCtx = unsafe rawCtx else { return nil }
    let payloadPtr = unsafe rawCtx.assumingMemoryBound(to: BuildPayload.self)
    let update = unsafe payloadPtr.pointee.update
    let procs = unsafe payloadPtr.pointee.procs
    guard let built = unsafe buildNativeTreeUpdate(from: update, procs: procs) else {
      return nil
    }
    unsafe payloadPtr.pointee.didBuild = true
    return unsafe built
  }

  static func buildNativeTreeUpdate(
    from update: AccessKitEncodedUpdate,
    procs: AccessKitNativeProcs
  ) -> UnsafeMutableRawPointer? {
    let focusID = (update.focusedID ?? update.rootID).rawValue
    guard
      let treeUpdate = unsafe procs.treeUpdateWithCapacityAndFocus(
        UInt(update.nodes.count),
        focusID
      )
    else {
      return nil
    }
    for record in update.nodes {
      guard let nodePtr = unsafe procs.nodeNew(record.roleCode.nativeAccessKitRole) else {
        continue
      }
      let bounds = serena_accesskit_rect(
        x0: Double(record.bounds.x),
        y0: Double(record.bounds.y),
        x1: Double(record.bounds.x) + Double(record.bounds.width),
        y1: Double(record.bounds.y) + Double(record.bounds.height)
      )
      unsafe procs.nodeSetBounds(nodePtr, bounds)
      if let label = update.string(for: record.label) {
        label.withCString { cLabel in
          unsafe procs.nodeSetLabel(nodePtr, cLabel)
        }
      }
      if let value = update.string(for: record.value) {
        value.withCString { cValue in
          unsafe procs.nodeSetValue(nodePtr, cValue)
        }
      }
      if (record.statesBits & SemanticStates.disabled.rawValue) != 0 {
        unsafe procs.nodeSetDisabled(nodePtr)
      }
      unsafe applyActionMask(record.actionMask, to: nodePtr, procs: procs)
      for childID in update.children(for: record) {
        unsafe procs.nodePushChild(nodePtr, childID.rawValue)
      }
      unsafe procs.treeUpdatePushNode(treeUpdate, record.id.rawValue, nodePtr)
    }
    if update.isInitialTree || update.rootChanged {
      if let treePtr = unsafe procs.treeNew(update.rootID.rawValue) {
        unsafe procs.treeUpdateSetTree(treeUpdate, treePtr)
      }
    }
    return unsafe treeUpdate
  }

  private static func applyActionMask(
    _ mask: AccessKitActionMask,
    to nodePtr: UnsafeMutableRawPointer,
    procs: AccessKitNativeProcs
  ) {
    let pairs: [(AccessKitActionMask, AccessKitCActionCode)] = [
      (.press, .click),
      (.focus, .focus),
      (.blur, .blur),
      (.setValue, .setValue),
      (.increment, .increment),
      (.decrement, .decrement),
      (.scrollIntoView, .scrollIntoView),
      (.collapse, .collapse),
      (.expand, .expand),
      (.showContextMenu, .showContextMenu),
    ]
    for (flag, code) in pairs where mask.contains(flag) {
      unsafe procs.nodeAddAction(nodePtr, UInt8(code.rawValue))
    }
  }
}
