private import SerenaCore
private import Subprocess
private import Synchronization

#if os(macOS) && canImport(CSerenaMacDesktop)
  internal import CSerenaMacDesktop
#endif

/// Interactive action attached to an OS desktop notification (button or inline text reply).
public struct OSNotificationAction: Sendable, Equatable, Hashable {
  public enum Style: Sendable, Equatable, Hashable {
    case button
    case textInput(buttonTitle: String, placeholder: String)
  }

  public var id: String
  public var title: String
  public var style: Style

  public init(id: String, title: String, style: Style = .button) {
    self.id = id
    self.title = title
    self.style = style
  }

  public static func button(id: String, title: String) -> Self {
    Self(id: id, title: title, style: .button)
  }

  public static func textInput(
    id: String,
    title: String,
    buttonTitle: String = "Send",
    placeholder: String = ""
  ) -> Self {
    Self(
      id: id,
      title: title,
      style: .textInput(buttonTitle: buttonTitle, placeholder: placeholder)
    )
  }
}

/// Cross-platform OS desktop notification request specification.
public struct OSNotificationSpec: Sendable, Equatable, Hashable {
  public var id: String
  public var title: String
  public var subtitle: String?
  public var body: String
  public var categoryID: String?
  public var actions: [OSNotificationAction]

  public init(
    id: String,
    title: String,
    subtitle: String? = nil,
    body: String = "",
    categoryID: String? = nil,
    actions: [OSNotificationAction] = []
  ) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.body = body
    self.categoryID = categoryID
    self.actions = actions
  }
}

/// User interaction response delivered back from an OS notification action or inline reply.
public struct OSNotificationResponse: Sendable, Equatable, Hashable {
  public let notificationID: String
  public let actionID: String
  public let userText: String?

  public init(notificationID: String, actionID: String, userText: String? = nil) {
    self.notificationID = notificationID
    self.actionID = actionID
    self.userText = userText
  }
}

/// Delivery outcome returned when posting a desktop notification.
public enum OSNotificationDeliveryStatus: Sendable, Equatable, Hashable {
  case delivered
  case unbundledExecutable
  case permissionDenied
  case unsupported
  case failed(String)
}

/// Platform-agnostic OS desktop notification driver interface.
public protocol OSNotificationDriver: Sendable {
  func post(
    _ spec: OSNotificationSpec,
    wake: (@Sendable () -> Void)?
  ) async -> OSNotificationDeliveryStatus
  func drainResponses() -> [OSNotificationResponse]
  func shutdown()
}

/// Factory creating the default platform-appropriate `OSNotificationDriver`.
public enum OSNotificationDriverFactory {
  public static func makeDefault() -> any OSNotificationDriver {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return MacOSNotificationDriver()
    #elseif os(Linux)
      return LinuxOSNotificationDriver()
    #else
      return UnsupportedOSNotificationDriver()
    #endif
  }
}

/// Honest `OSNotificationDriver` for platforms without a native notification implementation.
public struct UnsupportedOSNotificationDriver: OSNotificationDriver, Sendable {
  public init() {}
  public func post(
    _: OSNotificationSpec,
    wake _: (@Sendable () -> Void)?
  ) async -> OSNotificationDeliveryStatus { .unsupported }
  public func drainResponses() -> [OSNotificationResponse] { [] }
  public func shutdown() {}
}

/// Deterministic mock `OSNotificationDriver` for headless tests across all platforms.
public final class MockOSNotificationDriver: OSNotificationDriver, Sendable {
  private struct Storage: Sendable {
    var posted: [OSNotificationSpec] = []
    var responses: [OSNotificationResponse] = []
    var deliveryStatus: OSNotificationDeliveryStatus
    var wake: (@Sendable () -> Void)?
    var shutdownCount: Int = 0
  }

  private let storage: Mutex<Storage>

  public init(deliveryStatus: OSNotificationDeliveryStatus = .delivered) {
    self.storage = Mutex(Storage(deliveryStatus: deliveryStatus))
  }

  public var postedNotifications: [OSNotificationSpec] { storage.withLock { $0.posted } }
  public var shutdownCount: Int { storage.withLock { $0.shutdownCount } }

  public func setDeliveryStatus(_ status: OSNotificationDeliveryStatus) {
    storage.withLock { $0.deliveryStatus = status }
  }

  public func simulateResponse(_ response: OSNotificationResponse) {
    let wake = storage.withLock { current -> (@Sendable () -> Void)? in
      current.responses.append(response)
      return current.wake
    }
    wake?()
  }

