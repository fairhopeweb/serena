internal import SerenaHostSPI

internal struct DesktopAppWorkBatch: DesktopCoalescingPayload {
  var events: [HostEvent] = []
  var textInputResetID: UInt64 = 0
  var dirtyObserved: Bool = false
  var a11yActionsPending: Bool = false
  var virtualScrollSyncNeeded: Bool = false
  var motionCompletionsPending: Bool = false
  var keyframeStepNeeded: Bool = false
  var windowUnpaused: Bool = false

  var isEmpty: Bool {
    events.isEmpty && !dirtyObserved && !a11yActionsPending && !virtualScrollSyncNeeded
      && !motionCompletionsPending && !keyframeStepNeeded && !windowUnpaused
  }
}

internal typealias DesktopAppWorkChannel = DesktopCoalescingChannel<DesktopAppWorkBatch>

extension DesktopAppWorkChannel {
  /// Only Thread 0 can attach the ID of the session that produced the native packets.
  /// Synthetic geometry and URL notifications leave that ID untouched when coalescing.
  internal func pushEvents(_ events: [HostEvent], textInputResetID: UInt64? = nil) {
    guard !events.isEmpty else { return }
    update { batch in
      if let textInputResetID, batch.textInputResetID != textInputResetID {
        batch.events.removeAll { $0.belongsToTextInputSession }
        batch.textInputResetID = textInputResetID
      }
      batch.events.append(contentsOf: events)
    }
  }
  internal func signalDirty() { update { $0.dirtyObserved = true } }
  internal func signalA11yActions() { update { $0.a11yActionsPending = true } }
  internal func signalVirtualScrollSync() { update { $0.virtualScrollSyncNeeded = true } }
  internal func signalMotionCompletions() { update { $0.motionCompletionsPending = true } }
  internal func signalKeyframeStep() { update { $0.keyframeStepNeeded = true } }
  internal func signalWindowUnpaused() { update { $0.windowUnpaused = true } }
}

internal struct DesktopRenderTrigger: DesktopCoalescingPayload {
  var presentRequested: Bool = false
  var liveValueChanged: Bool = false
  var pendingResize: (width: Int, height: Int)?
  var clearReconfigureRetry: Bool = false
  var pendingPresentsWithTransaction: Bool?

  var isEmpty: Bool {
    !presentRequested && !liveValueChanged && pendingResize == nil && !clearReconfigureRetry
      && pendingPresentsWithTransaction == nil
  }
}

internal typealias DesktopRenderSignalChannel = DesktopCoalescingChannel<DesktopRenderTrigger>

extension DesktopRenderSignalChannel {
  internal func requestPresent() { update { $0.presentRequested = true } }
  internal func signalLiveValueChanged() { update { $0.liveValueChanged = true } }
  internal func setPresentsWithTransaction(_ enabled: Bool) {
    update { $0.pendingPresentsWithTransaction = enabled }
  }

  internal func requestResizeAndPresent(
    width: Int,
    height: Int,
    clearReconfigureRetry: Bool
  ) {
    update { trigger in
      trigger.pendingResize = (width, height)
      trigger.presentRequested = true
      if clearReconfigureRetry { trigger.clearReconfigureRetry = true }
    }
  }
}
