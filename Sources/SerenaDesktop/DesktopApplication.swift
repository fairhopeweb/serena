internal import SerenaHost
internal import SerenaHostSPI
internal import SerenaUI
private import Synchronization

/// Coalesce Dock clicks and policy changes while window creation or teardown is in flight.
internal final class DesktopApplicationRequests: Sendable {
  private struct Pending: Sendable {
    var policy: AppActivationPolicy?
    var reopen = false
  }

  private let pending = Mutex(Pending())
  private let wake: any WindowWakeHandle

  init(wake: any WindowWakeHandle) {
    self.wake = wake
  }

  var setPolicy: SetActivationPolicyAction {
    SetActivationPolicyAction { [weak self] policy in
      guard let self else { return }
      pending.withLock { $0.policy = policy }
      wake.wake()
    }
  }

  var hasPendingPolicy: Bool {
    pending.withLock { $0.policy != nil }
  }

  var hasPendingReopen: Bool {
    pending.withLock { $0.reopen }
  }

  func takePolicy() -> AppActivationPolicy? {
    pending.withLock {
      let policy = $0.policy
      $0.policy = nil
      return policy
    }
  }

  func requestReopen() {
    pending.withLock { $0.reopen = true }
    wake.wake()
  }

  func takeReopen() -> Bool {
    pending.withLock {
      let reopen = $0.reopen
      $0.reopen = false
      return reopen
    }
  }
}

extension DesktopWindowLoop {
  /// Named scenes synthesize a launch descriptor during selection. Retain its root
  /// and launch overrides alongside the on-demand Settings descriptor for Dock reopen.
  static func sessionWindows(_ catalog: SceneCatalog, opened: [OpenedHostEntry])
    -> [WindowSceneDescriptor]
  {
    guard catalog.windows.allSatisfy(\.isSettings) else { return catalog.windows }
    return opened.map(\.descriptor) + catalog.windows
  }
}

extension DesktopWindowLoop.SessionState {
  var hasSettings: Bool { catalogWindows.contains(where: \.isSettings) }

  func openSettings() {
    guard let settings = catalogWindows.first(where: \.isSettings) else { return }
    openWindowQueue.enqueue(PendingOpenWindowRequest(from: OpenWindowRequest(id: settings.id)))
  }
}

extension DesktopLifecycle {
  func installApplication(_ session: Session, hosts: [Entry]) {
    let daemon = session.daemon
    let cocoa = hosts.contains { $0.host is SDL3WindowHost && $0.host.videoDriverName == "cocoa" }
    guard nativeSession, cocoa || daemon.useMacCocoaRunLoop else { return }
    application = DesktopApplicationSession(
      accessory: daemon.runsAsDaemon, keepAlive: daemon.runsAsDaemon || daemon.keepsRunning,
      reopen: { [requests = daemon.applicationRequests] in requests.requestReopen() },
      quit: { [controller] in controller.requestStop() })
  }

  func updateApplication(_ session: Session) {
    if let policy = session.daemon.applicationRequests.takePolicy() {
      application?.setAccessory(policy == .accessory)
    }
    if pumpTarget == nil && application?.pollWindowlessQuit() == true {
      controller.requestStop()
    }
  }

  /// This runs after pending closes have drained. Reusing a WindowGroup's live slot
  /// avoids creating a second window when Dock clicks arrive during bootstrap.
  func handleReopen(_ session: Session) {
    guard session.daemon.applicationRequests.takeReopen() else { return }
    if let existing = activeSlots.first(where: {
      !$0.context.descriptor.isOverlayPanel && !$0.context.descriptor.isSettings
    }) {
      bringToFront(existing.context, session: session)
    } else if let primary = session.catalogWindows.first(where: {
      $0.autoOpenOnLaunch && !$0.isOverlayPanel && !$0.isSettings && $0.valueTypeID == nil
    }) {
      session.openWindowQueue.enqueue(
        PendingOpenWindowRequest(from: OpenWindowRequest(id: primary.id), reveal: true))
    }
  }
}

internal struct DesktopWindowApplication: Sendable {
  let setActivationPolicy: SetActivationPolicyAction
  let openSettings: (@AppActor () -> Void)?
  let dismissSettings: (@AppActor () -> Void)?

  init(
    session: DesktopWindowLoop.SessionState, descriptor: WindowSceneDescriptor,
    controls: DesktopShellControlStore
  ) {
    setActivationPolicy = session.daemon.applicationRequests.setPolicy
    if session.hasSettings {
      let action = session.openWindowAction
      openSettings = { action(id: "settings") }
    } else {
      openSettings = nil
    }
    if descriptor.isSettings {
      dismissSettings = { controls.requestSettingsEscape() }
    } else {
      dismissSettings = nil
    }
  }
}
