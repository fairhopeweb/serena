import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization

@testable import SerenaDesktop
@testable import SerenaUI

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#elseif os(Windows)
  import WinSDK
#endif

/// Simulated process-wide OS queue routing events to per-window inboxes on primary pumps.
internal final class SharedBufferedOSQueue: Sendable {
  private struct State: Sendable {
    var pendingOS: [(targetTitle: String, event: HostEvent)] = []
    var inboxes: [String: [HostEvent]] = [:]
    var hosts: [String: BufferedMockWindowHost] = [:]
  }

  private let state = Mutex(State())

  func register(_ host: BufferedMockWindowHost, title: String) {
    state.withLock { $0.hosts[title] = host }
  }

  func postOSEvent(_ event: HostEvent, toTitle title: String, wakePrimaryTitle: String) {
    let wakeTarget = state.withLock { current -> BufferedMockWindowHost? in
      current.pendingOS.append((targetTitle: title, event: event))
      return current.hosts[wakePrimaryTitle]
    }
    wakeTarget?.signalWake()
  }

  func pumpAndRoute(forTitle callerTitle: String) -> [HostEvent] {
    state.withLock { current in
      let batch = current.pendingOS
      current.pendingOS.removeAll(keepingCapacity: true)
      for item in batch {
        current.inboxes[item.targetTitle, default: []].append(item.event)
      }
      let result = current.inboxes[callerTitle] ?? []
      current.inboxes[callerTitle] = []
      return result
    }
  }

  func hasInboxEvents(forTitle title: String) -> Bool {
    state.withLock { !($0.inboxes[title]?.isEmpty ?? true) }
  }

  func drainInbox(forTitle title: String, maxCount: Int?) -> [HostEvent] {
    state.withLock { current in
      guard var inbox = current.inboxes[title], !inbox.isEmpty else { return [] }
      if let limit = maxCount, limit > 0, inbox.count > limit {
        let taken = Array(inbox.prefix(limit))
        inbox.removeFirst(limit)
        current.inboxes[title] = inbox
        return taken
      }
      current.inboxes[title] = []
      return inbox
    }
  }
}

/// Mock conforming to `BufferedMultiWindowHost` for verifying single-pump peer draining.
internal final class BufferedMockWindowHost: BufferedMultiWindowHost, Sendable {
  private struct State: Sendable {
    var windowState: WindowState
    var pendingWake: Bool = false
    var maxDrainPerCall: Int?
    var pollEventsCallCount: Int = 0
    var drainBufferedCallCount: Int = 0
    var sawZeroTimeoutWait: Bool = false
    var sawNegativeTimeoutWait: Bool = false
    var presentCount: Int = 0
    var closeCount: Int = 0
  }

  private struct WakeAdapter: WindowWakeHandle, Sendable {
    weak var owner: BufferedMockWindowHost?
    func wake() { owner?.signalWake() }
  }

  let videoDriverName = "buffered-mock"
  let title: String
  private let queue: SharedBufferedOSQueue
  private let state: Mutex<State>
  private let memoryClipboard = MemoryClipboard()

  init(config: WindowConfig, queue: SharedBufferedOSQueue, maxDrainPerCall: Int? = nil) {
    self.title = config.title
    self.queue = queue
    self.state = Mutex(
      State(windowState: WindowState(config: config), maxDrainPerCall: maxDrainPerCall)
    )
    queue.register(self, title: config.title)
  }

  var windowState: WindowState { state.withLock { $0.windowState } }
  var clipboard: any ClipboardStore { memoryClipboard }
  var wakeHandle: any WindowWakeHandle { WakeAdapter(owner: self) }
  var pollEventsCallCount: Int { state.withLock { $0.pollEventsCallCount } }
  var drainBufferedCallCount: Int { state.withLock { $0.drainBufferedCallCount } }
  var sawZeroTimeoutWait: Bool { state.withLock { $0.sawZeroTimeoutWait } }
  var sawNegativeTimeoutWait: Bool { state.withLock { $0.sawNegativeTimeoutWait } }
  var presentCount: Int { state.withLock { $0.presentCount } }
  var closeCount: Int { state.withLock { $0.closeCount } }

  var hasBufferedEvents: Bool {
    guard state.withLock({ $0.windowState.isOpen }) else { return false }
    return queue.hasInboxEvents(forTitle: title)
  }

  func signalWake() {
    state.withLock { $0.pendingWake = true }
  }