  public func post(
    _ spec: OSNotificationSpec,
    wake: (@Sendable () -> Void)?
  ) async -> OSNotificationDeliveryStatus {
    guard !spec.id.isEmpty && !spec.title.isEmpty else {
      return .failed("Notification id and title must be non-empty")
    }
    return storage.withLock { current in
      if let wake { current.wake = wake }
      current.posted.append(spec)
      return current.deliveryStatus
    }
  }

  public func drainResponses() -> [OSNotificationResponse] {
    storage.withLock { current in
      guard !current.responses.isEmpty else { return [] }
      var drained: [OSNotificationResponse] = []
      swap(&drained, &current.responses)
      return drained
    }
  }

  public func shutdown() {
    storage.withLock { current in
      current.wake = nil
      current.responses.removeAll(keepingCapacity: false)
      current.shutdownCount += 1
    }
  }
}

#if os(macOS) && canImport(CSerenaMacDesktop)
  /// `@safe` macOS `UNUserNotificationCenter` driver backed by `CSerenaMacDesktop`.
  /// Safely returns `.unbundledExecutable` in unbundled CLI/test processes without triggering
  /// Apple's uncatchable `NSInternalInconsistencyException`.
  @safe
  public final class MacOSNotificationDriver: OSNotificationDriver, Sendable {
    private let wakeBox = MacWakeCallbackBox()
    private let lease = NativeHandleLease()

    public init() {
      let wakePtr = unsafe Unmanaged.passRetained(wakeBox).toOpaque()
      if let raw = unsafe serena_mac_notify_create(MacWakeCallbackBox.cWakeThunk, wakePtr) {
        let installed = lease.install(
          handleBits: UInt(bitPattern: raw), retainedWakeBits: UInt(bitPattern: wakePtr)
        )
        if !installed {
          unsafe serena_mac_notify_destroy(raw)
          unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wakePtr).release()
        }
      } else {
        unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wakePtr).release()
      }
    }

    deinit {
      shutdown()
    }

    public var isBundledApp: Bool {
      MacShellBridge.isAppBundledForNotifications
    }

    package func setWakeForTesting(_ wake: (@Sendable () -> Void)?) {
      wakeBox.setHandler(wake)
    }

    @discardableResult
    package func simulateResponseForTesting(
      notificationID: String,
      actionID: String,
      userText: String? = nil
    ) -> Bool {
      guard !notificationID.isEmpty && !actionID.isEmpty else { return false }
      return unsafe lease.borrow { handle -> Bool in
        notificationID.withCString { cNID in
          actionID.withCString { cAID in
            if let userText {
              return userText.withCString { cTxt in
                unsafe serena_mac_notify_simulate_response(handle, cNID, cAID, cTxt) != 0
              }
            }
            return unsafe serena_mac_notify_simulate_response(handle, cNID, cAID, nil) != 0
          }
        }
      } ?? false
    }

    package func registerCategoryForTesting(_ spec: OSNotificationSpec) -> Int {
      unsafe lease.borrow { handle -> Int in
        unsafe Self.withNativeSpec(spec) { cSpec in
          unsafe serena_mac_notify_register_category_for_test(handle, cSpec)
        }
      } ?? 0
    }

    public func post(
      _ spec: OSNotificationSpec,
      wake: (@Sendable () -> Void)?
    ) async -> OSNotificationDeliveryStatus {
      if let wake { wakeBox.setHandler(wake) }
      guard isBundledApp else { return .unbundledExecutable }
      guard !spec.id.isEmpty && !spec.title.isEmpty else {
        return .failed("Notification id and title must be non-empty")
      }
      let status: UInt8 =
        unsafe lease.borrow { handle -> UInt8 in
          unsafe Self.postNative(handle: handle, spec: spec)
        } ?? UInt8(SERENA_MAC_NOTIFY_FAILED)
      switch Int(status) {
      case SERENA_MAC_NOTIFY_OK: return .delivered
      case SERENA_MAC_NOTIFY_UNBUNDLED: return .unbundledExecutable
      case SERENA_MAC_NOTIFY_INVALID_ARGS: return .failed("Invalid notification specification")
      default: return .failed("macOS notification delivery failed")
      }
    }

    public func drainResponses() -> [OSNotificationResponse] {
      var buffer = [SerenaMacNotificationResponse](
        repeating: SerenaMacNotificationResponse(), count: 32
      )
      let count =
        unsafe lease.borrow { handle -> Int in
          buffer.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return 0 }
            return unsafe serena_mac_notify_drain(handle, base, buf.count)
          }
        } ?? 0
      guard count > 0 else { return [] }
      var output: [OSNotificationResponse] = []
      output.reserveCapacity(count)
      for idx in 0..<count {
        let raw = buffer[idx]
        let nid = Self.decodeTupleString(raw.notification_id)
        let aid = Self.decodeTupleString(raw.action_id)
        let text: String? = raw.has_user_text != 0 ? Self.decodeTupleString(raw.user_text) : nil
        output.append(OSNotificationResponse(notificationID: nid, actionID: aid, userText: text))
      }
      return output
    }

    public func shutdown() {
      wakeBox.setHandler(nil)
      unsafe lease.close(
        destroyHandle: { ptr in unsafe serena_mac_notify_destroy(ptr) },
        releaseWake: { wPtr in
          unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wPtr).release()
        }
      )
    }

    private static func decodeTupleString<T>(_ value: T) -> String {
      withUnsafeBytes(of: value) { raw in
        let bytes = unsafe raw.prefix { $0 != 0 }
        return unsafe String(decoding: bytes, as: UTF8.self)
      }
    }

    private static func postNative(
      handle: UnsafeMutableRawPointer,
      spec: OSNotificationSpec
    ) -> UInt8 {
      unsafe withNativeSpec(spec) { cSpec in
        unsafe serena_mac_notify_post(handle, cSpec)
      }
    }

    @unsafe
    private static func withNativeSpec<R>(
      _ spec: OSNotificationSpec,
      _ body: (UnsafePointer<SerenaMacNotificationSpec>) -> R
    ) -> R {
      var arena = CStringArena()
      let idOff = arena.append(spec.id)
      let titleOff = arena.append(spec.title)
      let subOff = arena.append(spec.subtitle)
      let bodyOff = arena.append(spec.body)
      let catOff = arena.append(spec.categoryID)
      let actOffsets: [(id: Int, title: Int, isInput: Bool, btn: Int, ph: Int)] =
        spec.actions.map { act in
          switch act.style {
          case .button:
            return (arena.append(act.id), arena.append(act.title), false, -1, -1)
          case .textInput(let btn, let ph):
            return (
              arena.append(act.id), arena.append(act.title), true,
              arena.append(btn), arena.append(ph)
            )
          }
        }
      return unsafe arena.withBasePointer { base in
        var cActions: [SerenaMacNotificationAction] = unsafe actOffsets.map { off in
          unsafe SerenaMacNotificationAction(
            id: off.id >= 0 ? unsafe base?.advanced(by: off.id) : nil,
            title: off.title >= 0 ? unsafe base?.advanced(by: off.title) : nil,
            is_text_input: off.isInput ? 1 : 0,
            text_input_button_title: off.btn >= 0 ? unsafe base?.advanced(by: off.btn) : nil,
            text_input_placeholder: off.ph >= 0 ? unsafe base?.advanced(by: off.ph) : nil
          )
        }
        return cActions.withUnsafeMutableBufferPointer { actBuf in
          var cSpec = unsafe SerenaMacNotificationSpec(
            id: idOff >= 0 ? unsafe base?.advanced(by: idOff) : nil,
            title: titleOff >= 0 ? unsafe base?.advanced(by: titleOff) : nil,
            subtitle: subOff >= 0 ? unsafe base?.advanced(by: subOff) : nil,
            body: bodyOff >= 0 ? unsafe base?.advanced(by: bodyOff) : nil,
            category_id: catOff >= 0 ? unsafe base?.advanced(by: catOff) : nil,
            actions: actBuf.count > 0 ? actBuf.baseAddress : nil,
            action_count: actBuf.count
          )
          return withUnsafePointer(to: &cSpec) { ptr in
            unsafe body(ptr)
          }
        }
      }
    }
  }
