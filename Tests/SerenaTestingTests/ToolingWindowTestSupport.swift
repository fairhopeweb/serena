import Observation
import SerenaAppTooling
import SerenaCore
import SerenaDesktop
import SerenaHost
import SerenaHostSPI
import SerenaInspector
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaTesting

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

@AppActor
@Observable
internal final class LiveSessionModel {
  var count: Int = 0
  var note: String = ""
}

internal struct LiveSessionView: View {
  let model: LiveSessionModel

  var body: some View {
    let theme = Environment(\.theme).wrappedValue
    VStack(alignment: .leading, spacing: theme.spacing.md) {
      Text("Count: \(model.count)")
        .font(theme.typography.headline)
        .id("status-label")
      Button("Increment") {
        model.count += 1
      }
      .id("inc-button")
      TextField(
        "Note",
        text: Binding(get: { model.note }, set: { model.note = $0 }),
        prompt: Text("Type note")
      )
      .id("note-field")
    }
    .padding(theme.spacing.lg)
    .background(theme.palette.surface)
    .cornerRadius(theme.radii.md)
    .id("live-session-root")
  }
}

/// Pure-Swift, cross-platform mock `LiveWindowHost` (zero `unsafe` / zero SDL3 dependency) so
/// `DesktopWindowLoop` event-loop, wake, idle, cursor, IME, and inspector tests run on every CI.
internal final class MockLiveWindowHost: LiveWindowHost, Sendable {
  private struct State: Sendable {
    var windowState: WindowState
    var queue: [HostEvent] = []
    var pendingWake: Bool = false
    var cursors: [CursorStyle] = []
    var titles: [String] = []
    var textInputStartCount: Int = 0
    var textInputStopCount: Int = 0
    var imeEvents: [String] = []
    var lastTextInputRect: LayoutRect?
    var presentCount: Int = 0
    var waitCallCount: Int = 0
    var idleWaitCallCount: Int = 0
    var sawNegativeTimeoutWait: Bool = false
    var lastWaitExitInstant: ContinuousClock.Instant?
    var closeCount: Int = 0
  }

  private struct WakeAdapter: WindowWakeHandle, Sendable {
    weak var owner: MockLiveWindowHost?

    func wake() {
      owner?.signalWake()
    }
  }

  let videoDriverName: String
  private let state: Mutex<State>
  private let memoryClipboard = MemoryClipboard()
  private let onBeforeClose: (@Sendable () -> Void)?

  init(
    config: WindowConfig = WindowConfig(),
    videoDriverName: String = "mock",
    onBeforeClose: (@Sendable () -> Void)? = nil
  ) {
    self.videoDriverName = videoDriverName
    self.state = Mutex(State(windowState: WindowState(config: config)))
    self.onBeforeClose = onBeforeClose
  }

  var windowState: WindowState { state.withLock { $0.windowState } }
  var clipboard: any ClipboardStore { memoryClipboard }
  var wakeHandle: any WindowWakeHandle { WakeAdapter(owner: self) }

  var recordedCursors: [CursorStyle] { state.withLock { $0.cursors } }
  var textInputStartCount: Int { state.withLock { $0.textInputStartCount } }
  var textInputStopCount: Int { state.withLock { $0.textInputStopCount } }
  var imeEvents: [String] { state.withLock { $0.imeEvents } }
  var lastTextInputRect: LayoutRect? { state.withLock { $0.lastTextInputRect } }
  var presentCount: Int { state.withLock { $0.presentCount } }
  var waitCallCount: Int { state.withLock { $0.waitCallCount } }
  var idleWaitCallCount: Int { state.withLock { $0.idleWaitCallCount } }
  var sawNegativeTimeoutWait: Bool { state.withLock { $0.sawNegativeTimeoutWait } }
  var lastWaitExitInstant: ContinuousClock.Instant? { state.withLock { $0.lastWaitExitInstant } }
  var closeCount: Int { state.withLock { $0.closeCount } }

  func signalWake() {
    state.withLock { $0.pendingWake = true }
  }

  func pollEvents() -> [HostEvent] {
    drainEventsLocked()
  }

  func waitEvents(timeoutMilliseconds: Int32) -> [HostEvent] {
    state.withLock { current in
      current.waitCallCount += 1
      if timeoutMilliseconds != 0 {
        current.idleWaitCallCount += 1
      }
      if timeoutMilliseconds < 0 {
        current.sawNegativeTimeoutWait = true
      }
    }
    if timeoutMilliseconds == 0 {
      return drainEventsLocked()
    }
    let clock = ContinuousClock()
    let deadline: ContinuousClock.Instant? =
      timeoutMilliseconds > 0
      ? clock.now.advanced(by: .milliseconds(Int(timeoutMilliseconds)))
      : nil

    while true {
      let ready = state.withLock { current -> Bool in
        !current.windowState.isOpen || !current.queue.isEmpty || current.pendingWake
      }
      if ready {
        let events = drainEventsLocked()
        state.withLock { $0.lastWaitExitInstant = clock.now }
        return events
      }
      if let deadline, clock.now >= deadline {
        state.withLock { $0.lastWaitExitInstant = clock.now }
        return []
      }
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        _ = usleep(1_000)
      #elseif os(Windows)
        Sleep(1)
      #endif
    }
  }