  func pollEvents() -> [HostEvent] {
    state.withLock {
      $0.pollEventsCallCount += 1
      $0.pendingWake = false
    }
    return queue.pumpAndRoute(forTitle: title)
  }

  func drainBufferedEvents() -> [HostEvent] {
    let limit = state.withLock { current -> Int? in
      current.drainBufferedCallCount += 1
      current.pendingWake = false
      return current.maxDrainPerCall
    }
    return queue.drainInbox(forTitle: title, maxCount: limit)
  }

  func waitEvents(timeoutMilliseconds: Int32) -> [HostEvent] {
    state.withLock { current in
      if timeoutMilliseconds == 0 { current.sawZeroTimeoutWait = true }
      if timeoutMilliseconds < 0 { current.sawNegativeTimeoutWait = true }
    }
    if timeoutMilliseconds == 0 {
      state.withLock { $0.pendingWake = false }
      return queue.pumpAndRoute(forTitle: title)
    }
    let clock = ContinuousClock()
    let deadline: ContinuousClock.Instant? =
      timeoutMilliseconds > 0
      ? clock.now.advanced(by: .milliseconds(Int(timeoutMilliseconds)))
      : nil
    while true {
      let ready = state.withLock { current -> Bool in
        !current.windowState.isOpen || current.pendingWake
      }
      if ready || queue.hasInboxEvents(forTitle: title) {
        state.withLock { $0.pendingWake = false }
        return queue.pumpAndRoute(forTitle: title)
      }
      if let deadline, clock.now >= deadline { return [] }
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        _ = usleep(1_000)
      #elseif os(Windows)
        Sleep(1)
      #endif
    }
  }

  func enqueueSynthetic(_ event: HostEvent) {
    queue.postOSEvent(event, toTitle: title, wakePrimaryTitle: title)
  }

  func present(framebuffer _: HostFramebuffer) {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.windowState.needsRedraw = false
      current.presentCount += 1
    }
  }

  func requestRedraw() { signalWake() }
  func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    throw SDL3HostError.unsupportedVideoDriver(videoDriverName)
  }
  func setCursor(_: CursorStyle) {}
  func setTitle(_ newTitle: String) { state.withLock { $0.windowState.title = newTitle } }
  func startTextInput() {}
  func stopTextInput() {}
  func setTextInputArea(rect _: LayoutRect, cursorOffset _: Int32) {}
  func close() {
    state.withLock { current in
      current.windowState.isOpen = false
      current.pendingWake = true
      current.closeCount += 1
    }
  }
}

internal struct ThreeWindowLoopApp: App {
  let m0 = LoopCounterModel()
  let m1 = LoopCounterModel()
  let m2 = LoopCounterModel()

  var body: some Scene {
    Window("W0", id: "w0", width: 280, height: 180) {
      LoopCounterView(model: m0, buttonKey: "w0-btn", labelKey: "w0-label")
    }
    Window("W1", id: "w1", width: 280, height: 180) {
      LoopCounterView(model: m1, buttonKey: "w1-btn", labelKey: "w1-label")
    }
    Window("W2", id: "w2", width: 280, height: 180) {
      LoopCounterView(model: m2, buttonKey: "w2-btn", labelKey: "w2-label")
    }
  }
}

private struct LoopEnvTagKey: EnvironmentKey {
  static let defaultValue = "unset"
}

extension EnvironmentValues {
  internal var loopEnvTag: String {
    get { self[LoopEnvTagKey.self] }
    set { self[LoopEnvTagKey.self] = newValue }
  }
}

internal struct StyledEnvProbeView: View {
  @Environment(\.loopEnvTag) private var tag
  @Environment(\.controlSize) private var controlSize
  @Environment(\.theme) private var theme

  var body: some View {
    let scheme = theme.colorScheme == .dark ? "dark" : "light"
    Text("\(tag)|\(controlSize)|\(scheme)")
      .id("styled-env-probe")
  }
}

internal struct StyledDesktopLoopApp: App {
  nonisolated static var customDarkTheme: Theme {
    var theme = Theme.dark
    theme.palette.canvas = .srgb(red: 0.12, green: 0.14, blue: 0.22)
    return theme
  }

  var body: some Scene {
    Window("Styled", id: "styled", width: 320, height: 200) {
      StyledEnvProbeView()
    }
    .preferredTheme(Self.customDarkTheme)
    .environment(\.loopEnvTag, "injected-tag")
    .environment(\.controlSize, .small)
  }
}
