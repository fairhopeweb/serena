package import SerenaHostSPI
private import Synchronization

/// Borrowed OS read-readiness source managed exclusively on the main-loop owner thread.
/// Implementations observe readiness only and never read from or close the file descriptor.
package protocol DisplayReadSource: AnyObject {
  /// Whether event and cancel handlers already execute inline on the owner's `RunLoop.main` turn.
  /// When `true`, signals advance the wake epoch and durable reasons without scheduling an extra
  /// wake block on the main queue.
  var deliversOnMainLoop: Bool { get }
  func setEventHandler(_ handler: @escaping @Sendable () -> Void)
  func setCancelHandler(_ handler: @escaping @Sendable () -> Void)
  func resume()
  func suspend()
  func cancel()
}

extension DisplayReadSource {
  package var deliversOnMainLoop: Bool { false }
}

/// Factory creating borrowed read-readiness sources for POSIX display descriptors.
package protocol DisplayReadSourceFactory {
  func makeReadSource(
    fileDescriptor: Int32,
    backend: String
  ) throws(MainLoopError) -> sending any DisplayReadSource
}

/// Non-Sendable owner-thread registry refcounting display sources across peer windows,
/// applying level-triggered suspension until `rearmBeforeSleep()`, and tracking asynchronous
/// cancellation acknowledgements before display teardown.
package final class MainLoopDisplaySourceRegistry {
  private struct ActivePOSIXEntry {
    let fd: Int32
    let displayIdentity: UInt
    let token: SourceToken
    var refCount: Int
  }

  private final class SourceToken: Sendable {
    private struct State {
      let source: any DisplayReadSource
      var retired = false
      var isSuspended = false
      var suspendCount = 0
    }

    let id: UInt64
    let deliversOnMainLoop: Bool
    private let state: Mutex<State>
    private let isRetiredFlag = Atomic<Bool>(false)
    private let cancelAcknowledged = Atomic<Bool>(false)

    init(id: UInt64, source: sending any DisplayReadSource) {
      self.id = id
      self.deliversOnMainLoop = source.deliversOnMainLoop
      self.state = Mutex(State(source: source))
    }

    func configureAndActivate(
      wakeCoordinator: MainLoopWakeCoordinator,
      tracker: RetirementTracker
    ) {
      let tokenID = self.id
      state.withLock { state in
        guard !state.retired else { return }
        state.source.setEventHandler { [weak self, weak wakeCoordinator] in
          guard let self, let wakeCoordinator else { return }
          self.handleReadEvent(wakeCoordinator: wakeCoordinator)
        }
        state.source.setCancelHandler { [weak self, weak wakeCoordinator, tracker] in
          guard let self, self.markCancelAcknowledged() else { return }
          tracker.completeRetirement(tokenID: tokenID)
          if let wakeCoordinator {
            self.notifyWake(wakeCoordinator: wakeCoordinator, reason: .retirement)
          }
        }
        state.source.resume()
      }
    }

    func handleReadEvent(wakeCoordinator: MainLoopWakeCoordinator) {
      let shouldSignal = state.withLock { state -> Bool in
        guard !state.retired, !state.isSuspended else { return false }
        state.isSuspended = true
        state.suspendCount += 1
        state.source.suspend()
        return true
      }
      guard shouldSignal else { return }
      notifyWake(wakeCoordinator: wakeCoordinator, reason: .display)
    }

    func rearmIfSuspended() {
      state.withLock { state in
        guard !state.retired, state.isSuspended, state.suspendCount > 0 else { return }
        state.isSuspended = false
        state.suspendCount -= 1
        state.source.resume()
      }
    }

    func retire() {
      state.withLock { state in
        guard !state.retired else { return }
        state.retired = true
        isRetiredFlag.store(true, ordering: .releasing)
        let pendingResumes = state.suspendCount
        state.isSuspended = false
        state.suspendCount = 0
        state.source.cancel()
        for _ in 0..<pendingResumes {
          state.source.resume()
        }
      }
    }

    func markCancelAcknowledged() -> Bool {
      guard isRetiredFlag.load(ordering: .acquiring) else { return false }
      let (exchanged, _) = cancelAcknowledged.compareExchange(
        expected: false,
        desired: true,
        ordering: .acquiringAndReleasing
      )
      return exchanged
    }

    func notifyWake(wakeCoordinator: MainLoopWakeCoordinator, reason: MainLoopWakeReason) {
      if deliversOnMainLoop {
        wakeCoordinator.recordInlineSignal(reason)
      } else {
        wakeCoordinator.signal(reason)
      }
    }
  }

  private final class RetirementTracker: Sendable {
    let pendingCount = Atomic<Int>(0)
    private let retiringTokens = Mutex<[UInt64: SourceToken]>([:])

    func beginRetirement(_ token: SourceToken) {
      retiringTokens.withLock { $0[token.id] = token }
      pendingCount.add(1, ordering: .acquiringAndReleasing)
    }

    func completeRetirement(tokenID: UInt64) {
      let removed = retiringTokens.withLock { $0.removeValue(forKey: tokenID) }
      pendingCount.subtract(1, ordering: .acquiringAndReleasing)
      _ = removed
    }
  }

  private let wakeCoordinator: MainLoopWakeCoordinator
  private let sourceFactory: (any DisplayReadSourceFactory)?
  private let tracker = RetirementTracker()
  private var posixByIdentity: [UInt: ActivePOSIXEntry] = [:]
  private var identityByFD: [Int32: UInt] = [:]
  private var passiveRefCounts: [DisplaySourceDescriptor: Int] = [:]
  private var nextTokenID: UInt64 = 0

  /// Creates a display-source registry bound to `wakeCoordinator`. When `sourceFactory` is `nil`,
  /// Linux uses `DispatchSource.makeReadSource` on `DispatchQueue.main`.
  package init(
    wakeCoordinator: MainLoopWakeCoordinator,
    sourceFactory: (any DisplayReadSourceFactory)? = nil
  ) {
    self.wakeCoordinator = wakeCoordinator
    if let sourceFactory {
      self.sourceFactory = sourceFactory
    } else {
      #if os(Linux) && canImport(Dispatch)
        self.sourceFactory = LinuxDispatchReadSourceFactory()
      #else
        self.sourceFactory = nil
      #endif
    }
  }

  deinit {
    retireAll()
  }

  /// Number of active, non-retired POSIX read sources currently registered.
  package var activeSourceCount: Int { posixByIdentity.count }

  /// Total active reference count across tracked passive descriptors (`.win32MessageQueue` and
  /// `.none`).
  package var passiveRegistrationCount: Int {
    var total = 0
    for count in passiveRefCounts.values {
      total += count
    }
    return total
  }

  /// Number of retired POSIX read sources whose cancel handler has not yet acknowledged completion.
  package var pendingRetirementCount: Int {
    tracker.pendingCount.load(ordering: .acquiring)
  }

  /// Returns `true` while any retired POSIX read source awaits asynchronous cancellation.
  package var hasPendingRetirements: Bool {
    pendingRetirementCount > 0
  }

  /// Registers or increments the reference count for `descriptor`.
  package func register(_ descriptor: DisplaySourceDescriptor) throws(MainLoopError) {
    switch descriptor.source {
    case .win32MessageQueue, .none:
      passiveRefCounts[descriptor, default: 0] += 1
    case .posixReadDescriptor(let fd, let displayIdentity):
      try registerPOSIXSource(
        fd: fd,
        displayIdentity: displayIdentity,
        backend: descriptor.backend
      )
    }
  }

  /// Decrements the reference count for `descriptor`, retiring the underlying read source when its
  /// count reaches zero. Releasing an unknown descriptor is a safe no-op.
  package func release(_ descriptor: DisplaySourceDescriptor) {
    switch descriptor.source {
    case .win32MessageQueue, .none:
      guard let count = passiveRefCounts[descriptor] else { return }
      if count <= 1 {
        passiveRefCounts.removeValue(forKey: descriptor)
      } else {
        passiveRefCounts[descriptor] = count - 1
      }
    case .posixReadDescriptor(let fd, let displayIdentity):
      releasePOSIXSource(fd: fd, displayIdentity: displayIdentity)
    }
  }

  /// Resumes any active POSIX read sources that suspended themselves on a prior readiness signal.
  package func rearmBeforeSleep() {
    for entry in posixByIdentity.values {
      entry.token.rearmIfSuspended()
    }
  }

  /// Retires all active POSIX read sources and clears passive registrations. Idempotent.
  package func retireAll() {
    passiveRefCounts.removeAll()
    let entries = Array(posixByIdentity.values)
    posixByIdentity.removeAll()
    identityByFD.removeAll()
    for entry in entries {
      retireToken(entry.token)
    }
  }

  private func registerPOSIXSource(
    fd: Int32,
    displayIdentity: UInt,
    backend: String
  ) throws(MainLoopError) {
    guard fd >= 0 else {
      throw MainLoopError.sourceRegistrationFailed(
        platform: Self.platformName,
        driver: backend,
        detail: "Invalid POSIX file descriptor \(fd)"
      )
    }

    if let existingIdentity = identityByFD[fd], existingIdentity != displayIdentity {
      throw MainLoopError.sourceRegistrationFailed(
        platform: Self.platformName,
        driver: backend,
        detail:
          "File descriptor \(fd) is already registered for display identity \(existingIdentity)"
      )
    }

    if var existing = posixByIdentity[displayIdentity] {
      guard existing.fd == fd else {
        throw MainLoopError.sourceRegistrationFailed(
          platform: Self.platformName,
          driver: backend,
          detail:
            "Display identity \(displayIdentity) is already registered with fd \(existing.fd)"
        )
      }
      existing.refCount += 1
      posixByIdentity[displayIdentity] = existing
      return
    }

    guard let sourceFactory else {
      throw MainLoopError.unsupportedBackend(
        platform: Self.platformName,
        driver: backend,
        detail: "POSIX display read-source registration is unavailable on this platform",
        remedy: "Use the platform's native display source or supply a DisplayReadSourceFactory"
      )
    }

    let source = try sourceFactory.makeReadSource(fileDescriptor: fd, backend: backend)
    nextTokenID &+= 1
    let token = SourceToken(id: nextTokenID, source: source)

    posixByIdentity[displayIdentity] = ActivePOSIXEntry(
      fd: fd,
      displayIdentity: displayIdentity,
      token: token,
      refCount: 1
    )
    identityByFD[fd] = displayIdentity
    token.configureAndActivate(wakeCoordinator: wakeCoordinator, tracker: tracker)
  }

  private func releasePOSIXSource(fd: Int32, displayIdentity: UInt) {
    guard var entry = posixByIdentity[displayIdentity], entry.fd == fd else { return }
    if entry.refCount > 1 {
      entry.refCount -= 1
      posixByIdentity[displayIdentity] = entry
      return
    }
    posixByIdentity.removeValue(forKey: displayIdentity)
    identityByFD.removeValue(forKey: fd)
    retireToken(entry.token)
  }

  private func retireToken(_ token: SourceToken) {
    tracker.beginRetirement(token)
    token.retire()
  }

  private static var platformName: String {
    #if os(Linux)
      return "Linux"
    #elseif os(Windows)
      return "Windows"
    #elseif os(macOS)
      return "macOS"
    #else
      return "Unknown"
    #endif
  }
}