  func enqueueSynthetic(_ event: HostEvent) {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.queue.append(event)
      current.pendingWake = true
    }
  }

  func present(framebuffer _: HostFramebuffer) {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.windowState.needsRedraw = false
      current.presentCount += 1
    }
  }

  func requestRedraw() {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.windowState.needsRedraw = true
      current.pendingWake = true
    }
  }

  func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    throw SDL3HostError.unsupportedVideoDriver(videoDriverName)
  }

  func setCursor(_ style: CursorStyle) {
    state.withLock { $0.cursors.append(style) }
  }

  func setTitle(_ title: String) {
    state.withLock { current in
      current.windowState.title = title
      current.titles.append(title)
    }
  }

  func startTextInput() {
    state.withLock { current in
      current.textInputStartCount += 1
      current.imeEvents.append("start")
    }
  }

  func stopTextInput() {
    state.withLock { current in
      current.textInputStopCount += 1
      current.imeEvents.append("stop")
    }
  }

  func setTextInputArea(rect: LayoutRect, cursorOffset _: Int32) {
    state.withLock { current in
      current.lastTextInputRect = rect
      current.imeEvents.append("area")
    }
  }

  func close() {
    onBeforeClose?()
    state.withLock { current in
      current.windowState.isOpen = false
      current.pendingWake = true
      current.closeCount += 1
    }
  }

  private func drainEventsLocked() -> [HostEvent] {
    state.withLock { current in
      current.pendingWake = false
      guard current.windowState.isOpen else { return [] }
      let drained = current.queue
      current.queue.removeAll(keepingCapacity: true)
      for event in drained {
        switch event {
        case .resize(let width, let height):
          current.windowState.width = width
          current.windowState.height = height
          current.windowState.needsRedraw = true
        case .scaleChange(let scale):
          current.windowState.scaleFactor = scale
          current.windowState.needsRedraw = true
        case .closeRequested:
          current.windowState.hasPendingCloseRequest = true
        default:
          break
        }
      }
      return drained
    }
  }
}

internal enum LiveTestHelpers {
  static func uniquePath(prefix: String, ext: String) -> String {
    let pid = CoreAtomicFileIO.currentProcessID()
    let suffix = UInt32.random(in: 100_000...999_999)
    return "\(POSIXFileIO.temporaryDirectory)/serena-live-\(prefix)-\(pid)-\(suffix).\(ext)"
  }

  static func findNode(in tree: JSONValue, key targetKey: String) -> JSONValue? {
    if let rootNode = tree["tree"] {
      return Self.findNode(in: rootNode, key: targetKey)
    }
    if tree["key"]?.stringValue == targetKey {
      return tree
    }
    if let children = tree["children"]?.arrayValue {
      for child in children {
        if let found = Self.findNode(in: child, key: targetKey) {
          return found
        }
      }
    }
    return nil
  }

  static func waitUntil(
    timeout: Duration = .seconds(15),
    _ predicate: @Sendable () -> Bool
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  static func waitForFrameAdvance(
    client: InspectorClient,
    above baseline: Int64,
    timeout: Duration = .seconds(5)
  ) async throws -> Int64 {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
      let ping = try await client.call(method: "inspector.ping")
      if let count = ping["frameCount"]?.intValue, count > baseline {
        return count
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    let finalPing = try await client.call(method: "inspector.ping")
    return finalPing["frameCount"]?.intValue ?? baseline
  }

  /// Exercises ping, zero-submission idle check, `action.invoke(press)`, `tree.dump`, and
  /// non-blank `capture.png` verification against any live `InspectorClient`, returning the tree.
  static func verifyCoreInspectorSession(
    client: InspectorClient,
    expectedWidth: Int,
    expectedHeight: Int
  ) async throws -> JSONValue {
    let ping1 = try await client.call(method: "inspector.ping")
    #expect(ping1["version"] == .string("1.0"))
    let initialFrames = try #require(ping1["frameCount"]?.intValue)
    #expect(initialFrames >= 1)

    try await Task.sleep(for: .milliseconds(45))
    let pingIdle = try await client.call(method: "inspector.ping")
    #expect(pingIdle["frameCount"]?.intValue == initialFrames)

    let invoked = try await client.call(
      method: "action.invoke",
      params: .object(["key": .string("inc-button"), "action": .string("press")])
    )
    #expect(invoked["invoked"] == .bool(true))

    let afterFrames = try await waitForFrameAdvance(client: client, above: initialFrames)
    #expect(afterFrames > initialFrames)

    let tree = try await client.call(method: "tree.dump")
    let status = try #require(findNode(in: tree, key: "status-label"))
    #expect(status["label"] == .string("Count: 1"))

    let capture = try await client.call(method: "capture.png")
    let encoded = try #require(capture["data"]?.stringValue)
    let pngBytes = try Base64Codec.decode(encoded)
    let meta = try PNGCodec.validate(pngBytes)
    #expect(meta.width == expectedWidth && meta.height == expectedHeight)
    let blankPNG = PNGCodec.encode(
      RGBA8Framebuffer(
        width: expectedWidth,
        height: expectedHeight,
        clear: RGBA8Pixel(r: 0, g: 0, b: 0, a: 0)
      )
    )
    #expect(pngBytes != blankPNG)
    return tree
  }
}