#endif

/// Linux desktop notification driver using `Subprocess` to invoke `notify-send` cleanly with
/// direct argv arrays (zero shell invocation / zero shell injection).
public final class LinuxOSNotificationDriver: OSNotificationDriver, Sendable {
  public let appName: String
  private let responses = Mutex<[OSNotificationResponse]>([])

  public init(appName: String = "Serena") {
    self.appName = Self.sanitizeAppName(appName)
  }

  /// Strips NUL/control characters from an application name, defaulting to `"Serena"` if empty.
  public static func sanitizeAppName(_ raw: String) -> String {
    let filtered = raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
    let trimmed = String(String.UnicodeScalarView(filtered)).trimmingASCIIWhitespace()
    return trimmed.isEmpty ? "Serena" : trimmed
  }

  /// Builds argv arguments for `notify-send` with `--` termination before positional summary/body.
  public static func buildNotifySendArguments(
    _ spec: OSNotificationSpec,
    appName: String = "Serena"
  ) -> [String] {
    var args = ["--app-name=\(sanitizeAppName(appName))"]
    for action in spec.actions where !action.id.isEmpty && !action.title.isEmpty {
      let cleanID = action.id.replacingControlAndEquals()
      let cleanTitle = action.title.replacingControlChars()
      if !cleanID.isEmpty && !cleanTitle.isEmpty {
        args.append("--action=\(cleanID)=\(cleanTitle)")
      }
    }
    args.append("--")
    args.append(spec.title.replacingControlChars())
    let combinedBody: String
    if let sub = spec.subtitle, !sub.isEmpty {
      combinedBody = spec.body.isEmpty ? sub : "\(sub)\n\(spec.body)"
    } else {
      combinedBody = spec.body
    }
    if !combinedBody.isEmpty {
      args.append(combinedBody.replacingControlChars())
    }
    return args
  }

  package func recordActionResponse(
    notificationID: String,
    actionID: String,
    wake: (@Sendable () -> Void)?
  ) {
    let trimmed = actionID.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return }
    responses.withLock {
      $0.append(OSNotificationResponse(notificationID: notificationID, actionID: trimmed))
    }
    wake?()
  }

  public func post(
    _ spec: OSNotificationSpec,
    wake: (@Sendable () -> Void)?
  ) async -> OSNotificationDeliveryStatus {
    guard !spec.id.isEmpty && !spec.title.isEmpty else {
      return .failed("Notification id and title must be non-empty")
    }
    let args = Self.buildNotifySendArguments(spec, appName: appName)
    do {
      let result = try await Subprocess.run(
        Executable.name("notify-send"),
        arguments: Arguments(args),
        output: .string(limit: 65_536),
        error: .string(limit: 65_536)
      )
      guard result.terminationStatus.isSuccess else {
        return .failed(result.standardError.trimmingASCIIWhitespace())
      }
      recordActionResponse(
        notificationID: spec.id,
        actionID: result.standardOutput,
        wake: wake
      )
      return .delivered
    } catch {
      return .unsupported
    }
  }

  public func drainResponses() -> [OSNotificationResponse] {
    responses.withLock { current in
      guard !current.isEmpty else { return [] }
      var drained: [OSNotificationResponse] = []
      swap(&drained, &current)
      return drained
    }
  }

  public func shutdown() {
    responses.withLock { $0.removeAll(keepingCapacity: false) }
  }
}

/// High-level cross-platform OS notification coordinator.
public final class OSNotificationCenter: Sendable {
  private struct Storage: Sendable {
    var responseHandler: (@Sendable (OSNotificationResponse) -> Void)?
    var wakeHandler: (@Sendable () -> Void)?
    var isShutDown: Bool = false
  }

  public let driver: any OSNotificationDriver
  private let storage = Mutex(Storage())

  public init(driver: any OSNotificationDriver = OSNotificationDriverFactory.makeDefault()) {
    self.driver = driver
  }

  deinit {
    shutdown()
  }

  public func setResponseHandler(_ handler: (@Sendable (OSNotificationResponse) -> Void)?) {
    storage.withLock { $0.responseHandler = handler }
  }

  public func setWakeHandler(_ wake: (@Sendable () -> Void)?) {
    storage.withLock { $0.wakeHandler = wake }
  }

  @discardableResult
  public func post(_ spec: OSNotificationSpec) async -> OSNotificationDeliveryStatus {
    let wake = storage.withLock { $0.wakeHandler }
    return await driver.post(spec, wake: wake)
  }

  @discardableResult
  public func pollResponses() -> [OSNotificationResponse] {
    let drained = driver.drainResponses()
    guard !drained.isEmpty else { return [] }
    let handler = storage.withLock { $0.responseHandler }
    for response in drained {
      handler?(response)
    }
    return drained
  }

  public func shutdown() {
    let shouldShutdown = storage.withLock { current -> Bool in
      guard !current.isShutDown else { return false }
      current.isShutDown = true
      current.responseHandler = nil
      current.wakeHandler = nil
      return true
    }
    if shouldShutdown {
      driver.shutdown()
    }
  }
}

extension String {
  fileprivate func replacingControlChars() -> String {
    let filtered = unicodeScalars.filter {
      $0.value >= 0x20 || $0.value == 0x0A || $0.value == 0x09
    }
    return String(String.UnicodeScalarView(filtered))
  }

  fileprivate func replacingControlAndEquals() -> String {
    let filtered = unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F && $0 != "=" }
    return String(String.UnicodeScalarView(filtered))
  }
}
